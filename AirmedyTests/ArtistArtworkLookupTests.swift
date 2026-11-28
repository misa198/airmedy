import Synchronization
import XCTest
@testable import Airmedy

final class ArtistArtworkLookupTests: XCTestCase {
    private let image = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAABgAAAAYCAIAAABvFaqvAAAAH0lEQVR4nGN4JXSSKohh1KBRg0YNGjVo1KBRgwbeIADcePtui0enLwAAAABJRU5ErkJggg==")!

    func testOrderedFallbackAndReopenFromV12() async throws {
        let directory = try temporaryDirectory()
        let url = directory.appendingPathComponent("library.sqlite")
        do {
            let db = try SQLiteConnection(url: url)
            try SQLiteMigrations.apply(Array(SQLiteMigrations.current.prefix(12)), to: db)
            try db.run("""
                INSERT INTO artists (id,name,sort_name,normalization_key,created_at,updated_at,artwork_key_local)
                VALUES ('new','Artist','Artist','artist','','',NULL),
                       ('miss','Unknown','Unknown','unknown','','',NULL),
                       ('local','Local','Local','local','','','local-key')
                """)
        }
        let store = SQLiteStore()
        try await store.open(url: url)
        let files = LookupPlugins()
        let cache = DiskArtworkCache(directory: directory.appendingPathComponent("artwork"))
        let png = image
        let downloads = ArtworkDownloads { url in
            url.lastPathComponent == "invalid" ? Data("not an image".utf8) : png
        }
        let logs = Mutex<[String]>([])
        let lookup = try await makeLookup(store: store, files: files, cache: cache, downloads: downloads, enableFetching: false,
                                          trace: { line in logs.withLock { $0.append(line) } })

        let updates = await lookup.updates(id: "new")
        let observing = expectation(description: "List reads the initial artwork")
        let artworkChanged = expectation(description: "List observes the saved artwork")
        let observation = Task {
            var iterator = updates.makeAsyncIterator()
            if await iterator.next() != nil { observing.fulfill() }
            if await iterator.next() != nil { artworkChanged.fulfill() }
        }
        await fulfillment(of: [observing], timeout: 3)
        let local = await lookup.storedKey(id: "local")
        XCTAssertEqual(local, "local-key")
        let missingKey = await lookup.storedKey(id: "new")
        XCTAssertNil(missingKey)
        let listLoads = await files.loads
        XCTAssertTrue(listLoads.isEmpty)
        let defaultEnabled = try await store.artistArtworkAutomaticFetchEnabled()
        XCTAssertFalse(defaultEnabled)
        let disabledExisting = await lookup.ensure(id: "local")
        let disabledMissing = await lookup.ensure(id: "new")
        let disabledLoads = await files.loads
        let disabledState = try await store.artistArtworkState(id: "new")
        XCTAssertEqual(disabledExisting, "local-key")
        XCTAssertNil(disabledMissing)
        XCTAssertTrue(disabledLoads.isEmpty)
        XCTAssertEqual(disabledState?.attempted, false)
        try await store.saveArtistArtworkAutomaticFetchEnabled(true)
        let downloadedKey = await lookup.ensure(id: "new")
        let key = try XCTUnwrap(downloadedKey)
        await fulfillment(of: [artworkChanged], timeout: 3)
        observation.cancel()
        let listKey = await lookup.storedKey(id: "new")
        XCTAssertEqual(listKey, key)
        let asset = try Data(contentsOf: directory.appendingPathComponent("artwork").appendingPathComponent(key))
        XCTAssertEqual(asset, image)
        let loadedProviders = await files.loads
        XCTAssertEqual(loadedProviders, ["error", "ambiguous", "match"])
        let downloadedPaths = await downloads.paths
        XCTAssertEqual(downloadedPaths, ["invalid", "valid"])

        let database = try SQLiteConnection(url: url)
        let provenance = try database.rows("SELECT artwork_provider_online, artwork_source_online FROM artists WHERE id='new'")
        XCTAssertEqual(provenance.first?["artwork_provider_online"], .text("match"))
        XCTAssertEqual(provenance.first?["artwork_source_online"], .text("https://example.test/valid"))

        let miss = await lookup.ensure(id: "miss")
        XCTAssertNil(miss)
        let finishedLoads = await files.loads
        XCTAssertEqual(Array(finishedLoads.suffix(4)), ["error", "ambiguous", "match", "later"])
        _ = await lookup.ensure(id: "local")
        _ = await lookup.ensure(id: "miss")
        let messages = logs.withLock { $0 }
        XCTAssertTrue(messages.contains("artist artwork lookup skipped artist_id=local reason=saved_artwork"))
        XCTAssertTrue(messages.contains("artist artwork lookup skipped artist_id=miss reason=already_attempted"))
        XCTAssertTrue(messages.contains("artist artwork lookup started artist_id=new"))
        await lookup.shutdown()
        await store.close()
        try await store.open(url: url)
        let persistedSetting = try await store.artistArtworkAutomaticFetchEnabled()
        XCTAssertTrue(persistedSetting)
        let reopened = try await makeLookup(store: store, files: files, cache: cache, downloads: downloads, enableFetching: false)
        let reopenedKey = await reopened.ensure(id: "new")
        XCTAssertEqual(reopenedKey, key)
        let reopenedMiss = await reopened.ensure(id: "miss")
        XCTAssertNil(reopenedMiss)
        let reopenedLoads = await files.loads
        XCTAssertEqual(reopenedLoads, finishedLoads)
        await reopened.shutdown()
        await store.close()
    }

