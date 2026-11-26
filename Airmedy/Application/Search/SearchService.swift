import Foundation

nonisolated struct AlbumSummary: Sendable, Equatable, Identifiable {
    var id: String
    var title: String
    var artworkKey: String
    var artists: [ArtistReference]
}

nonisolated struct ArtistSummary: Sendable, Equatable, Identifiable {
    var id: String
    var name: String
    /// Manual, then local, then online artwork, like desktop artist DTOs.
    var artworkKey: String
}

/// Desktop `internal/infra/wails/search_service.go` `SearchResultSet`.
nonisolated struct SearchResults: Sendable, Equatable {
    var tracks: [Track] = []
    var albums: [AlbumSummary] = []
    var artists: [ArtistSummary] = []
    var playlists: [Playlist] = []
    /// The first four tracks of each playlist, for its artwork mosaic.
    var playlistTracks: [String: [Track]] = [:]
    var composers: [Composer] = []

    var isEmpty: Bool {
        tracks.isEmpty && albums.isEmpty && artists.isEmpty && playlists.isEmpty && composers.isEmpty
    }
}

nonisolated protocol SearchRepository: Sendable {
    /// Ranked hits, best first, at most `SearchQuery.limit`.
    func search(_ query: SearchQuery) async throws -> [SearchHit]
    func playbackTracks(ids: [String]) async throws -> [Track]
    func albumSummaries(ids: [String]) async throws -> [AlbumSummary]
    func artistSummaries(ids: [String]) async throws -> [ArtistSummary]
    func composers(ids: [String]) async throws -> [Composer]
    func playlists(ids: [String]) async throws -> [Playlist]
}

/// Resolves index hits to library entities in ranked order. App-scoped and shared by every window.
actor SearchService {
    static let playlistPreviewLimit = 4
    private let repository: any SearchRepository
    private let playlistPreview: @Sendable (String) async throws -> [Track]

    init(repository: any SearchRepository,
         playlistPreview: @escaping @Sendable (String) async throws -> [Track] = { _ in [] }) {
        self.repository = repository
        self.playlistPreview = playlistPreview
    }

    func search(_ text: String) async throws -> SearchResults {
        let query = SearchQuery(text)
        guard !query.isEmpty else { return SearchResults() }
        let hits = try await repository.search(query)
        try Task.checkCancellation()

        var seen = Set<String>()
        var ids: [SearchDocumentType: [String]] = [:]
        for hit in hits where seen.insert("\(hit.type.rawValue):\(hit.id)").inserted {
            ids[hit.type, default: []].append(hit.id)
        }
        // Entities removed after the hit was indexed are skipped, like desktop.
        func ordered<T: Identifiable>(_ type: SearchDocumentType, _ load: ([String]) async throws -> [T])
            async throws -> [T] where T.ID == String {
            guard let wanted = ids[type], !wanted.isEmpty else { return [] }
            let found = Dictionary(try await load(wanted).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            try Task.checkCancellation()
            return wanted.compactMap { found[$0] }
        }

        var results = SearchResults()
        results.tracks = try await ordered(.track) { try await repository.playbackTracks(ids: $0) }
        results.albums = try await ordered(.album) { try await repository.albumSummaries(ids: $0) }
        results.artists = try await ordered(.artist) { try await repository.artistSummaries(ids: $0) }
        results.playlists = try await ordered(.playlist) { try await repository.playlists(ids: $0) }
        results.composers = try await ordered(.composer) { try await repository.composers(ids: $0) }
        for playlist in results.playlists {
            // Desktop omits a mosaic whose tracks fail to load rather than failing the search.
            do {
                results.playlistTracks[playlist.id] = Array(try await playlistPreview(playlist.id)
                    .prefix(Self.playlistPreviewLimit))
            } catch is CancellationError {
                throw CancellationError()
            } catch {}
        }
        return results
    }
}
