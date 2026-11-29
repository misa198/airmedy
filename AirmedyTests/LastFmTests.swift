import XCTest
@testable import Airmedy

private actor TestLastFmAPI: LastFmAPI {
    nonisolated let isConfigured: Bool
    var sessionResult: Result<LastFmSession, Error> = .success(LastFmSession(username: "listener", key: "sk-1"))
    var avatar: URL? = URL(string: "https://lastfm.freetls.fastly.net/i/u/300x300/a.png")
    private(set) var tokens: [String] = []
    private(set) var submissions: [String] = []

    init(configured: Bool = true) { isConfigured = configured }

    func setSessionResult(_ result: Result<LastFmSession, Error>) { sessionResult = result }

    nonisolated func authorizationURL(callback: URL) throws -> URL {
        guard isConfigured else { throw LastFmError.notConfigured }
        return URL(string: "https://www.last.fm/api/auth/?api_key=key&cb=airmedy%3A%2F%2Fauth")!
    }
    func session(token: String) async throws -> LastFmSession {
        tokens.append(token)
        return try sessionResult.get()
    }
    func avatarURL(username: String) async throws -> URL? { avatar }
    func updateNowPlaying(_ track: LastFmTrack, session: LastFmSession) async throws { submissions.append("now:\(session.key)") }
    func scrobble(_ track: LastFmTrack, startedAt: Date, session: LastFmSession) async throws { submissions.append("scrobble:\(session.key)") }
    func setLoved(_ loved: Bool, track: LastFmTrack, session: LastFmSession) async throws { submissions.append("love:\(loved)") }
}

private actor TestSessionStore: LastFmSessionStore {
    var session: LastFmSession?
    var failSave = false
    init(session: LastFmSession? = nil, failSave: Bool = false) {
        self.session = session
        self.failSave = failSave
    }
    func load() async throws -> LastFmSession? { session }
    func save(_ session: LastFmSession) async throws {
        if failSave { throw CocoaError(.fileWriteUnknown) }
        self.session = session
    }
    func delete() async throws { session = nil }
}

private struct TestCatalog: LastFmTrackCatalog {
    func lastFmTrack(id: String) async throws -> LastFmTrack? {
        switch id {
        case "known": LastFmTrack(artist: "A", title: "T")
        case "untagged": LastFmTrack(artist: "", title: "T")
        default: nil
        }
    }
}

final class LastFmTests: XCTestCase {
    func testSystemKeychainSessionRoundTrip() async throws {
        let store = KeychainLastFmSessionStore(service: "misa198.Airmedy.lastfm.cli.test.\(UUID())")
        addTeardownBlock { try await store.delete() }

        let missing = try await store.load()
        XCTAssertNil(missing)
        let first = LastFmSession(username: "listener", key: "test-key-1")
        try await store.save(first)
        let saved = try await store.load()
        XCTAssertEqual(saved, first)

        let replacement = LastFmSession(username: "thính giả", key: "test-key-2")
        try await store.save(replacement)
        let updated = try await store.load()
        XCTAssertEqual(updated, replacement)

        try await store.delete()
        let deleted = try await store.load()
        XCTAssertNil(deleted)
    }

    private let builder = LastFmRequestBuilder(credentials: LastFmCredentials(apiKey: "key", apiSecret: "secret"))
    private let callback = URL(string: "airmedy://auth?token=abc123DEF-_x.y~")!

    // MARK: Wire format (desktop generateSignature / encodeParams)

    func testSignatureSortsParametersSkipsFormatAndAppendsSecret() {
        let params = ["method": "track.love", "api_key": "key", "sk": "sess", "artist": "A & B", "track": "Song",
                      "format": "json", "api_sig": "ignored", "callback": "ignored"]
        // md5("api_keykeyartistA & Bmethodtrack.lovesksesstrackSongsecret")
        XCTAssertEqual(builder.signature(params), "a9e6ff24aefce2f7ede562c3fc9a910f")
    }

    func testPostBodyIsSignedAndFormEscaped() throws {
        let track = LastFmTrack(artist: "AC/DC & Friends", title: "1+1=2 Ünïcode")
        let session = LastFmSession(username: "u", key: "sess")
        let request = builder.post(builder.trackParams(method: "track.love", track: track, session: session, includeDetails: false))
        XCTAssertEqual(request.httpMethod, "POST")
        let body = try XCTUnwrap(request.httpBody.flatMap { String(data: $0, encoding: .utf8) })
        let pairs = Dictionary(uniqueKeysWithValues: body.split(separator: "&").map { pair in
            let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
            return (parts[0], parts[1])
        })
        XCTAssertEqual(pairs["artist"], "AC%2FDC%20%26%20Friends")
        XCTAssertEqual(pairs["track"]?.removingPercentEncoding, "1+1=2 Ünïcode")
        XCTAssertEqual(pairs["track"]?.contains("+"), false)
        XCTAssertEqual(pairs["format"], "json")
        var unsigned = pairs.mapValues { $0.removingPercentEncoding! }
        unsigned["api_sig"] = nil
        XCTAssertEqual(pairs["api_sig"], builder.signature(unsigned))
    }