    func testConcurrentViewsShareLookupAndCancelledQueuedArtistDoesNotStart() async throws {
        let directory = try temporaryDirectory()
        let store = SQLiteStore()
        let databaseURL = directory.appendingPathComponent("library.sqlite")
        try await store.open(url: databaseURL)
        for id in ["first", "second", "queued"] {
            let artist = Artist(id: id, name: id, normalizationKey: id, sortName: id)
            try await store.persist(TrackImport(track: Track(id: id, path: "/fixture/\(id)"), album: Album(),
                                                artists: [artist], albumArtists: [], genres: [], composers: [], lyrics: ""))
        }
        let gate = ArtworkGate()
        let started = expectation(description: "Two downloads started")
        started.expectedFulfillmentCount = 2
        let png = image
        let downloads = ArtworkDownloads { _ in
            started.fulfill()
            await gate.wait()
            return png
        }
        let cache = DiskArtworkCache(directory: directory.appendingPathComponent("artwork"))
        let lookup = try await makeLookup(store: store, files: LookupPlugins(), cache: cache, downloads: downloads,
                                          order: [.init(id: "all"), .init(id: "wikimedia", enabled: false)])

        let list = Task { await lookup.ensure(id: "first") }
        let details = Task { await lookup.ensure(id: "first") }
        let second = Task { await lookup.ensure(id: "second") }
        await fulfillment(of: [started], timeout: 3)
        let queued = Task { await lookup.ensure(id: "queued") }
        queued.cancel()
        let cancelled = await queued.value
        XCTAssertNil(cancelled)
        let currentTracks = try await store.artistDetails(id: "first")?.tracks.map(\.id)
        XCTAssertEqual(currentTracks, ["first"])
        try await store.finishArtistArtwork(id: "second", name: "changed", key: nil, source: nil)
        try await lookup.saveManualArtwork(id: "second", data: png)
        let manualKey = await lookup.storedKey(id: "second")
        XCTAssertNotNil(manualKey)
        await gate.release()
        let listKey = await list.value
        let detailsKey = await details.value
        XCTAssertNotNil(listKey)
        XCTAssertEqual(detailsKey, listKey)
        let secondKey = await second.value
        XCTAssertEqual(secondKey, manualKey)
        let paths = await downloads.paths
        XCTAssertEqual(paths.sorted(), ["first", "second"])
        let queuedState = try await store.artistArtworkState(id: "queued")
        XCTAssertEqual(queuedState?.attempted, false)
        let manualState = try await store.artistArtworkState(id: "second")
        XCTAssertEqual(manualState?.attempted, false)
        await lookup.shutdown()
        await store.close()
        try await store.open(url: databaseURL)
        let reopenedKey = try await store.artistArtworkState(id: "second")?.key
        XCTAssertEqual(reopenedKey, manualKey)
        await store.close()
    }

