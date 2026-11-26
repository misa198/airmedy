import XCTest
@testable import Airmedy

private struct UnusedFiles: LibraryFiles {
    func select(_ url: URL) async throws -> AccessibleFolder { throw LibraryError.unavailableFolder }
    func scan(_ folder: AccessibleFolder) async throws -> FolderScan { FolderScan(files: [], imageDirectories: []) }
    func audioFile(at path: String, in folder: AccessibleFolder) throws -> ScanFile {
        throw LibraryError.invalidMetadata
    }
    func withAccess<T: Sendable>(_ folder: AccessibleFolder, operation: @Sendable () async throws -> T) async throws -> T {
        try await operation()
    }
    func refreshedBookmark(_ folder: AccessibleFolder) async throws -> Data? { nil }
    func artistImage(directory: String) async throws -> Data? { nil }
}

private struct UnusedExtractor: MetadataExtractor {
    func extract(_ file: ScanFile) async throws -> MetadataRead { throw LibraryError.invalidMetadata }
}

private struct UnusedArtwork: ArtworkCache {
    func save(_ data: Data) async throws -> String { "" }
    func artwork(for key: String, size: ArtworkSize) async throws -> Data? { nil }
    func cleanup(activeKeys: @Sendable () async throws -> Set<String>) async throws {}
}

private extension SQLiteStore {
    func clearSearchDocuments() throws { try database().run("DELETE FROM search_documents") }
}

@MainActor
final class SearchTests: XCTestCase {
    private func store() async throws -> SQLiteStore {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = SQLiteStore()
        try await store.open(url: directory.appendingPathComponent("search.sqlite"))
        addTeardownBlock {
            await store.close()
            try? FileManager.default.removeItem(at: directory)
        }
        return store
    }

    @discardableResult
    private func importTrack(_ store: SQLiteStore, path: String, title: String, artist: String, album: String,
                             genre: String = "", composer: String = "") async throws -> TrackImport {
        var metadata = MetadataRead(track: Track(), album: Album())
        metadata.track.path = path
        metadata.track.title = title
        metadata.track.rawArtistNames = artist
        metadata.track.rawGenreNames = genre
        metadata.track.rawComposerNames = composer
        metadata.track.mtime = 1
        metadata.album.title = album
        let value = try LibraryPolicy.build(metadata, settings: LibrarySettings(), identity: MD5LibraryIdentity().id)
        try await store.persist(value)
        return value
    }

    private func hits(_ store: SQLiteStore, _ text: String) async throws -> [SearchHit] {
        try await store.search(SearchQuery(text))
    }

    // Desktop internal/infra/bleve/bleve_test.go TestBleveSearchService.
    func testDesktopRegressionTitleArtistAndStopWords() async throws {
        let store = try await store()
        let bohemian = try await importTrack(store, path: "/Music/1.flac", title: "Bohemian Rhapsody",
                                             artist: "Queen", album: "A Night at the Opera")
        try await importTrack(store, path: "/Music/2.flac", title: "More Than You Know",
                              artist: "Axwell /\\ Ingrosso", album: "More Than You Know")

        let title = try await hits(store, "Bohemian")
        XCTAssertEqual(title.first?.id, bohemian.track.id)
        XCTAssertEqual(title.first?.type, .track)
        let artist = try await hits(store, "Queen")
        XCTAssertFalse(artist.isEmpty)
        // The analyzer keeps stop words such as "more" and "than".
        let stopWords = try await hits(store, "more than")
        XCTAssertFalse(stopWords.isEmpty)
    }

