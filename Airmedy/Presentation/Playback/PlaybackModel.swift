import AppKit
import Foundation
import Observation

@MainActor
@Observable
final class PlaybackModel {
    static let defaultCrossfadeSeconds = 4

    private let service: PlaybackService
    private let libraryService: LibraryService?
    private(set) var snapshot = PlaybackSnapshot()
    private(set) var tablePlayback: (id: String?, playing: Bool) = (nil, false)
    private(set) var tableQueue: [Track] = []
    private(set) var tableQueueOrderRevision = 0
    private(set) var seekPreview = SeekPreviewState()
    /// The footer player and tray panel use the current track's `md` variant.
    private(set) var artwork: NSImage?
    private(set) var fullscreenArtworkBlend: FullscreenArtworkBlend?
    /// Current track artwork, `sm` variant (64 px): menu bar tray pill.
    private(set) var smallArtwork: NSImage?
    private(set) var library: [Track]?
    private(set) var recentlyAdded: [Track] = []
    private(set) var recentlyAddedLoading = false
    private(set) var albumTracks: [Track] = []
    private(set) var loading = true
    private(set) var favoritePending: Set<String> = []
    var errorMessage: String?
    var editMetadataTrack: Track?
    var canEditMetadata: Bool { libraryService != nil }
    var findLyricsTrack: Track?
    let canFindLyrics: Bool
    private var libraryRequest = 0
    private var libraryFavoriteChanges: [String: Bool] = [:]
    private var updates: Task<Void, Never>?
    private var favorites: Task<Void, Never>?
    private var artworkTask: Task<Void, Never>?
    private var artworkKey = ""
    private var recentRequest = 0

    init(service: PlaybackService, library: LibraryService? = nil, canFindLyrics: Bool = false) {
        self.service = service
        self.canFindLyrics = canFindLyrics
        libraryService = library
    }

    func start() {
        guard updates == nil else { return }
        if let libraryService {
            favorites = Task {
                for await change in await libraryService.favoriteChanges() { applyFavorite(change) }
            }
        }
        updates = Task {
            for await value in await service.updates() {
                if value.error != snapshot.error { errorMessage = value.error }
                if value.current?.id != snapshot.current?.id {
                    seekPreview.cancelPreview()
                    fullscreenArtworkBlend = nil
                }
                let tablePlayback = (value.current?.id, value.state == .playing)
                if self.tablePlayback != tablePlayback { self.tablePlayback = tablePlayback }
                if tableQueue != value.queue {
                    if !tableQueue.elementsEqual(value.queue, by: { $0.id == $1.id }) {
                        tableQueueOrderRevision &+= 1
                    }
                    tableQueue = value.queue
                }
                snapshot = value
                seekPreview.acknowledge(position: value.position, trackID: value.current?.id)
                let key = value.current?.artworkKey ?? ""
                if key != artworkKey {
                    fullscreenArtworkBlend = nil
                    artworkKey = key
                    artworkTask?.cancel()
                    if key.isEmpty || libraryService == nil {
                        artworkTask = Task {
                            guard !Task.isCancelled else { return }
                            smallArtwork = nil
                            await updateArtwork(nil)
                        }
                    }
                    if !key.isEmpty, let libraryService {
                        artworkTask = Task {
                            async let medium = try? libraryService.artwork(for: key, size: .medium)
                            async let small = try? libraryService.artwork(for: key, size: .small)
                            let (mediumData, smallData) = await (medium, small)
                            guard !Task.isCancelled, artworkKey == key else { return }
                            smallArtwork = smallData.flatMap(NSImage.init(data:))
                            await updateArtwork(mediumData.flatMap(NSImage.init(data:)))
                        }
                    }
                }
            }
        }
    }