    func testManualSearchReturnsOrderedChoicesWithAutomaticFetchingOff() async throws {
        let directory = try temporaryDirectory()
        let store = SQLiteStore()
        try await store.open(url: directory.appendingPathComponent("library.sqlite"))
        let cache = DiskArtworkCache(directory: directory.appendingPathComponent("artwork"))
        let png = image
        let downloads = ArtworkDownloads { _ in png }
        let files = LookupPlugins()
        let lookup = try await makeLookup(store: store, files: files, cache: cache, downloads: downloads,
                                          enableFetching: false)

        let result = try await lookup.searchArtwork(name: "  Alias  ")
        XCTAssertTrue(result.hasEnabledProviders)
        XCTAssertTrue(result.failedProviders)
        XCTAssertEqual(result.results.map(\.candidate.imageURL.lastPathComponent),
                       ["wrong1", "wrong2", "wrong3", "invalid", "valid", "wrong3", "invalid", "valid"])
        XCTAssertEqual(result.results.map(\.providerName),
                       ["Ambiguous Images", "Ambiguous Images", "Match Images", "Match Images", "Match Images",
                        "Later Images", "Later Images", "Later Images"])
        XCTAssertEqual(result.results.first?.candidate.artistName, "Alias")
        let loaded = await files.loads
        XCTAssertEqual(loaded, ["error", "ambiguous", "match", "later"])
        let pathsBeforeSelection = await downloads.paths
        XCTAssertTrue(pathsBeforeSelection.isEmpty)
        let hit = try XCTUnwrap(result.results.first)
        let bytes = try await lookup.downloadArtwork(hit)
        XCTAssertEqual(bytes, png)

        try await store.saveArtistArtworkProviderPreferences([.init(id: "wikimedia", enabled: false)])
        let noProviders = try await lookup.searchArtwork(name: "Alias")
        XCTAssertFalse(noProviders.hasEnabledProviders)
        XCTAssertTrue(noProviders.results.isEmpty)
        await lookup.shutdown()
        await store.close()
    }

    func testCancelledManualSearchSkipsRemainingProviders() async throws {
        let directory = try temporaryDirectory()
        let store = SQLiteStore()
        try await store.open(url: directory.appendingPathComponent("library.sqlite"))
        let gate = ArtworkGate()
        let started = expectation(description: "First enabled provider starts")
        let files = LookupPlugins { id in
            if id == "ambiguous" {
                started.fulfill()
                await gate.wait()
            }
        }
        let cache = DiskArtworkCache(directory: directory.appendingPathComponent("artwork"))
        let lookup = try await makeLookup(store: store, files: files, cache: cache,
                                          downloads: ArtworkDownloads { _ in Data() }, enableFetching: false)
        let task = Task { try await lookup.searchArtwork(name: "Artist") }
        await fulfillment(of: [started], timeout: 3)
        task.cancel()
        await gate.release()
        do {
            _ = try await task.value
            XCTFail("A cancelled search must not return results")
        } catch is CancellationError {}
        let loaded = await files.loads
        XCTAssertEqual(loaded, ["error", "ambiguous"])
        await lookup.shutdown()
        await store.close()
    }

    func testManualArtworkRejectsInvalidFileAndPreservesImageOnWriteFailure() async throws {
        let directory = try temporaryDirectory()
        let databaseURL = directory.appendingPathComponent("library.sqlite")
        let store = SQLiteStore()
        try await store.open(url: databaseURL)
        let db = try SQLiteConnection(url: databaseURL)
        try db.run("""
            INSERT INTO artists (id,name,sort_name,normalization_key,created_at,updated_at,artwork_key_local)
            VALUES ('artist','Name','Name','name','','','local-key')
            """)
        let cache = DiskArtworkCache(directory: directory.appendingPathComponent("artwork"))
        let lookup = try await makeLookup(store: store, files: LookupPlugins(), cache: cache,
                                         downloads: ArtworkDownloads { _ in Data() }, enableFetching: false)
        let file = directory.appendingPathComponent("not-an-image.jpg")
        try Data("invalid".utf8).write(to: file)
        do {
            _ = try await NativeMetadataArtworkFiles().read(file)
            XCTFail("The file extension alone must not validate artwork")
        } catch MetadataEditError.invalidArtwork {}

        try db.executeScript("""
            CREATE TRIGGER fail_artwork BEFORE UPDATE OF artwork_key_manual ON artists
            BEGIN SELECT RAISE(ABORT, 'fixture write failure'); END;
            """)
        do {
            try await lookup.saveManualArtwork(id: "artist", data: image)
            XCTFail("The write error must reach the editor")
        } catch is SQLiteFailure {}
        let unchanged = await lookup.storedKey(id: "artist")
        XCTAssertEqual(unchanged, "local-key")
        try db.executeScript("DROP TRIGGER fail_artwork")

        let updates = await lookup.updates(id: "artist")
        let observing = expectation(description: "Visible artist reads initial state")
        let changed = expectation(description: "Visible artist observes the manual change")
        let observation = Task {
            var iterator = updates.makeAsyncIterator()
            if await iterator.next() != nil { observing.fulfill() }
            if await iterator.next() != nil { changed.fulfill() }
        }
        await fulfillment(of: [observing], timeout: 3)
        try await lookup.saveManualArtwork(id: "artist", data: image)
        await fulfillment(of: [changed], timeout: 3)
        observation.cancel()
        let saved = await lookup.storedKey(id: "artist")
        XCTAssertNotNil(saved)
        XCTAssertNotEqual(saved, unchanged)
        await lookup.shutdown()
        await store.close()
    }