    func testFoldedPrefixTermsMustAllMatchAndPhraseRanksFirst() async throws {
        let store = try await store()
        let vietnamese = try await importTrack(store, path: "/Music/v.flac", title: "Đi Theo Bóng Mặt Trời",
                                               artist: "Đen Vâu", album: "Đen")
        let phrase = try await importTrack(store, path: "/Music/p.flac", title: "More Than You Know",
                                           artist: "Axwell", album: "Single")
        let scattered = try await importTrack(store, path: "/Music/s.flac", title: "Than Ever More",
                                              artist: "Other", album: "Other")

        let accentless = try await hits(store, "den vau")
        XCTAssertTrue(accentless.contains { $0.id == vietnamese.track.id && $0.type == .track })
        let uppercase = try await hits(store, "ĐI THEO")
        XCTAssertTrue(uppercase.contains { $0.id == vietnamese.track.id })
        let prefixes = try await hits(store, "mat* tro")
        XCTAssertTrue(prefixes.contains { $0.id == vietnamese.track.id })
        // Every term is required (desktop conjunction), across any indexed field.
        let acrossFields = try await hits(store, "more axwell")
        XCTAssertTrue(acrossFields.contains { $0.id == phrase.track.id })
        let unmatched = try await hits(store, "more vau")
        XCTAssertFalse(unmatched.contains { $0.type == .track })

        let ranked = try await hits(store, "more than").filter { $0.type == .track }.map(\.id)
        XCTAssertEqual(ranked.first, phrase.track.id)
        XCTAssertTrue(ranked.contains(scattered.track.id))
    }

    func testEntityDocumentsFollowImportsDeletesAndPlaylists() async throws {
        let store = try await store()
        let value = try await importTrack(store, path: "/Music/a/1.flac", title: "Song", artist: "Singer; Guest",
                                          album: "Record", genre: "Jazz", composer: "Writer")
        let types = Set(try await hits(store, "singer").map(\.type))
        XCTAssertEqual(types, [.track, .album, .artist])
        var found = try await hits(store, "writer")
        XCTAssertEqual(found.map(\.type), [.composer])
        found = try await hits(store, "jazz")
        XCTAssertEqual(found.map(\.type), [.track])

        let date = Date(timeIntervalSince1970: 0)
        try await store.createPlaylist(Playlist(id: "p", name: "Road Trip", description: "Summer", createdAt: date, updatedAt: date))
        found = try await hits(store, "summer")
        XCTAssertEqual(found.map(\.id), ["p"])
        try await store.updateDetails(id: "p", name: "Night Drive", description: "", at: date)
        found = try await hits(store, "road")
        XCTAssertTrue(found.isEmpty)
        found = try await hits(store, "night drive")
        XCTAssertEqual(found.map(\.id), ["p"])
        try await store.deletePlaylist(id: "p")
        found = try await hits(store, "night")
        XCTAssertTrue(found.isEmpty)

        // Reconciliation deletes the track and orphaned entities in one transaction.
        let deleted = try await store.reconcile(root: "/Music/a", found: [])
        XCTAssertEqual(deleted, [value.track.id])
        found = try await hits(store, "singer") + hits(store, "writer")
        XCTAssertTrue(found.isEmpty)
        let remaining = try await store.searchDocumentCount()
        XCTAssertEqual(remaining, 0)
    }

    func testUntrustedQuerySyntaxIsInert() async throws {
        let store = try await store()
        let acdc = try await importTrack(store, path: "/Music/acdc.flac", title: "Thunderstruck", artist: "AC/DC", album: "X")
        for text in ["\"", "(", "a OR", "NEAR(x y)", "title:x", "-x", "^x", "*", "   "] {
            _ = try await hits(store, text)
        }
        XCTAssertTrue(SearchQuery("* \" ( ").isEmpty)
        let joined = try await hits(store, "ac/dc")
        XCTAssertTrue(joined.contains { $0.id == acdc.track.id })
        let partial = try await hits(store, "ac/d")
        XCTAssertTrue(partial.contains { $0.id == acdc.track.id })
    }