    func testIgnoredScrobbleResponseIsDetected() {
        let accepted = ##"{"scrobbles":{"@attr":{"accepted":1,"ignored":0},"scrobble":{"ignoredMessage":{"code":"0","#text":""}}}}"##
        let ignored = ##"{"scrobbles":{"@attr":{"accepted":0,"ignored":1},"scrobble":{"ignoredMessage":{"code":"3","#text":"Timestamp too old"}}}}"##
        let batch = ##"{"scrobbles":{"@attr":{"accepted":"0","ignored":"1"},"scrobble":[{"ignoredMessage":{"code":"1"}}]}}"##
        XCTAssertNil(LastFmHTTPClient.ignoredScrobbleCode(Data(accepted.utf8)))
        XCTAssertEqual(LastFmHTTPClient.ignoredScrobbleCode(Data(ignored.utf8)), 3)
        XCTAssertEqual(LastFmHTTPClient.ignoredScrobbleCode(Data(batch.utf8)), 1)
    }

    func testAuthorizationURLCarriesKeyAndEscapedCallback() {
        let url = builder.authorizationURL(callback: LastFmService.callbackURL)
        XCTAssertEqual(url.absoluteString, "https://www.last.fm/api/auth/?api_key=key&cb=airmedy%3A%2F%2Fauth")
    }

    func testTrackMappingFollowsDesktopRules() {
        var track = Track()
        track.title = "Song"
        track.artists = [ArtistReference(id: "1", name: "First"), ArtistReference(id: "2", name: "Second")]
        track.albumTitle = "Unknown Album"
        let mapped = LastFmTrack(track: track, albumArtist: "")
        XCTAssertEqual(mapped, LastFmTrack(artist: "First", title: "Song"))

        track.albumTitle = "Album"
        track.trackNumber = 3
        track.duration = 215
        let full = LastFmTrack(track: track, albumArtist: "Band")
        let params = builder.trackParams(method: "track.scrobble", track: full, session: LastFmSession(username: "u", key: "k"), includeDetails: true)
        XCTAssertEqual(params["album"], "Album")
        XCTAssertEqual(params["albumArtist"], "Band")
        XCTAssertEqual(params["trackNumber"], "3")
        XCTAssertEqual(params["duration"], "215")
        let love = builder.trackParams(method: "track.love", track: full, session: LastFmSession(username: "u", key: "k"), includeDetails: false)
        XCTAssertNil(love["album"])
        XCTAssertNil(love["duration"])
    }

    // MARK: Account lifecycle

    func testCallbackWithoutPendingConnectIsIgnored() async throws {
        let api = TestLastFmAPI()
        let service = LastFmService(api: api, store: TestSessionStore())
        await service.start()
        let handled = await service.handleCallback(callback)
        XCTAssertTrue(handled)
        let status = await service.currentStatus()
        XCTAssertEqual(status.phase, .disconnected)
        let tokens = await api.tokens
        XCTAssertTrue(tokens.isEmpty)
        let other = await service.handleCallback(URL(string: "airmedy://other?token=abc")!)
        XCTAssertFalse(other)
    }

    func testConnectCompletesSessionStoresItAndLoadsAvatar() async throws {
        let api = TestLastFmAPI()
        let store = TestSessionStore()
        let service = LastFmService(api: api, store: store)
        await service.start()
        let url = await service.beginAuthorization()
        XCTAssertNotNil(url)
        await service.handleCallback(callback)
        let status = try await waitForStatus(service) { $0.avatarURL != nil }
        XCTAssertEqual(status.phase, .connected)
        XCTAssertEqual(status.username, "listener")
        let tokens = await api.tokens
        XCTAssertEqual(tokens, ["abc123DEF-_x.y~"])
        let saved = await store.session
        XCTAssertEqual(saved, LastFmSession(username: "listener", key: "sk-1"))

        // A second callback after completion is not consumed.
        await service.handleCallback(callback)
        let afterReplay = await api.tokens
        XCTAssertEqual(afterReplay.count, 1)

        try await service.disconnect()
        let cleared = await store.session
        XCTAssertNil(cleared)
        let disconnected = await service.currentStatus()
        XCTAssertEqual(disconnected.phase, .disconnected)
        XCTAssertNil(disconnected.avatarURL)
    }

