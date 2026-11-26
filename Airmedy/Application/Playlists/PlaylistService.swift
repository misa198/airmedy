import Foundation

nonisolated protocol PlaylistCoverFiles: Sendable {
    func importCover(_ url: URL, register: @Sendable (String) async throws -> Void) async throws
}

nonisolated protocol PlaylistFiles: Sendable {
    func readM3U8(_ url: URL) async throws -> M3U8Playlist
    func writeM3U8(name: String, tracks: [Track], to url: URL) async throws
}

/// Desktop `internal/app/playlist/playlist_service.go`. App-scoped and shared by every window.
actor PlaylistService {
    private let repository: any PlaylistRepository
    private let files: any PlaylistFiles
    private let artwork: any PlaylistCoverFiles
    private let palette: any ArtworkPaletteExtractor
    private let now: @Sendable () -> Date
    private let makeID: @Sendable () -> String
    private let trace: (@Sendable (String) -> Void)?
    private var subscribers: [UUID: AsyncStream<PlaylistChange>.Continuation] = [:]

    init(repository: any PlaylistRepository, artwork: any PlaylistCoverFiles, palette: any ArtworkPaletteExtractor,
         files: any PlaylistFiles,
         now: @escaping @Sendable () -> Date = { Date() },
         makeID: @escaping @Sendable () -> String = { UUID().uuidString.lowercased() },
         trace: (@Sendable (String) -> Void)? = nil) {
        self.repository = repository
        self.artwork = artwork
        self.files = files
        self.palette = palette
        self.now = now
        self.makeID = makeID
        self.trace = trace
    }

    func changes() -> AsyncStream<PlaylistChange> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<PlaylistChange>.makeStream()
        subscribers[id] = continuation
        continuation.onTermination = { [weak self] _ in Task { await self?.unsubscribe(id) } }
        return stream
    }

    private func unsubscribe(_ id: UUID) { subscribers.removeValue(forKey: id) }

    private func publish(_ change: PlaylistChange) {
        for subscriber in subscribers.values { subscriber.yield(change) }
    }

    /// Playlists edited outside this service (mobile reconciliation) refresh every window.
    func externallyChanged(playlistIDs: Set<String>) {
        publish(.playlists)
        for id in playlistIDs.sorted() { publish(.tracks(playlistID: id)) }
    }

    func shutdown() {
        for subscriber in subscribers.values { subscriber.finish() }
        subscribers.removeAll()
    }

    // MARK: Playlists

    func playlists() async throws -> [Playlist] { try await repository.playlists() }

    func playlist(id: String) async throws -> Playlist {
        guard let playlist = try await repository.playlist(id: id) else { throw PlaylistError.notFound }
        return playlist
    }

    func create(name: String, description: String = "", trackIDs: [String] = []) async throws -> Playlist {
        guard !name.isEmpty else { throw PlaylistError.emptyName }
        let date = now()
        let playlist = Playlist(id: makeID(), name: name, description: description, createdAt: date, updatedAt: date)
        try await repository.createPlaylist(playlist, trackIDs: trackIDs)
        publish(.playlists)
        return playlist
    }

    func previewImport(file: URL) async throws -> M3U8Playlist {
        try await files.readM3U8(file)
    }

    func exportM3U8(id: String, to url: URL) async throws {
        try editable(id)
        try Task.checkCancellation()
        let playlist = try await playlist(id: id)
        let tracks = try await tracks(of: playlist, cap: nil)
        try await files.writeM3U8(name: playlist.name, tracks: tracks, to: url)
    }

    func importM3U8(_ preview: M3U8Playlist, name: String, library: LibraryService) async throws -> Playlist {
        guard !name.isEmpty else { throw PlaylistError.emptyName }
        let ids = try await library.resolvePlaylistEntries(preview.entries)
        try Task.checkCancellation()
        return try await create(name: name, trackIDs: ids)
    }

    func createSmart(name: String, description: String = "", config: SmartPlaylistConfig) async throws -> Playlist {
        guard !name.isEmpty else { throw PlaylistError.emptyName }
        try config.validate()
        let date = now()
        let playlist = Playlist(id: makeID(), name: name, description: description, isSmart: true,
                                smartConfig: config, createdAt: date, updatedAt: date)
        try await repository.createPlaylist(playlist, trackIDs: [])
        trace?("Created smart playlist \(playlist.id): \(config.root.ruleCount) rules, live \(config.liveUpdating)")
        publish(.playlists)
        return playlist
    }

    func update(id: String, name: String, description: String) async throws {
        guard !name.isEmpty else { throw PlaylistError.emptyName }
        try editable(id)
        try await repository.updateDetails(id: id, name: name, description: description, at: now())
        publish(.playlists)
    }

    func updateSmartRules(id: String, config: SmartPlaylistConfig, name: String? = nil) async throws {
        try editable(id)
        if let name, name.isEmpty { throw PlaylistError.emptyName }
        let playlist = try await playlist(id: id)
        guard playlist.isSmart else { throw PlaylistError.notSmart }
        try config.validate()
        // Saving again (even unchanged) is the only way to refresh a frozen snapshot.
        try await repository.updateSmartRules(id: id, config: config, name: name, at: now())
        trace?("Updated smart playlist \(id): \(config.root.ruleCount) rules, live \(config.liveUpdating)")
        publish(.rules(playlistID: id))
    }

    func delete(id: String) async throws {
        try editable(id)
        try await repository.deletePlaylist(id: id)
        publish(.playlists)
    }

    func togglePinned(id: String) async throws -> Bool {
        let pinned = try await repository.togglePinned(id: id, at: now())
        publish(.playlists)
        return pinned
    }

    // MARK: Tracks

    func tracks(id: String) async throws -> [Track] { try await tracks(of: playlist(id: id), cap: nil) }

    /// At most `limit` tracks (e.g. a 4-track artwork mosaic) without evaluating a full match.
    func previewTracks(id: String, limit: Int) async throws -> [Track] {
        guard limit > 0 else { throw PlaylistError.invalidLimit }
        return try await tracks(of: playlist(id: id), cap: limit)
    }

    private func tracks(of playlist: Playlist, cap: Int?) async throws -> [Track] {
        // Favorites is virtual: never read from stored membership.
        if playlist.isFavorites { return try await repository.matchingTracks(.favorites, cap: cap) }
        guard playlist.isSmart else { return try await repository.playlistTracks(id: playlist.id, limit: cap) }
        guard let config = playlist.smartConfig else { throw PlaylistError.invalidRule }
        if config.liveUpdating { return try await repository.matchingTracks(config, cap: cap) }
        return try await repository.playlistTracks(id: playlist.id, limit: cap)
    }

    func addTracks(id: String, trackIDs: [String]) async throws {
        guard !trackIDs.isEmpty else { return }
        try await manual(id)
        try await repository.appendTracks(playlistID: id, trackIDs: trackIDs)
        publish(.tracks(playlistID: id))
    }

    func removeTracks(id: String, trackIDs: [String]) async throws {
        guard !trackIDs.isEmpty else { return }
        try await manual(id)
        try Task.checkCancellation()
        try await repository.removeTracks(playlistID: id, trackIDs: trackIDs)
        publish(.tracks(playlistID: id))
    }

    /// Places `trackID` between its new neighbours; nil means the start or end of the playlist.
    func moveTrack(id: String, trackID: String, after previousID: String?, before nextID: String?) async throws {
        try await manual(id)
        try await repository.moveTrack(playlistID: id, trackID: trackID, after: previousID, before: nextID)
        publish(.tracks(playlistID: id))
    }

    func playlistIDs(containing trackID: String) async throws -> [String] {
        try await repository.playlistIDs(containing: trackID)
    }

    // MARK: Artwork

    func setArtwork(id: String, file: URL) async throws {
        _ = try await playlist(id: id)
        try await artwork.importCover(file) { [repository, now] key in
            try await repository.setArtwork(id: id, key: key, at: now())
        }
        publish(.playlists)
    }

    /// Clears the reference; the cached file is released by the next artwork cleanup.
    func removeArtwork(id: String) async throws {
        try await repository.setArtwork(id: id, key: nil, at: now())
        publish(.playlists)
    }

    func colors(id: String) async throws -> ThemeColors? {
        guard let key = try await playlist(id: id).artworkKey, !key.isEmpty else { return nil }
        return try await palette.palette(for: key)
    }

    // MARK: Guards

    /// Favorites keeps a fixed identity; only its artwork and pin are user-editable.
    private func editable(_ id: String) throws {
        guard id != Playlist.favoritesID else { throw PlaylistError.systemPlaylist }
    }

    /// Smart membership is computed (or frozen) from rules, never hand-edited.
    private func manual(_ id: String) async throws {
        try editable(id)
        guard !(try await playlist(id: id)).isSmart else { throw PlaylistError.smartTracksLocked }
    }
}