    private func updateArtwork(_ next: NSImage?) async {
        let now = ContinuousClock.now
        let previous = artwork
        artwork = next
        guard let previous, let duration = PlaybackArtworkBlend.duration(
            for: snapshot.crossfade, currentID: snapshot.current?.id, at: now
        ) else { return }
        let blend = FullscreenArtworkBlend(previous: previous, start: now, duration: duration)
        fullscreenArtworkBlend = blend
        try? await Task.sleep(until: blend.end, clock: .continuous)
        if !Task.isCancelled { fullscreenArtworkBlend = nil }
    }

    func stop() {
        seekPreview.cancelPreview()
        updates?.cancel(); updates = nil
        favorites?.cancel(); favorites = nil
        artworkTask?.cancel(); artworkTask = nil
        artworkKey = ""
        fullscreenArtworkBlend = nil
        artwork = nil
        smallArtwork = nil
        libraryRequest += 1
        loading = false
        recentRequest += 1
    }

    func refreshTracks() async {
        libraryRequest += 1
        let request = libraryRequest
        libraryFavoriteChanges.removeAll()
        loading = true
        defer { if request == libraryRequest { loading = false } }
        var offset = 0
        do {
            while !Task.isCancelled {
                let page = try await service.libraryTracks(offset: offset, limit: 500)
                guard !Task.isCancelled, request == libraryRequest else { return }
                let updated = page.map { track in
                    var track = track
                    track.isFavorite = libraryFavoriteChanges[track.id] ?? track.isFavorite
                    return track
                }
                if offset == 0 { library = updated }
                else {
                    let ids = Set((library ?? []).map(\.id))
                    library?.append(contentsOf: updated.filter { !ids.contains($0.id) })
                }
                if page.count < 500 { return }
                offset += page.count
            }
        } catch is CancellationError {
        } catch {
            if request == libraryRequest { errorMessage = error.localizedDescription }
        }
    }

    func playTableTracks(_ ids: [String], start id: String) {
        perform { try await $0.playTracks(ids, start: id) }
    }

    func enqueueTableTracks(_ ids: [String], next: Bool) {
        perform { try await $0.enqueueTracks(ids, next: next) }
    }

    func playRecentlyAdded(_ id: String) {
        let ids = recentlyAdded.map(\.id)
        perform { try await $0.playTracks(ids, start: id) }
    }

    func shuffleTableTracks(_ ids: [String]) {
        perform { try await $0.shuffleTracks(ids) }
    }

    func playAlbum(_ id: String, shuffled: Bool = false) {
        perform { try await $0.playAlbum(id: id, shuffled: shuffled) }
    }

    func enqueueAlbum(_ id: String, next: Bool) {
        perform { try await $0.enqueueAlbum(id: id, next: next) }
    }

    func playPlaylist(_ id: String, playlists: PlaylistService, shuffled: Bool = false) {
        perform { try await $0.playPlaylist(id: id, playlists: playlists, shuffled: shuffled) }
    }

    func enqueuePlaylist(_ id: String, playlists: PlaylistService, next: Bool) {
        perform { try await $0.enqueuePlaylist(id: id, playlists: playlists, next: next) }
    }

    func togglePlaylistPin(_ id: String, playlists: PlaylistService) {
        perform { _ in _ = try await playlists.togglePinned(id: id) }
    }

    func albumSelection(_ id: String) async throws -> [Track] {
        try await service.allAlbumTracks(id: id)
    }

    func favoriteAlbum(_ id: String) {
        guard let libraryService else { return }
        perform { service in
            let tracks = try await service.allAlbumTracks(id: id)
            try await libraryService.addFavorites(tracks.filter { !$0.isFavorite }.map(\.id))
        }
    }

    func addAlbum(_ id: String, to playlistID: String, playlists: PlaylistService) {
        perform { service in
            let tracks = try await service.allAlbumTracks(id: id)
            try await playlists.addTracks(id: playlistID, trackIDs: tracks.map(\.id))
        }
    }

    func setAlbumTracks(_ tracks: [Track]) {
        albumTracks = tracks
    }

    func artworkColors(for key: String) async throws -> ThemeColors? {
        try await service.artworkColors(for: key)
    }

