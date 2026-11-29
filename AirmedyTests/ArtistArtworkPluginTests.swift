import Synchronization
import XCTest
@testable import Airmedy

final class ArtistArtworkPluginTests: XCTestCase {
    func testInstallationIDIsSharedByArtworkProvidersAndPersists() async throws {
        let directory = try temporaryDirectory()
        let root = FileArtistArtworkPluginStore.defaultRoot(dataDirectory: directory)
        let store = FileArtistArtworkPluginStore(root: root)
        let script = """
        local id = host.installation_id
        return {search = function(query)
            return {{artist_name=query.artist_name, external_id=id,
                     image_url="https://example.com/image.jpg", source_url="https://example.com/source"}}
        end}
        """
        let first = try archive(in: directory, id: "first", script: script)
        let second = try archive(in: directory, id: "second", script: script)
        _ = try await store.install(archive: first)
        _ = try await store.install(archive: second)
        let idFile = root.appendingPathComponent(".installation-id")
        XCTAssertFalse(FileManager.default.fileExists(atPath: idFile.path))

        let query = ArtistArtworkQuery(artistName: "Example")
        let provider = try await store.provider(id: "first")
        let results = try await provider.search(query)
        let id = try XCTUnwrap(results.first?.externalID)
        XCTAssertNotNil(UUID(uuidString: id))
        XCTAssertNotEqual(id, LuaPluginRuntime.placeholderInstallationID)
        XCTAssertEqual(try String(contentsOf: idFile, encoding: .utf8), id)

        let reopened = FileArtistArtworkPluginStore(root: root)
        let otherProvider = try await reopened.provider(id: "second")
        let reopenedResults = try await otherProvider.search(query)
        XCTAssertEqual(reopenedResults.first?.externalID, id)

        let separate = FileArtistArtworkPluginStore(root: root.appendingPathComponent("separate"))
        _ = try await separate.install(archive: first)
        let separateProvider = try await separate.provider(id: "first")
        let separateResults = try await separateProvider.search(query)
        XCTAssertNotEqual(separateResults.first?.externalID, id)
    }

    func testHTTPDebugTraceRecordsStatusWithoutRequestOrResponseContents() throws {
        let messages = Mutex<[String]>([])
        let transport = FakeHTTP { url in
            if url.path == "/fail" { throw URLError(.timedOut) }
            return (429, "private-response")
        }
        let http = ArtistArtworkPluginHTTP(transport: transport, trace: { message in
            messages.withLock { $0.append(message) }
        })
        let policy = LyricsPluginURLPolicy(allowedHosts: ["example.com"], requiresHTTPS: true)
        let control = LuaCallControl(deadline: .now + .seconds(3))
        let response = try http.request(.get, URL(string: "https://example.com/private-path?token=private-token")!,
                                    body: nil, headers: ["Authorization": "private-header"], policy: policy, control: control)
        XCTAssertEqual(response.status, 429)
        XCTAssertThrowsError(try http.request(.get, URL(string: "https://example.com/fail")!, body: nil, headers: [:],
                                          policy: policy, control: control))
        let trace = messages.withLock { $0 }
        XCTAssertEqual(trace.count, 4)
        XCTAssertTrue(trace[0].contains("request GET host=example.com"))
        XCTAssertTrue(trace[1].contains("status=429 bytes=16"))
        XCTAssertTrue(trace[1].contains("duration="))
        XCTAssertTrue(trace[3].contains("failed GET host=example.com"))
        XCTAssertFalse(trace.joined().contains("private-"))
        let ids = try trace.map { line in
            let field = try XCTUnwrap(line.split(separator: " ").first { $0.hasPrefix("request_id=") })
            return try XCTUnwrap(UUID(uuidString: String(field.dropFirst("request_id=".count))))
        }
        XCTAssertEqual(ids[0], ids[1])
        XCTAssertEqual(ids[2], ids[3])
        XCTAssertNotEqual(ids[0], ids[2])
    }

    private let fixture = """
    return {search = function(query)
        local identity = query.musicbrainz_artist_id or query.artist_name
        local status, body = host.request("GET", "https://example.com/?artist=" .. host.urlencode(identity))
        if status == 404 then return {} end
        return host.json_decode(body)
    end}
    """

