import Foundation
import Synchronization
import XCTest
@testable import Airmedy

final class MusicBrainzTests: XCTestCase {
    private let artistID = UUID(uuidString: "00000000-0000-4000-8000-000000000001")!
    private let recordingID = UUID(uuidString: "00000000-0000-4000-8000-000000000002")!
    private let liveID = UUID(uuidString: "00000000-0000-4000-8000-000000000003")!

    func testEvolvesV11AndReusesPositiveCacheAfterReopen() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("library.sqlite")
        let time = MusicBrainzTestTime()
        let legacyLookup = try MusicBrainzRequest.lookup(.artist, id: artistID, includes: "url-rels")
        let legacySearch = try MusicBrainzRequest.artistArtworkSearch(name: "Alias")
        let expiredMiss = try MusicBrainzRequest.lookup(.recording, id: recordingID)
        let expiredEmpty = try MusicBrainzRequest.search(.recording, query: "recording:unknown")
        do {
            let db = try SQLiteConnection(url: url)
            try SQLiteMigrations.apply(Array(SQLiteMigrations.current.prefix(11)), to: db)
            try db.run("UPDATE app_settings SET lyrics_providers=? WHERE id=1",
                       values: [.text(#"[{"id":"lrclib","enabled":false},{"id":"lrc-red","enabled":true}]"#)])
            try SQLiteMigrations.apply(Array(SQLiteMigrations.current.prefix(13)), to: db)
            for (request, payload) in [
                (legacyLookup, artist), (legacySearch, "{\"count\":1,\"artists\":[\(artist)]}"),
                (expiredMiss, "null"), (expiredEmpty, #"{"count":0,"recordings":[]}"#)
            ] {
                try db.run("INSERT INTO musicbrainz_cache (request_key, payload_json, expires_at) VALUES (?, ?, ?)",
                           values: [.text(request.key), .text(payload), .real(time.date.timeIntervalSince1970 - 1)])
            }
        }
        let transport = MusicBrainzTestTransport([http(200, artist)])
        let store = SQLiteStore()
        try await store.open(url: url)
        let service = MusicBrainzService(cache: store, transport: transport, clock: time.clock, now: { time.date })
        let preferences = try await store.lyricsPluginPreferences()
        XCTAssertEqual(preferences.providers.map(\.enabled), [false, true])
        let query = MusicBrainzArtistQuery(artistID: artistID, name: "Alias")
        guard case .matched(let matched) = try await service.matchArtist(query) else { return XCTFail("Expected artist match") }
        XCTAssertEqual(matched.id, artistID)
        await service.shutdown()
        await store.close()

        let reopened = SQLiteStore()
        try await reopened.open(url: url)
        time.advanceDate(by: 365 * 86_400)
        let offline = MusicBrainzTestTransport([])
        let cached = MusicBrainzService(cache: reopened, transport: offline, clock: time.clock, now: { time.date })
        guard case .matched = try await cached.matchArtist(query) else { return XCTFail("Expected cached match") }
        let legacy = try await cached.artworkArtists(.init(name: "Alias"))
        XCTAssertEqual(legacy.map(\.id), [artistID])
        let oldMiss = try await reopened.musicBrainzPayload(key: expiredMiss.key, now: time.date)
        let oldEmpty = try await reopened.musicBrainzPayload(key: expiredEmpty.key, now: time.date)
        XCTAssertNil(oldMiss)
        XCTAssertNil(oldEmpty)
        let offlineRequests = await offline.urls
        XCTAssertTrue(offlineRequests.isEmpty)
        await cached.shutdown()
        await reopened.close()
    }

    func testNegativeCacheExpiresAndLookupFallsBackToName() async throws {
        let time = MusicBrainzTestTime()
        let transport = MusicBrainzTestTransport([
            http(404, ""), http(200, #"{"count":0,"artists":[]}"#),
            http(200, artist)
        ])
        let service = MusicBrainzService(cache: MusicBrainzMemoryCache(), transport: transport,
                                         clock: time.clock, now: { time.date })
        let query = MusicBrainzArtistQuery(artistID: artistID, name: #"A+B "Band""#)
        for _ in 0..<2 {
            guard case .notFound = try await service.matchArtist(query) else { return XCTFail("Expected no artist") }
        }
        let urls = await transport.urls
        XCTAssertEqual(urls.count, 2)
        XCTAssertTrue(urls[1].absoluteString.contains("A%2BB"))
        XCTAssertEqual(URLComponents(url: urls[1], resolvingAgainstBaseURL: false)?.queryItems?.last?.value,
                       #"artist:"A+B \"Band\"" OR alias:"A+B \"Band\"""#)
        time.advanceDate(by: 86_400)
        guard case .matched = try await service.matchArtist(.init(artistID: artistID)) else {
            return XCTFail("Expected lookup after expiry")
        }
        await service.shutdown()
    }

    func testStrongRecordingMatchAndNameCandidatesUseSamePool() async throws {
        let time = MusicBrainzTestTime()
        let studio = recording(id: recordingID, title: "Song", length: 180_000)
        let live = recording(id: liveID, title: "Song (Live)", length: 240_000)
        let transport = MusicBrainzTestTransport([
            http(200, "{\"count\":1,\"recordings\":[\(studio)]}"),
            http(200, "{\"count\":2,\"recordings\":[\(live),\(studio)]}"),
            http(200, "{\"count\":1,\"artists\":[\(artist)]}")
        ])
        let service = MusicBrainzService(cache: MusicBrainzMemoryCache(), transport: transport, clock: time.clock)
        var query = MusicBrainzRecordingQuery(isrc: "US-AAA-24-00001", title: "song", artistNames: ["Band", "Guest"],
                                             durationSeconds: 180)
        guard case .matched(let match) = try await service.matchRecording(query) else { return XCTFail("Expected ISRC match") }
        XCTAssertEqual(match.id, recordingID)
        query.isrc = ""
        guard case .candidates(let candidates) = try await service.matchRecording(query) else {
            return XCTFail("Expected ranked title matches")
        }
        XCTAssertEqual(candidates.map(\.id), [recordingID, liveID])
        guard case .candidates = try await service.matchArtist(.init(name: "Band")) else {
            return XCTFail("Expected candidates for artist name")
        }
        XCTAssertEqual(time.sleeps, [.milliseconds(1100), .milliseconds(1100)])
        await service.shutdown()
    }

    func testAmbiguousISRCStaysAmbiguous() async throws {
        let studio = recording(id: recordingID, title: "Song", length: 180_000)
        let live = recording(id: liveID, title: "Song (Live)", length: 240_000)
        let transport = MusicBrainzTestTransport([http(200, "{\"count\":2,\"recordings\":[\(live),\(studio)]}")])
        let service = MusicBrainzService(cache: MusicBrainzMemoryCache(), transport: transport)
        let query = MusicBrainzRecordingQuery(isrc: "USAAA2400001", title: "Song", artistNames: ["Band", "Guest"])
        guard case .candidates(let candidates) = try await service.matchRecording(query) else {
            return XCTFail("Expected ambiguous ISRC")
        }
        XCTAssertEqual(candidates.map(\.id), [recordingID, liveID])
        await service.shutdown()
    }

    func testArtworkSearchKeepsExactNamesFirstAndLimitsArtistLookups() async throws {
        let time = MusicBrainzTestTime()
        let names = ["Other", "A+B", "a+b", "Alias", "Another", "A+B"]
        let artists = names.enumerated().map { index, name in
            #"{"id":"00000000-0000-4000-8000-00000000001\#(index)","name":"\#(name)"}"#
        }
        let search = "{\"count\":6,\"artists\":[\(artists.joined(separator: ","))]}"
        let transport = MusicBrainzTestTransport([http(200, search), http(200, artists[1]), http(200, artists[2]),
                                                 http(404, ""), http(200, artists[3]), http(200, artists[4])])
        let service = MusicBrainzService(cache: MusicBrainzMemoryCache(), transport: transport, clock: time.clock)
        let result = try await service.artworkArtists(.init(name: " A+B "))
        XCTAssertEqual(result.map(\.name), ["A+B", "a+b", "Alias", "Another"])
        let urls = await transport.urls
        let items = try XCTUnwrap(URLComponents(url: urls[0], resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertTrue(items.contains(URLQueryItem(name: "limit", value: "5")))
        XCTAssertTrue(items.contains(URLQueryItem(name: "query", value: #"artist:"A\+B""#)))
        XCTAssertEqual(urls.dropFirst().map { $0.lastPathComponent.suffix(2) }, ["11", "12", "10", "13", "14"])
        XCTAssertEqual(time.sleeps, Array(repeating: .milliseconds(1100), count: 5))
        await service.shutdown()
    }

    func testHTTPRetryStopsAfterSecondFailureAndRetryAfterIsShared() async throws {
        let time = MusicBrainzTestTime()
        let transport = MusicBrainzTestTransport([
            MusicBrainzHTTPResponse(status: 503, body: Data(), retryAfter: "3"),
            MusicBrainzHTTPResponse(status: 503, body: Data(), retryAfter: "2"),
            http(200, #"{"count":0}"#),
            http(200, #"{"count":0,"artists":[]}"#)
        ])
        let service = MusicBrainzService(cache: MusicBrainzMemoryCache(), transport: transport, clock: time.clock)
        do {
            _ = try await service.matchRecording(.init(recordingID: recordingID))
            XCTFail("Expected HTTP error")
        } catch {
            XCTAssertEqual(error as? MusicBrainzError, .httpStatus(503))
            XCTAssertEqual(error.localizedDescription, "MusicBrainz returned HTTP 503")
        }
        do {
            _ = try await service.matchArtist(.init(name: "Band"))
            XCTFail("Expected decode error")
        } catch {
            XCTAssertTrue(error is DecodingError)
        }
        guard case .notFound = try await service.matchArtist(.init(name: "Band")) else {
            return XCTFail("Expected valid empty search")
        }
        XCTAssertEqual(time.sleeps, [.seconds(3), .seconds(2), .milliseconds(1100)])
        let requests = await transport.urls
        XCTAssertEqual(requests.count, 4)
        XCTAssertEqual(requests.first, requests.dropFirst().first)
        await service.shutdown()
    }

    func testTransientHTTPRetrySucceedsAndCachesResponse() async throws {
        for status in [429, 503] {
            let time = MusicBrainzTestTime()
            let transport = MusicBrainzTestTransport([http(status, ""), http(200, artist)])
            let service = MusicBrainzService(cache: MusicBrainzMemoryCache(), transport: transport, clock: time.clock)
            let query = MusicBrainzArtistQuery(artistID: artistID)
            for _ in 0..<2 {
                guard case .matched = try await service.matchArtist(query) else { return XCTFail("Expected artist match") }
            }
            let requests = await transport.urls
            XCTAssertEqual(requests.count, 2)
            XCTAssertEqual(requests.first, requests.last)
            XCTAssertEqual(time.sleeps, [.milliseconds(1100)])
            await service.shutdown()
        }
    }

    func testConcurrentCallersShareRequestAndOneCanCancel() async throws {
        let (started, start) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let (release, gate) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        defer { gate.finish() }
        let transport = MusicBrainzTestTransport([http(200, artist)], beforeResponse: {
            start.yield()
            for await _ in release { break }
        })
        let service = MusicBrainzService(cache: MusicBrainzMemoryCache(), transport: transport)
        let query = MusicBrainzArtistQuery(artistID: artistID)
        let keeping = Task { try await service.matchArtist(query) }
        for await _ in started { break }
        let canceling = Task { try await service.matchArtist(query) }
        let alsoKeeping = Task { try await service.matchArtist(query) }
        canceling.cancel()
        do {
            _ = try await canceling.value
            XCTFail("Expected cancellation before HTTP completes")
        } catch is CancellationError {}
        gate.yield()
        guard case .matched = try await keeping.value, case .matched = try await alsoKeeping.value else {
            return XCTFail("Expected a match for both remaining callers")
        }
        let requests = await transport.urls
        XCTAssertEqual(requests.count, 1)
        await service.shutdown()
    }

    func testShutdownCancelsActiveRequest() async throws {
        let (started, start) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let transport = MusicBrainzTestTransport([http(200, artist)], beforeResponse: {
            start.yield()
            try await Task.sleep(for: .seconds(30))
        })
        let service = MusicBrainzService(cache: MusicBrainzMemoryCache(), transport: transport)
        let caller = Task { try await service.matchArtist(.init(artistID: artistID)) }
        for await _ in started { break }
        await service.shutdown()
        do {
            _ = try await caller.value
            XCTFail("Expected shutdown to cancel lookup")
        } catch is CancellationError {}
    }

    private var artist: String {
        """
        {"id":"\(artistID)","name":"Band","aliases":[{"name":"Alias"},{"name":"A+B \\"Band\\""}],"disambiguation":"group"}
        """
    }

    private func recording(id: UUID, title: String, length: Int) -> String {
        """
        {"id":"\(id)","title":"\(title)","length":\(length),"artist-credit":[
          {"artist":{"id":"\(artistID)","name":"Band"},"name":"Band","joinphrase":" feat. "},
          {"artist":{"id":"\(liveID)","name":"Guest"},"name":"Guest","joinphrase":""}
        ]}
        """
    }

    private func http(_ status: Int, _ body: String) -> MusicBrainzHTTPResponse {
        MusicBrainzHTTPResponse(status: status, body: Data(body.utf8))
    }
}

private actor MusicBrainzMemoryCache: MusicBrainzCache {
    private var entries: [String: (Data, Date?)] = [:]

    func musicBrainzPayload(key: String, now: Date) -> Data? {
        guard let (data, expiry) = entries[key], expiry.map({ $0 > now }) ?? true else { return nil }
        return data
    }

    func saveMusicBrainzPayload(_ payload: Data, key: String, now: Date, expiresAt: Date?) {
        entries[key] = (payload, expiresAt)
    }
}

actor MusicBrainzTestTransport: MusicBrainzTransport {
    private var responses: [MusicBrainzHTTPResponse]
    private let beforeResponse: @Sendable () async throws -> Void
    private(set) var urls: [URL] = []

    init(_ responses: [MusicBrainzHTTPResponse], beforeResponse: @escaping @Sendable () async throws -> Void = {}) {
        self.responses = responses
        self.beforeResponse = beforeResponse
    }

    func send(_ url: URL) async throws -> MusicBrainzHTTPResponse {
        urls.append(url)
        try await beforeResponse()
        guard !responses.isEmpty else { throw URLError(.notConnectedToInternet) }
        return responses.removeFirst()
    }
}

private nonisolated final class MusicBrainzTestTime: Sendable {
    private struct State {
        var elapsed = Duration.zero
        var sleeps: [Duration] = []
        var date = Date(timeIntervalSince1970: 1_750_000_000)
    }

    private let state = Mutex(State())
    var date: Date { state.withLock { $0.date } }
    var sleeps: [Duration] { state.withLock { $0.sleeps } }
    var clock: MusicBrainzClock {
        MusicBrainzClock(now: { self.state.withLock { $0.elapsed } }, sleep: { delay in
            try Task.checkCancellation()
            self.state.withLock {
                $0.elapsed += delay
                $0.sleeps.append(delay)
            }
        })
    }

    func advanceDate(by seconds: TimeInterval) {
        state.withLock { $0.date.addTimeInterval(seconds) }
    }
}
