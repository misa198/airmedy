import XCTest
@testable import Airmedy

final class LastFmTests: XCTestCase {
    func testLoadsCredentialsFromBundleResource() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).bundle")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let info = try PropertyListEncoder().encode(["CFBundleIdentifier": "airmedy.lastfm.tests", "CFBundlePackageType": "BNDL"])
        try info.write(to: directory.appendingPathComponent("Info.plist"))
        let resource = directory.appendingPathComponent("LastFmSecrets.plist")
        let credentials = try PropertyListEncoder().encode(["APIKey": "local-test-key", "APISecret": "local-test-secret"])
        try credentials.write(to: resource)

        let bundle = try XCTUnwrap(Bundle(url: directory))
        let authorizationURL = try XCTUnwrap(LastFmClient(bundle: bundle).authorizationURL)
        let fields = URLComponents(url: authorizationURL, resolvingAgainstBaseURL: false)?.queryItems
        XCTAssertTrue(fields?.contains(.init(name: "api_key", value: "local-test-key")) == true)
        try FileManager.default.removeItem(at: resource)
        XCTAssertFalse(LastFmClient(bundle: bundle).configured)
    }

    @MainActor
    func testBrowserAuthorizationRestoresAndDisconnects() async throws {
        let fixture = LastFmTransport()
        let client = LastFmClient(apiKey: "test-api", secret: "test-secret", transport: { try await fixture.send($0) })
        let store = LastFmSessionStore(service: "airmedy-tests.lastfm.\(UUID())")
        let service = IOSLastFmService(client: client, store: store)
        await service.restore()
        let callback = try XCTUnwrap(URL(string: "airmedy://lastfm/auth?token=approved"))
        await service.completeAuthorization(callback)
        XCTAssertNil(service.username)

        let authorization = try XCTUnwrap(service.beginAuthorization())
        XCTAssertEqual(URLComponents(url: authorization, resolvingAgainstBaseURL: false)?.queryItems,
                       [.init(name: "api_key", value: "test-api"), .init(name: "cb", value: "airmedy://lastfm/auth")])
        await service.completeAuthorization(URL(string: "airmedy://lastfm/auth?token=bad%20token")!)
        XCTAssertTrue(service.failed)
        XCTAssertNil(service.username)

        XCTAssertNotNil(service.beginAuthorization())
        await service.completeAuthorization(callback)
        await service.completeAuthorization(callback)
        XCTAssertEqual(service.username, "listener")
        let exchanges = await fixture.requests.filter { $0["method"] == "auth.getSession" }
        XCTAssertEqual(exchanges.count, 1)

        let relaunched = IOSLastFmService(client: client, store: store)
        await relaunched.restore()
        XCTAssertEqual(relaunched.username, "listener")
        await relaunched.disconnect()
        XCTAssertNil(relaunched.username)
        let saved = try await store.load()
        XCTAssertNil(saved)
    }

    @MainActor
    func testThresholdsSubmitOnceOnEachAttemptAndUseSeekAdjustedTimestamp() async throws {
        let submissions = expectation(description: "Now Playing and scrobble for two plays of the same track")
        submissions.expectedFulfillmentCount = 4
        let fixture = LastFmTransport(onPlayback: { submissions.fulfill() })
        let client = LastFmClient(apiKey: "test-api", secret: "test-secret", transport: { try await fixture.send($0) })
        let store = LastFmSessionStore(service: "airmedy-tests.lastfm.\(UUID())")
        let service = IOSLastFmService(client: client, store: store)
        await service.restore()
        let track = LastFmTrack(id: "t1", title: "Bài + Song", artist: "AC/DC & Friends", album: "Unknown Album",
                                albumArtist: "", number: 2)
        var attempt = LastFmPlayback(positionMs: 0, now: Date(timeIntervalSince1970: 1_000))
        service.reportPlayback(track, attempt: attempt, positionMs: 120_000, durationMs: 200_000)

        XCTAssertNotNil(service.beginAuthorization())
        await service.completeAuthorization(URL(string: "airmedy://lastfm/auth?token=approved")!)
        service.reportPlayback(track, attempt: attempt, positionMs: 2_999, durationMs: 200_000)
        service.reportPlayback(track, attempt: attempt, positionMs: 3_000, durationMs: 200_000)
        service.reportPlayback(track, attempt: attempt, positionMs: 99_999, durationMs: 200_000)
        attempt.seek(positionMs: 100_000, now: Date(timeIntervalSince1970: 1_080))
        service.reportPlayback(track, attempt: attempt, positionMs: 100_000, durationMs: 200_000)
        service.reportPlayback(track, attempt: attempt, positionMs: 105_000, durationMs: 200_000)
        let replay = LastFmPlayback(positionMs: 0, now: Date(timeIntervalSince1970: 2_000))
        service.reportPlayback(track, attempt: replay, positionMs: 100_000, durationMs: 200_000)

        await fulfillment(of: [submissions], timeout: 3)
        await service.setLoved(track, loved: true)
        await service.setLoved(track, loved: false)
        await service.disconnect()
        let requests = await fixture.requests
        let nowPlaying = requests.filter { $0["method"] == "track.updateNowPlaying" }
        XCTAssertEqual(nowPlaying.count, 2)
        XCTAssertTrue(nowPlaying.allSatisfy { $0["timestamp"] == nil })
        let scrobbles = requests.filter { $0["method"] == "track.scrobble" }
        XCTAssertEqual(Set(scrobbles.compactMap { $0["timestamp"] }), ["980", "2000"])
        let first = try XCTUnwrap(scrobbles.first { $0["timestamp"] == "980" })
        XCTAssertEqual(first["api_sig"], "29d64a629fb8e62962ded975f63fcc0a")
        XCTAssertEqual(first["artist"], "AC/DC & Friends")
        XCTAssertEqual(first["track"], "Bài + Song")
        XCTAssertEqual(first["trackNumber"], "2")
        XCTAssertNil(first["album"])

        let favoriteChanges = requests.filter { $0["method"] == "track.love" || $0["method"] == "track.unlove" }
        XCTAssertEqual(favoriteChanges.compactMap { $0["method"] }, ["track.love", "track.unlove"])
        XCTAssertTrue(favoriteChanges.allSatisfy { $0["duration"] == nil && $0["trackNumber"] == nil })
    }

    @MainActor
    func testFavoriteToggleLovesLibraryTrackOnlyWhileConnected() async throws {
        let fixture = LastFmTransport()
        let client = LastFmClient(apiKey: "test-api", secret: "test-secret", transport: { try await fixture.send($0) })
        let store = LastFmSessionStore(service: "airmedy-tests.lastfm.\(UUID())")
        let track = LastFmTrack(id: "t1", title: "Song", artist: "Earth, Wind & Fire", album: "Album",
                                albumArtist: "", number: 1)
        let service = IOSLastFmService(client: client, store: store) { $0 == "t1" ? track : nil }
        await service.restore()
        await service.setLoved(trackID: "t1", loved: true)
        XCTAssertNotNil(service.beginAuthorization())
        await service.completeAuthorization(URL(string: "airmedy://lastfm/auth?token=approved")!)

        await service.setLoved(trackID: "t1", loved: true)
        await service.setLoved(trackID: "missing", loved: true)
        await service.setLoved(trackID: "t1", loved: false)
        await service.disconnect()
        await service.setLoved(trackID: "t1", loved: false)

        let changes = await fixture.requests.filter { $0["method"] == "track.love" || $0["method"] == "track.unlove" }
        XCTAssertEqual(changes.compactMap { $0["method"] }, ["track.love", "track.unlove"])
        XCTAssertTrue(changes.allSatisfy { $0["artist"] == "Earth, Wind & Fire" && $0["track"] == "Song" })
    }
}

private actor LastFmTransport {
    private(set) var requests: [[String: String]] = []
    private let onPlayback: @Sendable () -> Void

    init(onPlayback: @escaping @Sendable () -> Void = {}) {
        self.onPlayback = onPlayback
    }

    func send(_ request: URLRequest) throws -> (Data, URLResponse) {
        let url = try XCTUnwrap(request.url)
        XCTAssertEqual(url.scheme, "https")
        XCTAssertEqual(url.host, "ws.audioscrobbler.com")
        var components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        if let body = request.httpBody {
            XCTAssertEqual(request.httpMethod, "POST")
            components.percentEncodedQuery = String(decoding: body, as: UTF8.self)
        }
        let fields = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).compactMap { item in
            item.value.map { (item.name, $0) }
        })
        requests.append(fields)
        let json: String
        switch fields["method"] {
        case "auth.getSession":
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(fields["token"], "approved")
            json = #"{"session":{"name":"listener","key":"test-session"}}"#
        case "track.updateNowPlaying", "track.scrobble":
            onPlayback()
            json = "{}"
        default:
            json = "{}"
        }
        let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
        return (Data(json.utf8), response)
    }
}