    func testInstallMoveReopenAndRecoverMissingPluginDuringV10Upgrade() async throws {
        let directory = try temporaryDirectory()
        let database = directory.appendingPathComponent("library.sqlite")
        do {
            let db = try SQLiteConnection(url: database)
            try SQLiteMigrations.apply(Array(SQLiteMigrations.current.prefix(10)), to: db)
            try db.run(#"UPDATE app_settings SET lyrics_providers='[{"id":"lrclib","enabled":false},{"id":"lrc-red","enabled":true}]' WHERE id=1"#)
        }

        let root = FileArtistArtworkPluginStore.defaultRoot(dataDirectory: directory)
        let files = FileArtistArtworkPluginStore(root: root)
        let store = SQLiteStore()
        try await store.open(url: database)
        let lyrics = try await store.lyricsPluginPreferences()
        XCTAssertEqual(lyrics.providers.map(\.id), ["lrclib", "lrc-red"])
        XCTAssertEqual(lyrics.providers.map(\.enabled), [false, true])
        let service = ArtistArtworkPluginService(store: files, settings: store,
                                                 musicBrainz: MusicBrainzService(cache: store, transport: MusicBrainzTestTransport([])))
        let initial = try await service.list()
        XCTAssertEqual(initial.map(\.id), ["wikimedia"])
        XCTAssertEqual(initial.first?.bundled, true)
        XCTAssertEqual(initial.first?.status, .ready)
        await assertThrows({ try await service.remove(id: "wikimedia") }, contains: "bundled")
        let reserved = try archive(in: directory, id: "wikimedia")
        await assertThrows({ try await service.install(archive: reserved) }, contains: "Reserved")

        let a = try archive(in: directory, id: "a", version: "2.3.4-beta.1")
        let b = try archive(in: directory, id: "b")
        try await service.install(archive: a)
        try await service.install(archive: b)
        let installed = try await service.list()
        XCTAssertEqual(installed.map(\.id), ["wikimedia", "a", "b"])
        XCTAssertEqual(installed.map(\.status), [.ready, .ready, .ready])
        XCTAssertEqual(installed.map(\.version), ["1.0.0", "2.3.4-beta.1", nil])
        XCTAssertEqual(installed.first?.homepage, "https://github.com/misa198/airmedy")
        await assertThrows({ try await service.install(archive: a) }, contains: "already installed")
        let legacy = try SQLiteConnection(url: database)
        try legacy.run(#"UPDATE app_settings SET artist_artwork_providers='["a","b"]' WHERE id=1"#)
        let upgraded = try await service.list()
        XCTAssertEqual(upgraded.map(\.id), ["a", "b", "wikimedia"])
        XCTAssertEqual(upgraded.map(\.enabled), [true, true, true])
        try await service.setEnabled(id: "b", enabled: false)
        try await service.move(id: "wikimedia", to: 1)

        await store.close()
        let reopened = SQLiteStore()
        try await reopened.open(url: database)
        let management = ArtistArtworkPluginService(store: files, settings: reopened,
                                                    musicBrainz: MusicBrainzService(cache: reopened, transport: MusicBrainzTestTransport([])))
        let persisted = try await management.list()
        XCTAssertEqual(persisted.map(\.id), ["a", "wikimedia", "b"])
        XCTAssertEqual(persisted.map(\.enabled), [true, true, false])

        try FileManager.default.removeItem(at: root.appendingPathComponent("b"))
        let missing = try await management.list()
        XCTAssertEqual(missing.map(\.status), [.ready, .ready, .missing])
        try await management.install(archive: b)
        let recovered = try await management.list()
        XCTAssertEqual(recovered.map(\.id), ["a", "wikimedia", "b"])
        XCTAssertEqual(recovered.map(\.status), [.ready, .ready, .ready])
        XCTAssertEqual(recovered.last?.enabled, false)

        try await management.remove(id: "b")
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("b").path))
        try await management.install(archive: b)
        let addedAgain = try await management.list()
        XCTAssertEqual(addedAgain.map(\.id), ["a", "wikimedia", "b"])
        XCTAssertEqual(addedAgain.last?.enabled, true)
        await reopened.close()
    }