    func refreshRecentlyAdded() async {
        recentRequest += 1
        let request = recentRequest
        recentlyAddedLoading = recentlyAdded.isEmpty
        do {
            let tracks = try await service.recentlyAddedTracks()
            guard !Task.isCancelled, request == recentRequest else { return }
            recentlyAdded = tracks
        } catch is CancellationError {
        } catch {
            if request == recentRequest { errorMessage = error.localizedDescription }
        }
        if request == recentRequest { recentlyAddedLoading = false }
    }
    func refreshLyrics(_ trackID: String) {
        Task { await service.refreshLyrics(trackID: trackID) }
    }

    func selectLyrics(_ result: LyricsSearchResult, trackID: String) async throws {
        try await service.selectLyrics(result, trackID: trackID)
    }

    func exportLyrics(_ result: LyricsSearchResult, track: Track) async throws {
        try await service.exportLyrics(result, track: track)
    }

    func toggle() { perform { try await $0.toggle() } }
    func next() { perform { try await $0.next() } }
    func previous() { perform { try await $0.previous() } }
    /// Seek-bar position: the drag preview, else playback.
    var seekPosition: Double { seekPreview.position ?? snapshot.position }

    func cancelSeekPreview() { seekPreview.cancelPreview() }

    /// Slider value change: previews while dragging; a keyboard or accessibility
    /// step (no drag) is committed by the `editSeek(false)` that follows it.
    func previewSeek(_ seconds: Double) {
        seekPreview.preview(seconds, trackID: snapshot.current?.id)
    }

    /// Slider editing began or ended. Seeking only on release keeps a drag from
    /// flooding the audio engine with seeks.
    func editSeek(_ editing: Bool) {
        let trackID = snapshot.current?.id
        if editing {
            seekPreview.begin(trackID: trackID)
            return
        }
        guard (snapshot.current?.duration ?? 0) > 0 else {
            seekPreview.cancelPreview()
            return
        }
        guard let target = seekPreview.finish(trackID: trackID), let trackID else { return }
        let request = seekPreview.requestID
        seek(target, trackID: trackID, onFailure: { [weak self] in
            self?.seekPreview.failed(requestID: request)
        })
    }

    func seek(_ seconds: Double, trackID: String? = nil, onCompletion: ((PlaybackSnapshot?) -> Void)? = nil,
              onFailure: @escaping () -> Void = {}) {
        Task {
            do {
                try await service.seek(seconds, trackID: trackID)
                if let onCompletion { onCompletion(await service.snapshot()) }
            } catch {
                errorMessage = error.localizedDescription
                onCompletion?(nil)
                onFailure()
            }
        }
    }
    func volume(_ value: Double) { perform { try await $0.volume(value) } }
    func adjustVolume(by delta: Double) { perform { try await $0.adjustVolume(by: delta) } }
    func fastForward() { perform { try await $0.fastForward() } }
    func rewind() { perform { try await $0.rewind() } }
    func volumeUp() { perform { try await $0.stepVolume(up: true) } }
    func volumeDown() { perform { try await $0.stepVolume(up: false) } }
    func mute() {
        let muted = !snapshot.muted
        perform { try await $0.mute(muted) }
    }
    func shuffle() {
        let shuffled = !snapshot.shuffle
        perform { try await $0.shuffle(shuffled) }
    }
    func shuffleLibrary() { perform { try await $0.shuffleLibrary() } }
    func repeatMode() {
        let mode = snapshot.repeatMode.next
        perform { try await $0.repeatMode(mode) }
    }
    func select(_ id: String) { perform { try await $0.select(id) } }
    func startMoodRadio(_ id: String) { perform { try await $0.startMoodRadio(seedID: id) } }
    func playNext(_ id: String) { perform { try await $0.playNext(id) } }
    func append(_ id: String) { perform { try await $0.append(id) } }
    func remove(_ id: String) { perform { try await $0.remove(id) } }
    func move(_ id: String, before targetID: String?) async -> Bool {
        let previousOrder = tableQueue.map(\.id)
        do { try await service.move(id, before: targetID) }
        catch { errorMessage = error.localizedDescription }
        return await service.snapshot().queue.map(\.id) != previousOrder
    }
    func crossfade(_ seconds: Int) { perform { try await $0.setCrossfade(seconds) } }
    func maxQueueSize(_ size: Int) { perform { try await $0.setMaxQueueSize(size) } }
    func eqEnabled(_ enabled: Bool) { perform { try await $0.setEQEnabled(enabled) } }
    func selectEQ(_ id: String) { perform { try await $0.selectEQ(id) } }
    func eqBand(_ id: String, index: Int, gain: Double) { perform { try await $0.updateEQBand(profile: id, index: index, gain: gain) } }
    func eqPreamp(_ gain: Double) { perform { try await $0.setEQPreamp(gain) } }
    func stereoWidth(_ width: Double) { perform { try await $0.setStereoWidth(width) } }
    func createEQ(_ name: String) { perform { try await $0.createEQ(name) } }
    func renameEQ(_ id: String, name: String) { perform { try await $0.renameEQ(id, name: name) } }
    func deleteEQ(_ id: String) { perform { try await $0.deleteEQ(id) } }
    func normalizationEnabled(_ enabled: Bool) { perform { try await $0.setNormalizationEnabled(enabled) } }
    func normalizationMode(_ mode: NormalizationMode) { perform { try await $0.setNormalizationMode(mode) } }
    func normalizationTarget(_ target: Double) { perform { try await $0.setNormalizationTarget(target) } }
    func normalizationPreventClip(_ enabled: Bool) { perform { try await $0.setNormalizationPreventClip(enabled) } }
    func preventSleep(_ enabled: Bool) { perform { try await $0.setPreventSleep(enabled) } }
    func autoAdvanceNotifications(_ enabled: Bool) { perform { try await $0.setAutoAdvanceNotifications(enabled) } }