    private func makeLookup(store: SQLiteStore, files: LookupPlugins, cache: DiskArtworkCache, downloads: ArtworkDownloads,
                            enableFetching: Bool = true,
                            order: [ArtistArtworkProviderPreference] = [
                                .init(id: "disabled", enabled: false), .init(id: "error"), .init(id: "ambiguous"),
                                .init(id: "match"), .init(id: "later"), .init(id: "wikimedia", enabled: false)
                            ], trace: (@Sendable (String) -> Void)? = nil) async throws -> ArtistArtworkLookup {
        try await store.saveArtistArtworkProviderPreferences(order)
        if enableFetching { try await store.saveArtistArtworkAutomaticFetchEnabled(true) }
        let musicBrainz = MusicBrainzService(cache: store, transport: MusicBrainzTestTransport([]))
        let plugins = ArtistArtworkPluginService(store: files, settings: store, musicBrainz: musicBrainz)
        return ArtistArtworkLookup(repository: store, cache: cache, plugins: plugins, download: downloads.get,
                                   report: { _ in }, trace: trace)
    }

    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }
}

private actor LookupPlugins: ArtistArtworkPluginStore {
    private(set) var loads: [String] = []
    private let beforeLoad: (@Sendable (String) async -> Void)?

    init(beforeLoad: (@Sendable (String) async -> Void)? = nil) { self.beforeLoad = beforeLoad }

    func provider(id: String) async throws -> any ArtistArtworkProvider {
        loads.append(id)
        await beforeLoad?(id)
        return LookupProvider(id: id)
    }

    func inspect(id: String) -> ArtistArtworkPlugin { .init(id: id, name: id, bundled: false) }
    func install(archive: URL) throws -> String { throw URLError(.unsupportedURL) }
    func remove(id: String) throws { throw URLError(.unsupportedURL) }
}

private nonisolated struct LookupProvider: ArtistArtworkProvider {
    let id: String
    var name: String { "\(id.capitalized) Images" }
    let requiresMusicBrainz = false
    let imageHosts = ["example.test"]

    func search(_ query: ArtistArtworkQuery) async throws -> [ArtistArtworkCandidate] {
        func candidate(_ name: String, _ externalID: String, _ path: String) -> ArtistArtworkCandidate {
            let url = URL(string: "https://example.test/\(path)")!
            return .init(artistName: name, externalID: externalID, imageURL: url, sourceURL: url)
        }
        guard let name = query.artistName else { return [] }
        if id == "error" { throw URLError(.cannotConnectToHost) }
        if id == "all" { return [candidate(name, name, name)] }
        if name == "Unknown" { return [] }
        if id == "ambiguous" { return [candidate(name, "1", "wrong1"), candidate(name, "2", "wrong2")] }
        return [candidate("Artist Cover Band", "2", "wrong3"),
                candidate(" ARTÍST ", "1", "invalid"), candidate(name, "1", "valid")]
    }
}

private actor ArtworkDownloads {
    private(set) var paths: [String] = []
    let response: @Sendable (URL) async -> Data

    init(response: @escaping @Sendable (URL) async -> Data) { self.response = response }

    func get(_ url: URL, hosts: [String]) async throws -> Data {
        guard hosts == ["example.test"] else { throw URLError(.unsupportedURL) }
        paths.append(url.lastPathComponent)
        return await response(url)
    }
}

private actor ArtworkGate {
    private var released = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !released else { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func release() {
        released = true
        for continuation in waiting { continuation.resume() }
        waiting.removeAll()
    }
}