    func testFailedWritesRecoverAndRejectedPackagesAreNotPublished() async throws {
        let directory = try temporaryDirectory()
        let database = directory.appendingPathComponent("library.sqlite")
        let root = FileArtistArtworkPluginStore.defaultRoot(dataDirectory: directory)
        let files = FileArtistArtworkPluginStore(root: root)
        let store = SQLiteStore()
        try await store.open(url: database)
        let service = ArtistArtworkPluginService(store: files, settings: store,
                                                 musicBrainz: MusicBrainzService(cache: store, transport: MusicBrainzTestTransport([])))
        let archive = try archive(in: directory, id: "fixture")
        let wrongType = try self.archive(in: directory, id: "lyrics", type: "lyrics_provider")
        let invalidScript = try self.archive(in: directory, id: "invalid", script: "return {}")
        await assertThrows({ try await service.install(archive: wrongType) }, contains: "manifest")
        await assertThrows({ try await service.install(archive: invalidScript) }, contains: "missing search")

        let db = try SQLiteConnection(url: database)
        let trigger = """
        CREATE TRIGGER reject_order BEFORE UPDATE OF artist_artwork_providers ON app_settings
        BEGIN SELECT RAISE(ABORT, 'cannot save plugin order'); END;
        """
        try db.executeScript(trigger)
        await assertThrows({ try await service.install(archive: archive) }, contains: "cannot save plugin order")
        let failedInstallOrder = try await store.artistArtworkProviderPreferences()
        XCTAssertTrue(failedInstallOrder.isEmpty)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)