    var canToggleFavorite: Bool {
        guard libraryService != nil, let id = snapshot.current?.id else { return false }
        return !favoritePending.contains(id)
    }

    /// The persisted change stream is authoritative for list state; the current
    /// track and queue are patched by the playback service from the same change.
    func toggleFavorite(_ id: String) {
        updateFavorite(id, setTo: nil)
    }

    func setFavorite(_ id: String, to isFavorite: Bool) {
        updateFavorite(id, setTo: isFavorite)
    }

    func changePlaylistMembership(_ playlists: PlaylistService, id: String, trackIDs: [String], removing: Bool) {
        Task {
            do {
                if removing { try await playlists.removeTracks(id: id, trackIDs: trackIDs) }
                else { try await playlists.addTracks(id: id, trackIDs: trackIDs) }
            } catch { errorMessage = error.localizedDescription }
        }
    }

    private func updateFavorite(_ id: String, setTo: Bool?) {
        guard let libraryService, favoritePending.insert(id).inserted else { return }
        Task {
            defer { favoritePending.remove(id) }
            do { _ = try await libraryService.updateFavorite(id, setTo: setTo) }
            catch { errorMessage = LibrarySettingsModel.message(error) }
        }
    }

    private func applyFavorite(_ change: FavoriteChange) {
        if loading { libraryFavoriteChanges[change.trackID] = change.isFavorite }
        if let index = library?.firstIndex(where: { $0.id == change.trackID }),
           library?[index].isFavorite != change.isFavorite {
            library?[index].isFavorite = change.isFavorite
        }
        for index in recentlyAdded.indices where recentlyAdded[index].id == change.trackID && recentlyAdded[index].isFavorite != change.isFavorite {
            recentlyAdded[index].isFavorite = change.isFavorite
        }
        for index in albumTracks.indices where albumTracks[index].id == change.trackID && albumTracks[index].isFavorite != change.isFavorite {
            albumTracks[index].isFavorite = change.isFavorite
        }
    }

    private func perform(_ action: @escaping (PlaybackService) async throws -> Void) {
        Task {
            do { try await action(service) }
            catch { errorMessage = error.localizedDescription }
        }
    }
}