    func testMalformedTokenAndAPIFailureLeaveServiceDisconnected() async throws {
        let api = TestLastFmAPI()
        let service = LastFmService(api: api, store: TestSessionStore())
        await service.start()
        _ = await service.beginAuthorization()
        await service.handleCallback(URL(string: "airmedy://auth?token=bad%20token")!)
        var status = await service.currentStatus()
        XCTAssertEqual(status.phase, .disconnected)
        XCTAssertEqual(status.failure, .unexpectedCallback)

        await api.setSessionResult(.failure(LastFmError.api(code: 4, message: "Unauthorized Token")))
        _ = await service.beginAuthorization()
        await service.handleCallback(callback)
        status = try await waitForStatus(service) { $0.phase == .disconnected }
        XCTAssertEqual(status.failure, .service("Unauthorized Token"))
    }

    func testKeychainFailureDoesNotReportConnected() async throws {
        let service = LastFmService(api: TestLastFmAPI(), store: TestSessionStore(failSave: true))
        await service.start()
        _ = await service.beginAuthorization()
        await service.handleCallback(callback)
        let status = try await waitForStatus(service) { $0.phase == .disconnected && $0.failure != nil }
        XCTAssertFalse(status.isConnected)
        try await service.updateNowPlaying(LastFmTrack(artist: "A", title: "T"))
    }

    func testUnconfiguredBuildReportsFailureWithoutAuthorizing() async {
        let service = LastFmService(api: TestLastFmAPI(configured: false), store: TestSessionStore())
        await service.start()
        let url = await service.beginAuthorization()
        XCTAssertNil(url)
        let status = await service.currentStatus()
        XCTAssertEqual(status.phase, .disconnected)
        XCTAssertEqual(status.failure, .notConfigured)
    }

    func testRestoredSessionSubmitsAndDisconnectedSubmissionsAreNoOps() async throws {
        let api = TestLastFmAPI()
        let store = TestSessionStore(session: LastFmSession(username: "saved", key: "sk-saved"))
        let service = LastFmService(api: api, store: store)
        await service.start()
        let status = await service.currentStatus()
        XCTAssertEqual(status.phase, .connected)
        XCTAssertEqual(status.username, "saved")

        let track = LastFmTrack(artist: "A", title: "T")
        try await service.updateNowPlaying(track)
        try await service.scrobble(track, startedAt: Date(timeIntervalSince1970: 1_700_000_000))
        try await service.setLoved(true, track: track)
        try await service.disconnect()
        try await service.scrobble(track, startedAt: Date())
        let submissions = await api.submissions
        XCTAssertEqual(submissions, ["now:sk-saved", "scrobble:sk-saved", "love:true"])
        await service.shutdown()
    }

    func testPlaybackAndFavoriteEventsSubmitInOrderThroughCatalog() async throws {
        let api = TestLastFmAPI()
        let store = TestSessionStore(session: LastFmSession(username: "saved", key: "sk"))
        let service = LastFmService(api: api, store: store, catalog: TestCatalog())
        // Events before the Keychain session loads wait for it.
        service.nowPlaying(trackID: "known")
        await service.start()
        service.scrobble(trackID: "known", startedAt: Date(timeIntervalSince1970: 1_700_000_000))
        // Missing tracks and tracks without an artist are skipped, not sent.
        service.scrobble(trackID: "missing", startedAt: Date())
        service.nowPlaying(trackID: "untagged")
        service.favoriteChanged(FavoriteChange(trackID: "known", isFavorite: false))
        let submissions = try await waitForSubmissions(api, count: 3)
        XCTAssertEqual(submissions, ["now:sk", "scrobble:sk", "love:false"])

        try await service.disconnect()
        service.favoriteChanged(FavoriteChange(trackID: "known", isFavorite: true))
        await service.shutdown()
        let after = await api.submissions
        XCTAssertEqual(after.count, 3, "disconnected submissions are dropped")
        service.nowPlaying(trackID: "known")
    }

    private func waitForSubmissions(_ api: TestLastFmAPI, count: Int) async throws -> [String] {
        for _ in 0..<200 {
            let submissions = await api.submissions
            if submissions.count >= count { return submissions }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out waiting for Last.fm submissions")
        return await api.submissions
    }

    private func waitForStatus(_ service: LastFmService, _ predicate: (LastFmStatus) -> Bool) async throws -> LastFmStatus {
        for _ in 0..<200 {
            let status = await service.currentStatus()
            if predicate(status) { return status }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out waiting for Last.fm status")
        return await service.currentStatus()
    }
}