        try db.executeScript("DROP TRIGGER reject_order;")
        try await service.install(archive: archive)
        try db.executeScript(trigger)
        await assertThrows({ try await service.setEnabled(id: "fixture", enabled: false) }, contains: "cannot save plugin order")
        let afterFailedToggle = try await service.list()
        XCTAssertEqual(afterFailedToggle.last?.enabled, true)
        await assertThrows({ try await service.remove(id: "fixture") }, contains: "cannot save plugin order")
        let missing = try await service.list()
        XCTAssertEqual(missing.last?.status, .missing)
        try db.executeScript("DROP TRIGGER reject_order;")
        try await service.remove(id: "fixture")
        let remaining = try await store.artistArtworkProviderPreferences()
        XCTAssertEqual(remaining.map(\.id), ["wikimedia"])
        await store.close()
    }

    func testInstalledLuaSearchMapsNameAndMBIDInProviderOrder() async throws {
        let id = try XCTUnwrap(UUID(uuidString: "12345678-1234-4abc-8def-1234567890ab"))
        let payload = """
        [
            {"artist_name":"Example","external_id":"12345","image_url":"https://images.example.com/1.jpg",
             "source_url":"https://example.com/person/12345"},
            {"artist_name":"Example","external_id":"\(id.uuidString.lowercased())","image_url":"https://images.example.com/2.jpg",
             "source_url":"https://example.com/file/2","musicbrainz_artist_id":"\(id.uuidString.lowercased())",
             "disambiguation":"Canadian singer"}
        ]
        """
        let http = FakeHTTP { url in
            url.query?.hasSuffix("Missing") == true ? (404, "") : (200, payload)
        }
        let directory = try temporaryDirectory()
        let files = FileArtistArtworkPluginStore(root: directory.appendingPathComponent("plugins"), http: http)
        let archive = try archive(in: directory, id: "fixture")
        let installedID = try await files.install(archive: archive)
        let provider = try await files.provider(id: installedID)
        XCTAssertTrue(http.calls.isEmpty)

        let store = SQLiteStore()
        try await store.open(url: directory.appendingPathComponent("library.sqlite"))
        addTeardownBlock { await store.close() }
        let transport = MusicBrainzTestTransport([])
        let service = ArtistArtworkPluginService(store: files, settings: store,
                                                 musicBrainz: MusicBrainzService(cache: store, transport: transport))
        let byName = try await service.search(providerID: installedID, query: .init(artistName: "  Example & Artist  "))
        let requests = await transport.urls
        XCTAssertTrue(requests.isEmpty)
        let byID = try await provider.search(.init(musicBrainzArtistID: id))
        let miss = try await provider.search(.init(artistName: "Missing"))
        await assertThrows { try await provider.search(.init(artistName: "  ")) }
        XCTAssertEqual(http.calls.map { $0.url.query(percentEncoded: true) },
                       ["artist=Example+%26+Artist", "artist=\(id.uuidString.lowercased())", "artist=Missing"])
        XCTAssertEqual(byName, byID)
        XCTAssertEqual(byName.map(\.externalID), ["12345", id.uuidString.lowercased()])
        XCTAssertEqual(byName.last?.musicBrainzArtistID, id)
        XCTAssertEqual(byName.last?.disambiguation, "Canadian singer")
        XCTAssertEqual(byName.last?.sourceURL.absoluteString, "https://example.com/file/2")
        XCTAssertTrue(miss.isEmpty)
    }

    func testLuaRejectsBadResultsAndNetworkPolicyViolations() async throws {
        let http = FakeHTTP()
        let blocked = [
            ("return {[2] = {}}", "array"),
            ("return {{artist_name='Artist', external_id=123}}", "fields"),
            ("return {{artist_name='Artist', external_id='123', image_url='http://example.com/a', source_url='https://example.com/b'}}", "HTTPS"),
            ("host.request(\"GET\", 'https://forbidden.example.com/')", "forbidden"),
            ("host.request(\"GET\", 'http://example.com/')", "scheme"),
        ]
        for (script, error) in blocked {
            let provider = try await provider("return {search = function() \(script) end}", http: http)
            await assertThrows({ try await provider.search(.init(artistName: "Fixture")) }, contains: error)
        }
        await assertThrows({ try await provider("host.request(\"GET\", 'https://example.com/'); " + fixture, http: http) },
                           contains: "network unavailable")
        XCTAssertTrue(http.calls.isEmpty)

        let policy = LyricsPluginURLPolicy(allowedHosts: ["example.com"], requiresHTTPS: true)
        XCTAssertNoThrow(try policy.check(URL(string: "https://example.com/")!))
        XCTAssertThrowsError(try policy.check(URL(string: "http://example.com/redirect-target")!))
        XCTAssertThrowsError(try policy.check(URL(string: "https://sub.example.com/redirect-target")!))
    }

    func testWikimediaUsesMusicBrainzIDAndSkipsUnavailablePreferredFiles() async throws {
        let directory = try temporaryDirectory()
        let id = try XCTUnwrap(UUID(uuidString: "12345678-1234-4abc-8def-1234567890ab"))
        let artist = """
        {"id":"\(id)","name":"Canonical Artist","disambiguation":"Canadian singer","relations":[
            {"type":"wikidata","url":{"resource":"https://bad.wikidata.org/wiki/Q111"}},
            {"type":"wikidata","url":{"resource":"https://www.wikidata.org/wiki/Q222/extra"}},
            {"type":"wikidata","url":{"resource":"https://www.wikidata.org/wiki/Q333"}},
            {"type":"wikidata","url":{"resource":"https://www.wikidata.org/wiki/Q444"}}]}
        """
        let transport = MusicBrainzTestTransport([.init(status: 200, body: Data(artist.utf8), retryAfter: nil)])
        let http = FakeHTTP { url in
            let query = url.query(percentEncoded: true) ?? ""
            if url.host == "www.wikidata.org", query.contains("entity=Q333") {
                return (200, """
                {"claims":{"P18":[
                    {"rank":"normal","mainsnak":{"datavalue":{"value":"Artist + photo.jpg"}}},
                    {"rank":"preferred","mainsnak":{"datavalue":{"value":"Missing.jpg"}}},
                    {"rank":"deprecated","mainsnak":{"datavalue":{"value":"Deprecated.jpg"}}}
                ]}}
                """)
            }
            if query.contains("titles=File%3AMissing.jpg") {
                return (200, #"{"query":{"pages":[{"missing":true}]}}"#)
            }
            if query.contains("titles=File%3AArtist+%2B+photo.jpg"), query.contains("iiurlwidth=500") {
                return (200, """
                {"query":{"pages":[{"imageinfo":[{"thumburl":"https://thumb.wikimedia.org/photo.jpg",
                    "descriptionurl":"https://commons.wikimedia.org/wiki/File:Artist.jpg"}]}]}}
                """)
            }
            throw URLError(.unsupportedURL)
        }
        let (service, musicBrainz) = try await artworkService(directory: directory, transport: transport, http: http)
        let query = ArtistArtworkQuery(artistName: "Ignored", musicBrainzArtistID: id)
        try await service.setEnabled(id: "wikimedia", enabled: false)
        let disabled = try await service.search(providerID: "wikimedia", query: query)
        let disabledRequests = await transport.urls
        XCTAssertTrue(disabled.isEmpty)
        XCTAssertTrue(disabledRequests.isEmpty)
        XCTAssertTrue(http.calls.isEmpty)

        try await service.setEnabled(id: "wikimedia", enabled: true)
        let results = try await service.search(providerID: "wikimedia", query: query)
        let requests = await transport.urls
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests.first?.lastPathComponent, id.uuidString.lowercased())
        XCTAssertEqual(requests.first?.query(), "fmt=json&inc=url-rels")
        XCTAssertEqual(http.calls.map { $0.url.host }, ["www.wikidata.org", "commons.wikimedia.org", "commons.wikimedia.org"])
        XCTAssertTrue(http.calls.allSatisfy { $0.headers["User-Agent"]?.contains("github.com/misa198/airmedy") == true })
        XCTAssertEqual(results, [.init(artistName: "Canonical Artist", externalID: "Q333",
                                       imageURL: URL(string: "https://thumb.wikimedia.org/photo.jpg")!,
                                       sourceURL: URL(string: "https://commons.wikimedia.org/wiki/File:Artist.jpg")!,
                                       musicBrainzArtistID: id, disambiguation: "Canadian singer")])
        let cached = try await service.search(providerID: "wikimedia", query: .init(musicBrainzArtistID: id))
        XCTAssertEqual(cached, results)
        let cachedRequests = await transport.urls
        XCTAssertEqual(cachedRequests, requests)
        let files = FileArtistArtworkPluginStore(root: directory.appendingPathComponent("plugins"))
        let wikimedia = try await files.provider(id: "wikimedia")
        let imagePolicy = LyricsPluginURLPolicy(allowedHosts: wikimedia.imageHosts, requiresHTTPS: true)
        XCTAssertNoThrow(try imagePolicy.check(XCTUnwrap(results.first?.imageURL)))
        XCTAssertNoThrow(try imagePolicy.check(URL(string: "https://upload.wikimedia.org/photo.jpg")!))
        XCTAssertThrowsError(try imagePolicy.check(URL(string: "https://www.wikidata.org/photo.jpg")!))
        await musicBrainz.shutdown()
    }

    func testWikimediaDistinguishesMissingReferencesFromUpstreamErrors() async throws {
        let directory = try temporaryDirectory()
        let id = try XCTUnwrap(UUID(uuidString: "12345678-1234-4abc-8def-1234567890ab"))
        let artist = """
        {"id":"\(id)","name":"Artist","relations":[
            {"type":"wikidata","url":{"resource":"https://www.wikidata.org/wiki/Q333"}}]}
        """
        let transport = MusicBrainzTestTransport([
            .init(status: 404, body: Data(), retryAfter: nil),
            .init(status: 200, body: Data(artist.utf8), retryAfter: nil),
        ])
        let responses = [
            (200, #"{"error":{"code":"no-such-entity"}}"#),
            (200, #"{"error":{"code":"maxlag"}}"#),
            (429, ""),
            (200, "{"),
        ]
        for (index, response) in responses.enumerated() {
            let http = FakeHTTP { _ in response }
            let (service, musicBrainz) = try await artworkService(directory: directory, transport: transport, http: http)
            if index == 0 {
                let missing = try await service.search(providerID: "wikimedia", query: .init(musicBrainzArtistID: UUID()))
                XCTAssertTrue(missing.isEmpty)
                XCTAssertTrue(http.calls.isEmpty)
                let missingWikidata = try await service.search(providerID: "wikimedia", query: .init(musicBrainzArtistID: id))
                XCTAssertTrue(missingWikidata.isEmpty)
            } else {
                await assertThrows { try await service.search(providerID: "wikimedia", query: .init(musicBrainzArtistID: id)) }
            }
            XCTAssertEqual(http.calls.count, 1)
            await musicBrainz.shutdown()
        }
        let requests = await transport.urls
        XCTAssertEqual(requests.count, 2)
    }

    func testWikimediaLiveSearch() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AIRMEDY_TEST_WIKIMEDIA_LIVE"] == "1",
                          "Set AIRMEDY_TEST_WIKIMEDIA_LIVE=1 for a Wikimedia network smoke test")
        let directory = try temporaryDirectory()
        let (service, musicBrainz) = try await artworkService(directory: directory, transport: MusicBrainzHTTPClient(),
                                                             http: URLSessionLyricsPluginHTTP())
        let id = try XCTUnwrap(UUID(uuidString: "cc197bad-dc9c-440d-a5b5-d52ba2e14234"))
        let results = try await service.search(providerID: "wikimedia", query: .init(musicBrainzArtistID: id))
        let image = try XCTUnwrap(results.first)
        XCTAssertEqual(image.musicBrainzArtistID, id)
        XCTAssertTrue(["upload.wikimedia.org", "thumb.wikimedia.org"].contains(image.imageURL.host ?? ""))
        XCTAssertEqual(image.sourceURL.host, "commons.wikimedia.org")
        let files = FileArtistArtworkPluginStore(root: directory.appendingPathComponent("plugins"))
        let wikimedia = try await files.provider(id: "wikimedia")
        let bytes = try await ArtistArtworkHTTP.download(image.imageURL, allowedHosts: wikimedia.imageHosts)
        let cache = DiskArtworkCache(directory: directory.appendingPathComponent("artwork"))
        let key = try await cache.save(bytes)
        XCTAssertFalse(key.isEmpty)
        await musicBrainz.shutdown()
    }

    func testManifestRateLimitAppliesAcrossProviderLoadsAndIsScopedToPlugin() async throws {
        let directory = try temporaryDirectory()
        let http = FakeHTTP { _ in (200, "[]") }
        let files = FileArtistArtworkPluginStore(root: directory.appendingPathComponent("plugins"), http: http)
        let limits = #"{"example.com":{"min_interval_ms":60000}}"#
        let first = try archive(in: directory, id: "first", rateLimits: limits)
        let second = try archive(in: directory, id: "second", rateLimits: limits)
        let firstID = try await files.install(archive: first)
        let secondID = try await files.install(archive: second)
        XCTAssertTrue(http.calls.isEmpty)

        let query = ArtistArtworkQuery(artistName: "Artist")
        let provider = try await files.provider(id: firstID)
        _ = try await provider.search(query)
        let reloaded = try await files.provider(id: firstID)
        await assertThrows({ try await reloaded.search(query) }, contains: "Rate limit wait exceeds HTTP timeout")
        let other = try await files.provider(id: secondID)
        _ = try await other.search(query)
        XCTAssertEqual(http.calls.count, 2)
    }

    func testManifestRejectsInvalidRateLimits() {
        for limits in [
            #"{"unlisted.example.com":{"min_interval_ms":1000}}"#,
            #"{"example.com":{"min_interval_ms":0}}"#,
            #"{"example.com":{"min_interval_ms":-1}}"#,
            #"{"example.com":{"min_interval_ms":"1000"}}"#,
        ] {
            XCTAssertThrowsError(try ArtistArtworkPluginManifest.decode(
                manifest(id: "fixture", type: "artist_artwork_provider", rateLimits: limits)
            ), limits)
        }
    }

    func testRequestLimiterWaitsAndAllowsIndependentHosts() throws {
        let limiter = ArtistArtworkRequestLimiter()
        let interval = Duration.milliseconds(50)
        let start = ContinuousClock.now
        let control = LuaCallControl(deadline: start + .seconds(2))
        try limiter.startRequest(pluginID: "fixture", host: "example.com", interval: interval,
                                 deadline: control.deadline, control: control) {}
        try limiter.startRequest(pluginID: "fixture", host: "other.example.com", interval: .seconds(60),
                                 deadline: control.deadline, control: control) {}
        try limiter.startRequest(pluginID: "fixture", host: "example.com", interval: interval,
                                 deadline: control.deadline, control: control) {}
        XCTAssertGreaterThanOrEqual(start.duration(to: .now), interval)
    }

    func testHTTPRejectsRequestWhenRateLimitWaitFails() {
        let policy = LyricsPluginURLPolicy(allowedHosts: ["example.invalid"], requiresHTTPS: true,
                                          startHTTPSRequest: { host, _, _, _ in
            throw ArtistArtworkPluginError("Cannot admit \(host)")
        })
        let url = URL(string: "https://example.invalid/")!
        let control = LuaCallControl(deadline: .now + .seconds(1))
        XCTAssertThrowsError(try URLSessionLyricsPluginHTTP().request(.get, url, body: nil, headers: [:], policy: policy, control: control)) {
            XCTAssertEqual($0.localizedDescription, "Cannot admit example.invalid")
        }
    }

    func testRequestLimiterWaitCanBeCancelled() async throws {
        let limiter = ArtistArtworkRequestLimiter()
        let control = LuaCallControl(deadline: .now + .seconds(40))
        try limiter.startRequest(pluginID: "fixture", host: "example.com", interval: .seconds(30),
                                 deadline: control.deadline, control: control) {}
        let started = expectation(description: "Second request is waiting")
        let finished = expectation(description: "Second request was cancelled")
        DispatchQueue.global().async {
            started.fulfill()
            defer { finished.fulfill() }
            do {
                try limiter.startRequest(pluginID: "fixture", host: "example.com", interval: .seconds(30),
                                         deadline: control.deadline, control: control) {}
                XCTFail("Cancelled request was allowed")
            } catch {
                XCTAssertTrue(error is CancellationError)
            }
        }
        await fulfillment(of: [started], timeout: 2)
        control.cancel()
        await fulfillment(of: [finished], timeout: 2)
    }

    func testLuaSearchCancellationInterruptsAnActiveGET() async throws {
        let http = CancellableArtistArtworkHTTP()
        let provider = try await provider(fixture, http: http)
        let search = Task { try await provider.search(.init(artistName: "Fixture")) }
        await fulfillment(of: [http.started], timeout: 2)
        search.cancel()
        do {
            _ = try await search.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {
        }
    }

    private func provider(_ script: String, http: any LyricsPluginHTTP) async throws -> LuaArtistArtworkProvider {
        let manifest = try ArtistArtworkPluginManifest.decode(manifest(id: "fixture", type: "artist_artwork_provider"))
        return try await LuaArtistArtworkProvider(manifest: manifest, script: Data(script.utf8),
                                                   installationID: "11111111-1111-4111-8111-111111111111", http: http,
                                                   limiter: ArtistArtworkRequestLimiter())
    }

    private func artworkService(directory: URL, transport: any MusicBrainzTransport,
                                http: any LyricsPluginHTTP) async throws -> (ArtistArtworkPluginService, MusicBrainzService) {
        let store = SQLiteStore()
        try await store.open(url: directory.appendingPathComponent("artwork.sqlite"))
        let musicBrainz = MusicBrainzService(cache: store, transport: transport)
        let files = FileArtistArtworkPluginStore(root: directory.appendingPathComponent("plugins"), http: http)
        addTeardownBlock { await store.close() }
        return (ArtistArtworkPluginService(store: files, settings: store, musicBrainz: musicBrainz), musicBrainz)
    }

    private func manifest(id: String, type: String, rateLimits: String? = nil, version: String? = nil) -> Data {
        let limits = rateLimits.map { ",\"rate_limits\":\($0)" } ?? ""
        let release = version.map { #","version":"\#($0)""# } ?? ""
        return Data(#"{"api_version":1,"type":"\#(type)","id":"\#(id)","name":"Fixture"\#(release),"entry":"main.lua","allowed_hosts":["example.com"]\#(limits)}"#.utf8)
    }

    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    private func archive(in directory: URL, id: String, type: String = "artist_artwork_provider", script: String? = nil,
                         rateLimits: String? = nil, version: String? = nil) throws -> URL {
        let source = directory.appendingPathComponent(id, isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try manifest(id: id, type: type, rateLimits: rateLimits, version: version).write(to: source.appendingPathComponent("plugin.json"))
        try Data((script ?? fixture).utf8).write(to: source.appendingPathComponent("main.lua"))
        let archive = directory.appendingPathComponent("\(id).zip")
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        zip.arguments = ["-c", "-k", "--keepParent", source.path, archive.path]
        try zip.run()
        zip.waitUntilExit()
        XCTAssertEqual(zip.terminationStatus, 0)
        return archive
    }
}

private struct CancellableArtistArtworkHTTP: LyricsPluginHTTP {
    let started = XCTestExpectation(description: "Lua entered host.request")

    func request(_ method: PluginHTTPMethod, _ url: URL, body: Data?, headers: [String: String],
                 policy: LyricsPluginURLPolicy, control: LuaCallControl) throws -> (status: Int, body: Data) {
        let interrupted = DispatchSemaphore(value: 0)
        control.setCancelHandler { interrupted.signal() }
        defer { control.setCancelHandler(nil) }
        started.fulfill()
        guard interrupted.wait(timeout: .now() + 3) == .success else {
            throw ArtistArtworkPluginError("Cancellation did not reach the HTTP adapter")
        }
        throw CancellationError()
    }
}