    func testRebuildRestoresIndexAndCancellationKeepsPreviousIndex() async throws {
        let store = try await store()
        let value = try await importTrack(store, path: "/Music/1.flac", title: "Bohemian Rhapsody",
                                          artist: "Queen", album: "Opera")
        let date = Date(timeIntervalSince1970: 0)
        try await store.createPlaylist(Playlist(id: "p", name: "Queen Mix", createdAt: date, updatedAt: date))
        let before = try await hits(store, "queen").map(\.id).sorted()
        let count = try await store.searchDocumentCount()

        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await store.rebuildSearchIndex()
        }
        do {
            try await cancelled.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {}
        let afterCancel = try await store.searchDocumentCount()
        XCTAssertEqual(afterCancel, count)

        // A pre-search database has library rows but no documents.
        try await store.clearSearchDocuments()
        let service = LibraryService(repository: store, files: UnusedFiles(), extractor: UnusedExtractor(),
                                     artwork: UnusedArtwork(), identity: MD5LibraryIdentity())
        await service.rebuildSearchIndexIfEmpty()
        await service.waitForSync()
        let snapshot = await service.currentSnapshot()
        XCTAssertEqual(snapshot.phase, .complete)
        XCTAssertTrue(snapshot.background)
        let rebuilt = try await store.searchDocumentCount()
        // Like desktop ReindexAll, a rebuild also indexes the seeded Favorites playlist.
        XCTAssertEqual(rebuilt, count + 1)
        let after = try await hits(store, "queen").map(\.id).sorted()
        XCTAssertEqual(after, before)
        XCTAssertTrue(before.contains(value.track.id) && before.contains("p"))

        // A non-empty index is left alone; a user-triggered rebuild shows foreground progress.
        await service.rebuildSearchIndexIfEmpty()
        let skipped = await service.currentSnapshot()
        XCTAssertFalse(skipped.busy)
        XCTAssertTrue(skipped.background)
        await service.optimizeSearch()
        await service.waitForSync()
        let optimized = await service.currentSnapshot()
        XCTAssertFalse(optimized.background)
        XCTAssertEqual(optimized.phase, .complete)
        await service.shutdown()
    }

    func testServiceResolvesHitsInRankOrderWithPlaylistPreview() async throws {
        let store = try await store()
        let track = try await importTrack(store, path: "/Music/1.flac", title: "Blue", artist: "Blue Band", album: "Blue Album")
        let date = Date(timeIntervalSince1970: 0)
        try await store.createPlaylist(Playlist(id: "p", name: "Blue Mix", createdAt: date, updatedAt: date))
        let service = SearchService(repository: store, playlistPreview: { id in
            XCTAssertEqual(id, "p")
            return Array(repeating: track.track, count: 6)
        })

        let results = try await service.search("blue")
        XCTAssertEqual(results.tracks.map(\.id), [track.track.id])
        XCTAssertEqual(results.tracks.first?.artists.map(\.name), ["Blue Band"])
        XCTAssertEqual(results.albums.map(\.title), ["Blue Album"])
        XCTAssertEqual(results.albums.first?.artists.map(\.name), ["Blue Band"])
        XCTAssertEqual(results.artists.map(\.name), ["Blue Band"])
        XCTAssertEqual(results.playlists.map(\.id), ["p"])
        XCTAssertEqual(results.playlistTracks["p"]?.count, SearchService.playlistPreviewLimit)
        let empty = try await service.search("  * ")
        XCTAssertTrue(empty.isEmpty)
    }

    // Desktop frontend/src/stores/search.spec.ts.
    func testModelRefreshKeepsVisibleResultsAndRejectsStaleResponses() async throws {
        let model = SearchModel(debounce: .milliseconds(1))
        let old = SearchResults(tracks: [Track(id: "old")])
        let fresh = SearchResults(tracks: [Track(id: "new")])
        model.search("old album") { _ in old }
        try await waitUntil { model.results == old }
        XCTAssertFalse(model.loading)

        await model.refresh { query in
            XCTAssertEqual(query, "old album")
            return fresh
        }
        XCTAssertEqual(model.results, fresh)
        XCTAssertFalse(model.loading)

        let gate = AsyncStream<Void>.makeStream()
        model.search("slow") { _ in
            for await _ in gate.stream { break }
            return old
        }
        model.search("latest") { _ in fresh }
        try await waitUntil { model.query == "latest" && !model.loading }
        gate.continuation.yield(())
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(model.results, fresh)

        model.search("   ") { _ in old }
        XCTAssertNil(model.results)
        XCTAssertFalse(model.loading)
        model.search("broken") { _ in throw LibraryError.storageClosed }
        try await waitUntil { model.failed }
        XCTAssertNil(model.results)
        model.clear()
        XCTAssertEqual(model.query, "")
        XCTAssertFalse(model.failed)
    }

    private func waitUntil(_ predicate: () -> Bool) async throws {
        for _ in 0..<200 where !predicate() { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(predicate())
    }
}
