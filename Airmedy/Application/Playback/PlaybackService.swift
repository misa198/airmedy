import Foundation

actor PlaybackService: MetadataPlayback {
    private var metadataEdits = Set<String>()
    private let repository: any PlaybackRepository
    private let audio: any PlaybackAudio
    private let power: any PlaybackPower
    private let notifier: any TrackTransitionNotifier
    private let lyrics: LyricsService?
    private var lyricsTask: Task<Void, Never>?
    private var lyricsTrackID: String?
    private let palette: (any ArtworkPaletteExtractor)?
    private var paletteTask: Task<Void, Never>?
    /// Artwork key whose palette `state.theme` holds or is being extracted.
    private var paletteKey = ""
    private var queue = PlaybackQueue()
    private var tracks: [String: Track] = [:]
    private var state = PlaybackSnapshot()
    private var subscribers: [UUID: AsyncStream<PlaybackSnapshot>.Continuation] = [:]
    private var eventsTask: Task<Void, Never>?
    private var ticker: Task<Void, Never>?
    private var generation = 0
    private var libraryDeletionRevision = 0
    private var moodRadioRevision = 0
    private var moodRadioStartTask: Task<[Track], Error>?
    private var moodRadioRefillTask: Task<Void, Never>?
    private var lastMoodRadioRefill: MoodRadioRefill?
    private var revision: UInt64 = 0
    private var fadeTask: Task<Void, Never>?
    private var fadingFrom: String?
    private var startingCrossfadeID: String?
    private var fading: Bool { fadingFrom != nil }
    private var prequeueRevision = 0
    /// Track the audio adapter has confirmed as enqueued for the next transition.
    /// Crossfade and the end-of-track hand-off use it only while it matches `queue.next`.
    private var preloadedID: String?
    private var lastEnd: (id: String, at: TimeInterval)?
    private var gainRevision = 0
    /// Listening clock and play thresholds; effects go to the recorder without awaiting writes.
    private var listening = ListeningTracker()
    private let recorder: ListeningRecorder?
    private let clock: @Sendable () -> Date

    init(repository: any PlaybackRepository, audio: any PlaybackAudio, power: any PlaybackPower,
         notifier: any TrackTransitionNotifier, palette: (any ArtworkPaletteExtractor)? = nil,
         listening recorder: ListeningRecorder? = nil, lyrics: LyricsService? = nil,
         clock: @escaping @Sendable () -> Date = { Date() }) {
        self.repository = repository
        self.audio = audio
        self.power = power
        self.notifier = notifier
        self.palette = palette
        self.lyrics = lyrics
        self.recorder = recorder
        self.clock = clock
    }

    private func record(_ effects: [ListeningEffect]) {
        guard !effects.isEmpty else { return }
        recorder?.submit(effects)
    }

    func snapshot() -> PlaybackSnapshot { state }

    func updates() -> AsyncStream<PlaybackSnapshot> {
        let id = UUID()
        return AsyncStream { continuation in
            continuation.yield(state)
            subscribers[id] = continuation
            continuation.onTermination = { [weak self] _ in Task { await self?.remove(id) } }
        }
    }

    private func remove(_ id: UUID) { subscribers.removeValue(forKey: id) }
    private func publish(reloadLyrics: Bool = false, advancedFrom previousID: String? = nil) {
        refreshTracks()
        if reloadLyrics || lyricsTrackID != state.current?.id {
            requestLyrics(load: reloadLyrics || state.state != .stopped)
        }
        revision &+= 1
        let currentRevision = revision
        let currentState = state
        Task { [audio] in
            await audio.nowPlaying(track: currentState.current, state: currentState.state,
                                   position: currentState.position, revision: currentRevision)
        }
        for continuation in subscribers.values { continuation.yield(state) }
        if state.autoAdvanceNotifications, let previousID, let track = state.current, track.id != previousID {
            Task { [notifier] in await notifier.notify(track) }
        }
        scheduleMoodRadioRefill()
    }

    private func requestLyrics(force: Bool = false, load: Bool = true) {
        lyricsTask?.cancel()
        lyricsTask = nil
        let track = state.current
        let previous = lyricsTrackID == track?.id ? state.lyrics.lyric : nil
        lyricsTrackID = track?.id
        state.lyrics = PlaybackLyrics(lyric: previous)
        guard load, let track, let lyrics else { return }
        state.lyrics.loading = true
        lyricsTask = Task {
            do {
                let folder = try await repository.accessibleFolder(for: track.path)
                let lyric = try await lyrics.resolve(track, libraryFolder: folder, force: force)
                guard !Task.isCancelled else { return }
                finishLyrics(PlaybackLyrics(lyric: lyric))
            } catch {
                guard !Task.isCancelled else { return }
                finishLyrics(PlaybackLyrics(lyric: previous, failed: true))
            }
        }
    }

    private func finishLyrics(_ value: PlaybackLyrics) {
        lyricsTask = nil
        state.lyrics = value
        for continuation in subscribers.values { continuation.yield(state) }
    }

    func refreshLyrics(trackID: String) {
        guard state.current?.id == trackID else { return }
        requestLyrics(force: true)
        for continuation in subscribers.values { continuation.yield(state) }
    }

    func selectLyrics(_ result: LyricsSearchResult, trackID: String) async throws {
        guard let lyrics else { return }
        if state.current?.id == trackID { lyricsTask?.cancel() }
        do {
            let selected = try await lyrics.save(result, trackID: trackID)
            guard state.current?.id == trackID else { return }
            lyricsTask?.cancel()
            finishLyrics(PlaybackLyrics(lyric: selected))
        } catch {
            if state.current?.id == trackID, state.lyrics.loading, lyricsTask?.isCancelled == true {
                finishLyrics(PlaybackLyrics(lyric: state.lyrics.lyric, failed: true))
            }
            throw error
        }
    }

    func exportLyrics(_ result: LyricsSearchResult, track: Track) async throws {
        guard let lyrics, let folder = try await repository.accessibleFolder(for: track.path) else {
            throw LibraryError.unavailableFolder
        }
        try await lyrics.export(result, track: track, libraryFolder: folder)
    }

    private func refreshTracks() {
        state.queue = queue.order.compactMap { tracks[$0] }
        state.current = queue.current.flatMap { tracks[$0] }
        state.shuffle = queue.shuffle
        state.repeatMode = queue.repeatMode
        refreshPalette()
    }

    /// Extracts the current artwork's palette in the background. Tracks sharing
    /// artwork keep their colors; a result is dropped if the artwork changed meanwhile.
    private func refreshPalette() {
        let key = state.current?.artworkKey ?? ""
        guard key != paletteKey else { return }
        paletteKey = key
        paletteTask?.cancel()
        paletteTask = nil
        state.theme = nil
        guard !key.isEmpty, let palette else { return }
        paletteTask = Task { [palette] in
            let colors = try? await palette.palette(for: key)
            guard !Task.isCancelled else { return }
            self.applyPalette(colors, key: key)
        }
    }

    private func applyPalette(_ colors: ThemeColors?, key: String) {
        guard paletteKey == key, state.current?.artworkKey == key, state.theme != colors else { return }
        state.theme = colors
        // Colors do not affect Now Playing, so only subscribers are notified.
        for continuation in subscribers.values { continuation.yield(state) }
    }

    /// Patches only favorite data; queue order, playback state and Now Playing stay untouched.
    func syncFavorite(_ change: FavoriteChange) {
        guard var track = tracks[change.trackID], track.isFavorite != change.isFavorite else { return }
        track.isFavorite = change.isFavorite
        tracks[change.trackID] = track
        refreshTracks()
        for continuation in subscribers.values { continuation.yield(state) }
    }

    func prepareMetadataEdit(trackID: String) async throws -> MetadataPlaybackSession {
        guard metadataEdits.insert(trackID).inserted else { throw LibraryError.busy }
        let currentID = queue.current
        let previousState = state.state
        var position = state.position
        let needsStop = currentID == trackID || startingCrossfadeID == trackID || fadingFrom == trackID
        if needsStop { generation += 1 }
        let request = generation
        if needsStop, previousState != .stopped { position = await audio.position() }
        if needsStop, request == generation, queue.current == currentID {
            // stop closes current, outgoing and preloaded decoders before container replacement.
            try await stop(saveState: false)
            return MetadataPlaybackSession(currentID: currentID, generation: generation,
                                           state: previousState, position: position)
        }
        if fadingFrom == trackID { await finishFade(preload: false) }
        prequeueRevision += 1
        preloadedID = nil
        await audio.clearEnqueued()
        return MetadataPlaybackSession(currentID: nil, generation: generation, state: .stopped, position: 0)
    }

    func finishMetadataEdit(trackID: String, session: MetadataPlaybackSession) async throws {
        var refreshError: (any Error)?
        do {
            let fresh = try await repository.playbackTracks(ids: [trackID])
            if tracks[trackID] != nil, let track = fresh.first { tracks[trackID] = track }
        } catch { refreshError = error }
        metadataEdits.remove(trackID)
        if let currentID = session.currentID, session.generation == generation, queue.current == currentID,
           let track = tracks[currentID] {
            let position = min(max(0, session.position), Double(track.duration))
            if session.state != .stopped {
                let expected = generation + 1
                try await load(currentID, state: .paused)
                guard expected == generation, queue.current == currentID else { return }
                try await seek(position, trackID: currentID)
                guard expected + 1 == generation, queue.current == currentID else { return }
                if session.state == .playing { try await play() }
            } else {
                state.position = position
                publish(reloadLyrics: true)
                try await save()
            }
        } else {
            publish(reloadLyrics: state.current?.id == trackID)
            try await preload()
        }
        if let refreshError { throw refreshError }
    }

    func start() async throws {
        let saved = try await repository.loadPlayback()
        queue.setMaxSize([100, 500, 1000, 2000, 3000].contains(saved.maxQueueSize) ? saved.maxQueueSize : 1000)
        let known = try await repository.playbackTracks(ids: saved.original)
        tracks = Dictionary(uniqueKeysWithValues: known.map { ($0.id, $0) })
        queue.restore(original: known.map(\.id), order: saved.order, current: saved.currentID, shuffle: saved.shuffle)
        queue.repeatMode = saved.repeatMode
        state.volume = min(max(saved.volume, 0), 1)
        state.muted = saved.muted
        state.position = max(0, saved.position)
        state.crossfadeSeconds = min(max(saved.crossfadeSeconds, 0), 12)
        state.maxQueueSize = queue.maxSize
        guard saved.customEQ.allSatisfy(EQPreset.valid),
              saved.eqOverrides.allSatisfy({ id, gains in
                  EQPreset.builtIns.contains(where: { $0.id == id }) &&
                  gains.count == 10 && gains.allSatisfy { $0.isFinite && (-12...12).contains($0) }
              }) else { throw PlaybackError.invalidQueue }
        state.profiles = EQPreset.builtIns.map { preset in
            var profile = preset
            if let gains = saved.eqOverrides[preset.id] { profile.gains = gains }
            return profile
        } + saved.customEQ
        state.activeEQ = state.profiles.contains(where: { $0.id == saved.activeEQ }) ? saved.activeEQ : "flat"
        state.eqEnabled = saved.eqEnabled
        state.eqPreamp = min(max(saved.eqPreamp, -12), 12)
        state.stereoWidth = min(max(saved.stereoWidth, 0), 200)
        state.analysisEnabled = try await repository.analysisEnabled()
        state.normalizationEnabled = saved.normalizationEnabled && state.analysisEnabled
        state.normalizationMode = saved.normalizationMode
        state.normalizationTarget = saved.normalizationTarget.isFinite ? saved.normalizationTarget : -14
        state.normalizationPreventClip = saved.normalizationPreventClip
        state.preventSleep = saved.preventSleep
        state.autoAdvanceNotifications = saved.autoAdvanceNotifications
        try await audio.prepare()
        state.stereoWidthAvailable = await audio.supportsStereoWidth()
        await audio.setCrossfade(Double(state.crossfadeSeconds))
        await applyEQ()
        await audio.volume(state.volume, muted: state.muted)
        if let track = queue.current.flatMap({ tracks[$0] }) {
            do {
                guard let folder = try await repository.accessibleFolder(for: track.path) else { throw LibraryError.unavailableFolder }
                try await audio.load(path: track.path, folder: folder)
                try await audio.seek(min(state.position, Double(track.duration)))
                state.state = .paused
                listening.selected(trackID: track.id, duration: track.duration, position: state.position, now: clock())
                try await applyGain(to: track)
                try await preload()
            } catch {
                state.error = error.localizedDescription
            }
        }
        publish()
        eventsTask = Task { [audio] in
            let events = await audio.events()
            for await event in events { await self.handle(event) }
        }
    }

    func libraryTracks(offset: Int, limit: Int = 100) async throws -> [Track] {
        try await repository.playbackTracks(offset: offset, limit: limit)
    }

    func recentlyAddedTracks() async throws -> [Track] {
        try await repository.recentlyAddedTracks(limit: 50)
    }

    func allAlbumTracks(id: String) async throws -> [Track] {
        try await repository.albumTracks(id: id, offset: 0, limit: nil)
    }

    func artworkColors(for key: String) async throws -> ThemeColors? {
        try await palette?.palette(for: key)
    }

    func playAlbum(id: String, shuffled: Bool) async throws {
        generation += 1
        let request = generation
        let libraryRevision = libraryDeletionRevision
        let values = try await repository.albumTracks(id: id, offset: 0, limit: shuffled ? nil : queue.maxSize)
        try Task.checkCancellation()
        guard request == generation, libraryRevision == libraryDeletionRevision else { return }
        try await playSelection(values, shuffled: shuffled)
    }

    func playPlaylist(id: String, playlists: PlaylistService, shuffled: Bool) async throws {
        generation += 1
        let request = generation
        let libraryRevision = libraryDeletionRevision
        let values = try await playlists.tracks(id: id)
        try Task.checkCancellation()
        guard request == generation, libraryRevision == libraryDeletionRevision else { return }
        try await playSelection(values, shuffled: shuffled)
    }

    func shuffleTracks(_ ids: [String]) async throws {
        generation += 1
        let request = generation
        let libraryRevision = libraryDeletionRevision
        let values = try await repository.playbackTracks(ids: ids)
        try Task.checkCancellation()
        guard request == generation, libraryRevision == libraryDeletionRevision else { return }
        try await playSelection(values, shuffled: true)
    }

    private func playSelection(_ values: [Track], shuffled: Bool) async throws {
        guard !values.isEmpty else { return }
        let selected: [Track]
        if shuffled && values.count > queue.maxSize {
            let sample = Set(values.indices.shuffled().prefix(queue.maxSize))
            selected = values.indices.filter(sample.contains).map { values[$0] }
        } else {
            selected = Array(values.prefix(queue.maxSize))
        }
        endMoodRadio()
        tracks = Dictionary(uniqueKeysWithValues: selected.map { ($0.id, $0) })
        queue.replace(selected.map(\.id), start: 0, shuffled: shuffled)
        if let current = queue.current { try await load(current, state: .playing) }
    }

    func enqueueAlbum(id: String, next: Bool) async throws {
        let libraryRevision = libraryDeletionRevision
        let values = try await allAlbumTracks(id: id)
        guard libraryRevision == libraryDeletionRevision else { return }
        try await enqueueSelection(values, next: next)
    }

    func enqueuePlaylist(id: String, playlists: PlaylistService, next: Bool) async throws {
        let libraryRevision = libraryDeletionRevision
        let values = try await playlists.tracks(id: id)
        try Task.checkCancellation()
        guard libraryRevision == libraryDeletionRevision else { return }
        try await enqueueSelection(values, next: next)
    }

    private func enqueueSelection(_ values: [Track], next: Bool) async throws {
        let ids = values.map(\.id)
        let previousNext = queue.next
        let added = Set(next ? queue.playNext(contentsOf: ids) : queue.append(contentsOf: ids))
        guard !added.isEmpty else { return }
        for track in values where added.contains(track.id) { tracks[track.id] = track }
        publish()
        if queue.next != previousNext {
            do { try await preload() }
            catch {
                try await save()
                throw error
            }
        }
        try await save()
    }

    func playTracks(_ ids: [String], start id: String) async throws {
        generation += 1
        let request = generation
        let libraryRevision = libraryDeletionRevision
        let values = try await repository.playbackTracks(ids: ids)
        guard request == generation, libraryRevision == libraryDeletionRevision else { return }
        guard let index = values.firstIndex(where: { $0.id == id }) else { throw PlaybackError.missingTrack }
        let offset = max(0, index - queue.maxSize + 1)
        let selected = Array(values.dropFirst(offset).prefix(queue.maxSize))
        endMoodRadio()
        tracks = Dictionary(uniqueKeysWithValues: selected.map { ($0.id, $0) })
        queue.replace(selected.map(\.id), start: index - offset)
        try await load(id, state: .playing)
    }

    func shuffleLibrary() async throws {
        generation += 1
        let request = generation
        let libraryRevision = libraryDeletionRevision
        let values = try await repository.samplePlaybackTracks(limit: queue.maxSize)
        try Task.checkCancellation()
        let selected = values.prefix(queue.maxSize)
        guard request == generation, libraryRevision == libraryDeletionRevision, let first = selected.first else { return }
        endMoodRadio()
        tracks = Dictionary(uniqueKeysWithValues: selected.map { ($0.id, $0) })
        queue.replace(selected.map(\.id), start: 0, shuffled: true)
        try await load(queue.current ?? first.id, state: .playing)
    }

    func startMoodRadio(seedID: String) async throws {
        guard state.analysisEnabled else { throw PlaybackError.analysisRequired }
        endMoodRadio()
        let station = moodRadioRevision
        let transport = generation
        let library = libraryDeletionRevision
        let task = Task { [repository] in
            guard let seed = try await repository.playbackTracks(ids: [seedID]).first else {
                throw PlaybackError.missingTrack
            }
            let candidates = try await repository.similarTracks(seedID: seedID, excluding: [], limit: MoodRadio.candidateLimit)
            return [seed] + MoodRadio.select(from: candidates)
        }
        moodRadioStartTask = task
        defer {
            if station == moodRadioRevision { moodRadioStartTask = nil }
        }
        let batch: [Track]
        do {
            batch = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        } catch {
            guard station == moodRadioRevision, transport == generation, library == libraryDeletionRevision,
                  !Task.isCancelled else { return }
            throw error
        }
        guard station == moodRadioRevision, transport == generation, library == libraryDeletionRevision,
              !Task.isCancelled else { return }
        guard !metadataEdits.contains(seedID) else { throw LibraryError.busy }

        let keepsCurrent = queue.current == seedID && state.current?.id == seedID && startingCrossfadeID == nil
        let current = state.current
        queue.replace(batch.map(\.id), start: 0)
        tracks = Dictionary(uniqueKeysWithValues: batch.prefix(queue.maxSize).map { ($0.id, $0) })
        if keepsCurrent, let current {
            tracks[seedID] = current
            do { try await preload() }
            catch {
                guard station == moodRadioRevision else { return }
                publish()
                try await save()
                throw error
            }
            guard station == moodRadioRevision else { return }
            publish()
            try await save()
        } else {
            try await load(seedID, state: .playing)
        }
        guard station == moodRadioRevision else { return }
        state.moodRadioActive = true
        publish()
    }

    private struct MoodRadioRefill: Equatable, Sendable {
        let seed: String
        let order: [String]
        let libraryRevision: Int
    }

    private var moodRadioRefill: MoodRadioRefill? {
        guard state.moodRadioActive, let seed = queue.current,
              queue.order.count - queue.index - 1 < MoodRadio.refillThreshold else { return nil }
        return MoodRadioRefill(seed: seed, order: queue.order, libraryRevision: libraryDeletionRevision)
    }

    private func scheduleMoodRadioRefill() {
        guard let refill = moodRadioRefill else {
            lastMoodRadioRefill = nil
            return
        }
        guard moodRadioRefillTask == nil, refill != lastMoodRadioRefill else { return }
        lastMoodRadioRefill = refill
        let station = moodRadioRevision
        moodRadioRefillTask = Task { [repository, weak self] in
            let candidates = try? await repository.similarTracks(seedID: refill.seed, excluding: refill.order,
                                                               limit: MoodRadio.candidateLimit)
            guard !Task.isCancelled else { return }
            await self?.finishMoodRadioRefill(candidates, refill: refill, station: station)
        }
    }

    private func finishMoodRadioRefill(_ candidates: [Track]?, refill: MoodRadioRefill, station: Int) async {
        guard station == moodRadioRevision else { return }
        moodRadioRefillTask = nil
        guard moodRadioRefill == refill else {
            scheduleMoodRadioRefill()
            return
        }
        if let candidates {
            try? await enqueueSelection(MoodRadio.select(from: candidates), next: false)
        }
    }

    private func endMoodRadio(publishChange: Bool = true) {
        moodRadioRevision += 1
        moodRadioStartTask?.cancel(); moodRadioStartTask = nil
        moodRadioRefillTask?.cancel(); moodRadioRefillTask = nil
        lastMoodRadioRefill = nil
        guard state.moodRadioActive else { return }
        state.moodRadioActive = false
        if publishChange { publish() }
    }

    func play() async throws {
        if let current = queue.current, metadataEdits.contains(current) { throw LibraryError.busy }
        if queue.order.isEmpty {
            generation += 1
            let request = generation
            let libraryRevision = libraryDeletionRevision
            var values: [Track] = []
            while values.count < queue.maxSize {
                let limit = min(500, queue.maxSize - values.count)
                let page = try await repository.playbackTracks(offset: values.count, limit: limit)
                guard request == generation, libraryRevision == libraryDeletionRevision else { return }
                values += page
                if page.count < limit { break }
            }
            guard let first = values.first else { throw PlaybackError.emptyQueue }
            let shuffled = queue.shuffle
            endMoodRadio()
            tracks = Dictionary(uniqueKeysWithValues: values.map { ($0.id, $0) })
            queue.replace(values.map(\.id), start: 0, shuffled: shuffled)
            try await load(queue.current ?? first.id, state: .playing)
            return
        }
        if queue.current == nil, let first = queue.order.first { _ = queue.select(first) }
        guard let current = queue.current else { throw PlaybackError.emptyQueue }
        if state.state == .stopped { try await load(current, state: .playing); return }
        let request = generation
        try await audio.play()
        guard request == generation else { return }
        state.state = .playing
        state.positionSampledAt = .now
        if let track = tracks[current] {
            record(listening.resumed(trackID: track.id, duration: track.duration, position: state.position, now: clock()))
        }
        await power.setActive(state.preventSleep)
        startTicker()
        publish()
        try await save()
    }

    func pause() async throws {
        if let current = queue.current, metadataEdits.contains(current) { throw LibraryError.busy }
        let request = generation
        await finishFade()
        guard request == generation else { return }
        try await audio.pause()
        let position = await audio.position()
        guard request == generation else { return }
        state.position = position
        state.state = .paused
        record(listening.paused(now: clock()))
        await power.setActive(false)
        ticker?.cancel(); ticker = nil
        publish()
        try await save()
    }

    func toggle() async throws { if state.state == .playing { try await pause() } else { try await play() } }

    func stop(saveState: Bool = true) async throws {
        generation += 1
        let request = generation
        ticker?.cancel(); ticker = nil
        state.state = .stopped
        state.position = 0
        await finishFade(preload: false)
        guard request == generation else { return }
        preloadedID = nil
        prequeueRevision += 1
        await audio.stop()
        guard request == generation else { return }
        record(listening.ended(.stopped, now: clock()))
        publish()
        await power.setActive(false)
        guard request == generation, saveState else { return }
        try await save()
    }

    func next() async throws {
        let current = queue.current
        guard let id = queue.advance() else {
            if let current { _ = queue.select(current) }
            try await stop()
            return
        }
        try await load(id, state: state.state)
    }

    func previous() async throws {
        if state.position > 3 { try await seek(0); return }
        if queue.repeatMode == .off, queue.index == 0 {
            try await stop()
            return
        }
        guard let id = queue.previous() else { return }
        try await load(id, state: state.state)
    }

    func select(_ id: String) async throws {
        guard queue.select(id) else { throw PlaybackError.missingTrack }
        try await load(id, state: .playing)
    }

    /// `trackID` names the track the caller saw when it chose `seconds`; a seek
    /// that arrives after a transition (e.g. a crossfade the seek itself
    /// triggered) is dropped rather than applied to the next track.
    func seek(_ seconds: Double, trackID: String? = nil) async throws {
        if let current = queue.current, metadataEdits.contains(current) { throw LibraryError.busy }
        if let trackID, trackID != state.current?.id { return }
        await finishFade()
        guard seconds.isFinite, let track = state.current else { return }
        if let trackID, trackID != track.id { return }
        generation += 1
        let request = generation
        let value = min(max(seconds, 0), Double(track.duration))
        try await audio.seek(value)
        guard request == generation else { return }
        state.position = value
        listening.seeked(to: value, now: clock())
        publish()
        try await save()
    }

    /// Desktop `FastForward`: +10 s, advancing to the next track when that passes the end.
    func fastForward() async throws {
        guard let track = state.current else { return }
        let target = state.position + Self.seekStep
        if target > Double(track.duration) { try await next() } else { try await seek(target) }
    }

    /// Desktop `Rewind`: −10 s, clamped to the track start.
    func rewind() async throws {
        guard state.current != nil else { return }
        try await seek(max(0, state.position - Self.seekStep))
    }

    /// Desktop `IncreaseVolume`/`DecreaseVolume`: ±5 %, clamped, and unmutes.
    func stepVolume(up: Bool) async throws {
        try await volume(state.volume + (up ? Self.volumeStep : -Self.volumeStep))
    }

    static let seekStep = 10.0
    static let volumeStep = 0.05

    func adjustVolume(by delta: Double) async throws {
        let current = state.muted ? 0 : state.volume
        let target = min(max(current + delta, 0), 1)
        guard target != current else { return }
        try await volume(target)
    }

    func volume(_ value: Double) async throws {
        guard value.isFinite else { return }
        state.volume = min(max(value, 0), 1)
        state.muted = false
        await audio.volume(state.volume, muted: false)
        publish()
        try await save()
    }

    func mute(_ value: Bool) async throws {
        state.muted = value
        await audio.volume(state.volume, muted: value)
        publish()
        try await save()
    }

    func shuffle(_ enabled: Bool) async throws {
        queue.setShuffle(enabled)
        try await preload()
        publish()
        try await save()
    }

    func repeatMode(_ mode: RepeatMode) async throws {
        queue.repeatMode = mode
        try await preload()
        publish()
        try await save()
    }

    func setCrossfade(_ seconds: Int) async throws {
        let value = min(max(seconds, 0), 12)
        guard state.crossfadeSeconds != value else { return }
        state.crossfadeSeconds = value
        await audio.setCrossfade(Double(state.crossfadeSeconds))
        try await preload()
        publish()
        try await save()
    }

    func setMaxQueueSize(_ size: Int) async throws {
        guard [100, 500, 1000, 2000, 3000].contains(size) else { throw PlaybackError.invalidQueue }
        guard state.maxQueueSize != size else { return }
        queue.setMaxSize(size)
        state.maxQueueSize = size
        try await preload()
        publish()
        try await save()
    }

    func setEQEnabled(_ enabled: Bool) async throws {
        state.eqEnabled = enabled
        await applyEQ()
        publish()
        try await save()
    }

    func selectEQ(_ id: String) async throws {
        guard state.profiles.contains(where: { $0.id == id }) else { throw PlaybackError.invalidQueue }
        state.activeEQ = id
        state.eqEnabled = true
        await applyEQ()
        publish()
        try await save()
    }

    func updateEQBand(profile id: String, index: Int, gain: Double) async throws {
        guard gain.isFinite, (0..<10).contains(index),
              let position = state.profiles.firstIndex(where: { $0.id == id }) else { throw PlaybackError.invalidQueue }
        state.profiles[position].gains[index] = min(max((gain * 2).rounded() / 2, -12), 12)
        if state.activeEQ == id { await applyEQ() }
        publish()
        try await save()
    }

    func createEQ(_ name: String) async throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 80 else { throw PlaybackError.invalidQueue }
        let profile = EQProfile(id: UUID().uuidString.lowercased(), name: trimmed,
                                gains: Array(repeating: 0, count: 10), builtIn: false)
        state.profiles.append(profile)
        try await selectEQ(profile.id)
    }

    func renameEQ(_ id: String, name: String) async throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 80,
              let position = state.profiles.firstIndex(where: { $0.id == id && !$0.builtIn }) else {
            throw PlaybackError.invalidQueue
        }
        state.profiles[position].name = trimmed
        publish()
        try await save()
    }

    func deleteEQ(_ id: String) async throws {
        guard let position = state.profiles.firstIndex(where: { $0.id == id && !$0.builtIn }) else {
            throw PlaybackError.invalidQueue
        }
        state.profiles.remove(at: position)
        if state.activeEQ == id { state.activeEQ = "flat"; await applyEQ() }
        publish()
        try await save()
    }

    func setEQPreamp(_ value: Double) async throws {
        guard value.isFinite else { throw PlaybackError.invalidQueue }
        state.eqPreamp = min(max(value, -12), 12)
        await applyEQ()
        publish()
        try await save()
    }

    func setStereoWidth(_ value: Double) async throws {
        guard value.isFinite, state.stereoWidthAvailable else { throw PlaybackError.audioUnavailable }
        state.stereoWidth = min(max(value, 0), 200)
        await applyEQ()
        publish()
        try await save()
    }

    private func applyEQ() async {
        guard let profile = state.profiles.first(where: { $0.id == state.activeEQ }) else { return }
        await audio.applyEQ(profile: profile, enabled: state.eqEnabled,
                            preamp: state.eqPreamp, width: state.stereoWidth)
    }

    func setNormalizationEnabled(_ enabled: Bool) async throws {
        state.analysisEnabled = try await repository.analysisEnabled()
        guard !enabled || state.analysisEnabled else { throw PlaybackError.analysisRequired }
        state.normalizationEnabled = enabled
        gainRevision += 1
        try await reapplyGain()
        publish()
        try await save()
    }

    func analysisChanged(_ enabled: Bool) async {
        state.analysisEnabled = enabled
        if !enabled {
            endMoodRadio(publishChange: false)
            state.normalizationEnabled = false
            gainRevision += 1
        }
        publish()
        if !enabled { await audio.preampGain(0) }
    }

    func setNormalizationMode(_ mode: NormalizationMode) async throws {
        state.normalizationMode = mode
        try await reapplyGain()
        publish()
        try await save()
    }

    func setNormalizationTarget(_ target: Double) async throws {
        guard target.isFinite, (-40 ... -5).contains(target) else { throw PlaybackError.invalidQueue }
        state.normalizationTarget = target
        try await reapplyGain()
        publish()
        try await save()
    }

    func setNormalizationPreventClip(_ enabled: Bool) async throws {
        state.normalizationPreventClip = enabled
        try await reapplyGain()
        publish()
        try await save()
    }

    func setPreventSleep(_ enabled: Bool) async throws {
        state.preventSleep = enabled
        await power.setActive(enabled && state.state == .playing)
        publish()
        try await save()
    }

    func setAutoAdvanceNotifications(_ enabled: Bool) async throws {
        state.autoAdvanceNotifications = enabled
        publish()
        try await save()
    }

    private func reapplyGain() async throws {
        guard let track = queue.current.flatMap({ tracks[$0] }) else { return }
        try await applyGain(to: track)
    }

    private func gain(for track: Track, next: Track?) async throws -> Double {
        guard state.normalizationEnabled, try await repository.analysisEnabled() else { return 0 }
        let metrics = try await repository.gainMetrics(trackID: track.id, albumID: track.albumID)
        return NormalizationPolicy.gain(track: track, next: next, metrics: metrics,
                                        mode: state.normalizationMode, target: state.normalizationTarget,
                                        preventClip: state.normalizationPreventClip)
    }

    private func applyGain(to track: Track) async throws {
        let token = generation
        let gainToken = gainRevision
        let next = queue.next.flatMap { tracks[$0] }
        let value = try await gain(for: track, next: next)
        guard token == generation, gainToken == gainRevision, queue.current == track.id else { return }
        await audio.preampGain(value)
    }

    func playNext(_ id: String) async throws {
        try await enqueueTracks([id], next: true)
    }

    func append(_ id: String) async throws {
        try await enqueueTracks([id], next: false)
    }

    func enqueueTracks(_ ids: [String], next: Bool) async throws {
        guard !ids.isEmpty else { return }
        let libraryRevision = libraryDeletionRevision
        let values = try await repository.playbackTracks(ids: ids)
        try Task.checkCancellation()
        guard libraryRevision == libraryDeletionRevision else { return }
        guard Set(values.map(\.id)) == Set(ids) else { throw PlaybackError.missingTrack }
        try await enqueueSelection(values, next: next)
    }

    func remove(_ id: String) async throws {
        let current = queue.current == id
        queue.remove(id)
        if current {
            if let next = queue.current { try await load(next, state: state.state) }
            else { try await stop() }
        } else {
            try await preload()
            publish()
            try await save()
        }
    }

    func removeDeletedTracks(_ ids: Set<String>) async throws {
        libraryDeletionRevision += 1
        let queued = ids.intersection(queue.order)
        for id in ids { tracks.removeValue(forKey: id) }
        let removesFade = fadingFrom.map(ids.contains) ?? false
        guard !queued.isEmpty || removesFade else { return }

        let current = queue.current
        let next = queue.next
        let removesActive = current.map(ids.contains) == true
            || startingCrossfadeID.map(ids.contains) == true
            || (!fading && state.current.map { ids.contains($0.id) } == true)
        let playbackState = state.state
        queue.removeAll(queued)
        if removesActive {
            guard let successor = queue.current, playbackState != .stopped else {
                try await stop()
                return
            }
            let request = generation + 1
            try await stop(saveState: false)
            guard request == generation else { return }
            do { try await load(successor, state: playbackState) }
            catch {
                if generation == request + 1 {
                    state.error = error.localizedDescription
                    try await stop()
                }
                throw error
            }
        } else {
            if removesFade { await finishFade(preload: false) }
            publish()
            if removesFade || next != queue.next {
                do { try await preload() }
                catch {
                    try await save()
                    throw error
                }
            }
            try await save()
        }
    }

    func reorder(_ ids: [String]) async throws {
        guard queue.reorder(ids) else { throw PlaybackError.invalidQueue }
        do { try await preload() }
        catch {
            publish()
            try await save()
            throw error
        }
        publish()
        try await save()
    }

    func move(_ id: String, before targetID: String?) async throws {
        var order = queue.order
        guard id != targetID, let source = order.firstIndex(of: id) else { return }
        order.remove(at: source)
        let destination = targetID.flatMap { order.firstIndex(of: $0) }
        guard targetID == nil || destination != nil else { return }
        order.insert(id, at: destination ?? order.endIndex)
        guard order != queue.order else { return }
        try await reorder(order)
    }

    /// `previous` is why the outgoing attempt ends: manual navigation skips it,
    /// an automatic advance completes it.
    private func load(_ id: String, state requestedState: PlaybackState,
                      ending previous: PlaybackEndReason = .skipped) async throws {
        guard !metadataEdits.contains(id) else { throw LibraryError.busy }
        let previousID = previous == .completed ? state.current?.id : nil
        generation += 1
        let request = generation
        await finishFade(preload: false)
        guard request == generation else { return }
        guard let track = tracks[id], let folder = try await repository.accessibleFolder(for: track.path) else {
            throw PlaybackError.missingTrack
        }
        guard request == generation else { return }
        // The outgoing track's listening ends here even if the new load fails.
        record(listening.ended(previous, now: clock()))
        ticker?.cancel(); ticker = nil
        preloadedID = nil
        try await audio.load(path: track.path, folder: folder)
        guard request == generation else { return }
        try await applyGain(to: track)
        guard request == generation else { return }
        state.position = 0
        state.state = requestedState
        if requestedState == .playing {
            try await audio.play()
            guard request == generation else { return }
            state.positionSampledAt = .now
            record(listening.started(trackID: track.id, duration: track.duration, position: 0, now: clock()))
            await power.setActive(state.preventSleep)
            guard request == generation else { return }
            startTicker()
        } else {
            listening.selected(trackID: track.id, duration: track.duration, position: 0, now: clock())
        }
        try await preload()
        guard request == generation else { return }
        publish(reloadLyrics: true, advancedFrom: previousID)
        try await save()
    }

    private func preload() async throws {
        guard !fading else { return }
        prequeueRevision += 1
        let request = prequeueRevision
        preloadedID = nil
        await audio.clearEnqueued()
        guard request == prequeueRevision else { return }
        guard let next = queue.next, !metadataEdits.contains(next), let track = tracks[next],
              let folder = try await repository.accessibleFolder(for: track.path) else { return }
        guard request == prequeueRevision, queue.next == next, !metadataEdits.contains(next), !fading else { return }
        try await audio.enqueue(path: track.path, folder: folder)
        if request == prequeueRevision { preloadedID = next } else { try await preload() }
    }

    private func ended() async {
        guard state.state == .playing, !fading else { return }
        if let id = queue.current {
            let now = ProcessInfo.processInfo.systemUptime
            if let lastEnd, lastEnd.id == id, now - lastEnd.at < 0.1 { return }
            lastEnd = (id, now)
        }
        do {
            let previous = queue.current
            guard let id = queue.advance() else {
                if let previous { _ = queue.select(previous) }
                record(listening.ended(.completed, now: clock()))
                try await stop()
                return
            }
            // Hand off to the enqueued deck only when it holds this track. A missing,
            // stale, or rejected preload falls back to a hard load instead of failing.
            var handedOff = preloadedID == id
            preloadedID = nil
            if handedOff, state.crossfadeSeconds > 0, let track = tracks[id] {
                let request = generation
                let nextGain = try await gain(for: track, next: queue.next.flatMap { tracks[$0] })
                guard request == generation, queue.current == id else { return }
                do { try await audio.startPreloaded(nextGainDB: nextGain) } catch { handedOff = false }
                guard request == generation, queue.current == id else { return }
            }
            if handedOff {
                let request = generation
                state.position = 0
                state.current = tracks[id]
                let now = clock()
                record(listening.ended(.completed, now: now))
                if let track = tracks[id] {
                    record(listening.started(trackID: id, duration: track.duration, position: 0, now: now))
                }
                if let track = tracks[id] { try await applyGain(to: track) }
                try await preload()
                guard request == generation, queue.current == id else { return }
                publish(reloadLyrics: true, advancedFrom: previous)
                try await save()
            } else {
                try await load(id, state: .playing, ending: .completed)
            }
        } catch {
            state.error = error.localizedDescription
            try? await stop()
            publish()
        }
    }

    private func handle(_ event: PlaybackEvent) async {
        do {
            switch event {
            case .ended: await ended()
            case .play: try await play()
            case .pause: try await pause()
            case .next: try await next()
            case .previous: try await previous()
            case .seek(let seconds): try await seek(seconds)
            case .failure(let message):
                state.error = message
                try await stop()
            }
        } catch {
            state.error = error.localizedDescription
            publish()
        }
    }

    private func startTicker() {
        ticker?.cancel()
        ticker = Task { [audio] in
            while !Task.isCancelled {
                try? await Task.sleep(for: PlaybackSnapshot.positionSampleInterval)
                guard !Task.isCancelled else { break }
                let request = self.generation
                let value = await audio.position()
                guard !Task.isCancelled, request == self.generation, self.state.state == .playing else { continue }
                self.state.position = value
                self.tickListening(position: value)
                await self.maybeCrossfade()
                self.publish()
            }
        }
    }

    private func tickListening(position: Double) {
        guard let id = queue.current else { return }
        record(listening.tick(trackID: id, position: position, playing: state.state == .playing, now: clock()))
    }

    private func maybeCrossfade() async {
        guard !fading, startingCrossfadeID == nil, state.crossfadeSeconds > 0, state.state == .playing,
              let current = state.current, current.duration >= 2,
              let nextID = queue.next, preloadedID == nextID, let next = tracks[nextID] else { return }
        let remaining = Double(current.duration) - state.position
        let duration = min(Double(state.crossfadeSeconds), Double(current.duration) / 2)
        guard remaining <= duration, remaining > 0.4 else { return }
        do {
            let request = generation
            let queuedRequest = prequeueRevision
            var pending = queue
            _ = pending.advance()
            let incomingGain = try await gain(for: next, next: pending.next.flatMap { tracks[$0] })
            guard request == generation, queuedRequest == prequeueRevision, preloadedID == next.id,
                  queue.current == current.id, queue.next == next.id else { return }
            startingCrossfadeID = next.id
            do {
                try await audio.beginCrossfade(duration: duration, nextGainDB: incomingGain)
            } catch {
                startingCrossfadeID = nil
                // The adapter could not start the incoming deck; the track end hard-loads it.
                if request == generation { preloadedID = nil }
                return
            }
            startingCrossfadeID = nil
            guard request == generation else { return }
            preloadedID = nil
            fadingFrom = current.id
            _ = queue.advance()
            state.current = next
            state.position = 0
            state.crossfade = PlaybackCrossfade(incomingID: next.id, duration: duration, startedAt: .now)
            record(listening.crossfadeStarted(outgoingID: current.id, incomingID: next.id, duration: next.duration,
                                              fadeSeconds: duration, now: clock()))
            fadeTask?.cancel()
            fadeTask = Task {
                try? await Task.sleep(for: .seconds(duration + 0.3))
                guard !Task.isCancelled else { return }
                await self.fadeElapsed()
            }
            publish(advancedFrom: current.id)
            try await save()
        } catch is CancellationError {
            // The ticker was cancelled by a newer transport command; its result is stale.
        } catch {
            state.error = error.localizedDescription
            publish()
        }
    }

    /// Runs on `fadeTask` itself: detach it first so `finishFade` does not cancel
    /// the task that is doing the preload (SQLite reads honor cancellation).
    private func fadeElapsed() async {
        fadeTask = nil
        await finishFade()
    }

    private func finishFade(preload: Bool = true) async {
        guard fading else { return }
        fadeTask?.cancel(); fadeTask = nil
        fadingFrom = nil
        state.crossfade = nil
        record(listening.crossfadeFinished(now: clock()))
        await audio.finishCrossfade()
        if preload {
            do { try await self.preload() }
            catch is CancellationError {}
            catch { state.error = error.localizedDescription; publish() }
        }
    }

    private func save() async throws {
        let overrides = Dictionary(uniqueKeysWithValues: state.profiles.filter(\.builtIn).map { ($0.id, $0.gains) })
        let custom = state.profiles.filter { !$0.builtIn }
        try await repository.savePlayback(SavedPlayback(original: queue.original, order: queue.order,
            currentID: queue.current, position: state.position, volume: state.volume, muted: state.muted,
            shuffle: queue.shuffle, repeatMode: queue.repeatMode, crossfadeSeconds: state.crossfadeSeconds,
            maxQueueSize: state.maxQueueSize, eqEnabled: state.eqEnabled, activeEQ: state.activeEQ,
            eqPreamp: state.eqPreamp, stereoWidth: state.stereoWidth,
            eqOverrides: overrides, customEQ: custom,
            normalizationEnabled: state.normalizationEnabled,
            normalizationMode: state.normalizationMode, normalizationTarget: state.normalizationTarget,
            normalizationPreventClip: state.normalizationPreventClip, preventSleep: state.preventSleep,
            autoAdvanceNotifications: state.autoAdvanceNotifications))
    }

    /// Persists state and submits the final listening span; the composition root drains
    /// the listening recorder afterwards.
    func shutdown() async throws {
        endMoodRadio(publishChange: false)
        lyricsTask?.cancel(); lyricsTask = nil
        state.position = await audio.position()
        try await save()
        ticker?.cancel(); ticker = nil
        paletteTask?.cancel(); paletteTask = nil
        await finishFade(preload: false)
        record(listening.ended(.stopped, now: clock()))
        eventsTask?.cancel(); eventsTask = nil
        await audio.close()
        await power.setActive(false)
        for continuation in subscribers.values { continuation.finish() }
        subscribers.removeAll()
    }
}

nonisolated enum PlaybackError: Error { case emptyQueue, missingTrack, invalidQueue, audioUnavailable, analysisRequired }
