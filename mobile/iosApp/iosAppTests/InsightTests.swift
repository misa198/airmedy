import XCTest
@testable import Airmedy

final class InsightTests: XCTestCase {
    private var directory: URL!
    private var store: IOSLibrarySyncStore!
    private var calendar: Calendar!
    private var now: Date!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        store = try IOSLibrarySyncStore(filesDirectory: directory)
        calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        now = try Date.ISO8601FormatStyle().parse("2025-01-10T20:00:00Z")
        try store.database.execute("INSERT INTO sync_plans VALUES ('active', 'mac', '{}', 'active', 1), ('staging', 'mac', '{}', 'staging', 0)")
        try insertTrack("a", plan: "active", date: "2024-12-31T23:00:00Z",
                        json: #"{"format":"flac","bit_depth":24,"file_size":100,"album":{"id":"album","title":"Album"},"artists":[{"id":"artist","name":"Artist"}],"genres":[{"name":"Jazz"}]}"#)
        try insertTrack("b", plan: "active", date: "2025-01-11T03:00:00.123Z",
                        json: #"{"format":"m4a","file_size":"200","album":{"id":"album","title":"Album"},"artists":[{"id":"artist","name":"Artist"}],"genres":[{"title":"Blues"}]}"#)
        try insertTrack("z", plan: "staging", date: "2025-01-10", json: #"{"format":"mp3","file_size":999}"#)
    }

    override func tearDownWithError() throws {
        store = nil
        try FileManager.default.removeItem(at: directory)
    }

    func testLibraryUsesActiveCatalogAndLocalDatesAcrossPeriods() async throws {
        let recent = try await store.libraryInsight(.week, now: now, calendar: calendar)
        XCTAssertEqual(recent.tracks, 2)
        XCTAssertEqual(recent.albums, 1)
        XCTAssertEqual(recent.artists, 1)
        XCTAssertEqual(recent.playlists, 0)
        XCTAssertEqual(recent.bytes, 300)
        XCTAssertEqual(recent.growth.map(\.value), [1, 1, 1, 1, 1, 1, 2])
        XCTAssertEqual(Set(recent.quality.map(\.tier)), [.hiRes, nil])

        let all = try await store.libraryInsight(.all, now: now, calendar: calendar)
        XCTAssertEqual(all.growth.map { calendar.component(.year, from: $0.date) }, [2024, 2025])
        XCTAssertEqual(all.growth.map(\.value), [1, 2])
    }

    func testListeningFiltersBothDailyTablesAndRanksOnlyActiveTracks() async throws {
        try store.database.execute("""
            INSERT INTO daily_track_listening_stats VALUES
                ('phone', '2025-01-02', 'a', 60, 1),
                ('phone', '2025-01-08', 'b', 90, 2),
                ('phone', '2025-01-09', 'a', 30, 1),
                ('mac', '2025-01-10', 'a', 300, 4),
                ('tablet', '2025-01-10', 'z', 25, 1)
            """)
        try store.database.execute("""
            INSERT INTO daily_playback_attempt_stats VALUES
                ('phone', '2025-01-09', 3, 1, 1, 0, 90),
                ('mac', '2025-01-10', 1, 0, 0, 1, 300)
            """)
        let device = try await store.listeningInsight(.week, source: .device, mobileID: "phone", desktopID: "mac",
                                                       now: now, calendar: calendar)
        XCTAssertTrue(device.hasOtherDevices)
        XCTAssertEqual(device.seconds, 120)
        XCTAssertEqual(device.plays, 3)
        XCTAssertEqual(device.change, 1)
        XCTAssertEqual(device.streak, 2)
        XCTAssertEqual(device.activity.map(\.value), [0, 0, 0, 0, 90, 30, 0])
        XCTAssertEqual(device.completed, 1)
        XCTAssertEqual(device.skipped, 1)
        XCTAssertEqual(device.stopped, 0)
        XCTAssertEqual(device.averageSession, 45)
        XCTAssertEqual(device.tracks.map(\.id), ["b", "a"])
        XCTAssertEqual(device.artists.map(\.seconds), [120])
        XCTAssertEqual(device.genres.map(\.name), ["Blues", "Jazz"])

        let other = try await store.listeningInsight(.all, source: .other, mobileID: "phone", desktopID: "mac",
                                                      now: now, calendar: calendar)
        XCTAssertEqual(other.activity.map(\.value), [25])
        XCTAssertTrue(other.tracks.isEmpty)
        XCTAssertTrue(other.genres.isEmpty)
        XCTAssertNil(other.change)
    }

    func testUnavailableSourceFallsBackToAllAndEmptyRangeKeepsDailyBuckets() async throws {
        let empty = try await store.listeningInsight(.month, source: .desktop, mobileID: "phone", desktopID: nil,
                                                      now: now, calendar: calendar)
        XCTAssertEqual(empty.effectiveSource, .all)
        XCTAssertFalse(empty.hasOtherDevices)
        XCTAssertEqual(empty.activity.map(\.value), Array(repeating: 0, count: 30))
        XCTAssertEqual(empty.averageSession, 0)
        XCTAssertNil(empty.change)
    }

    private func insertTrack(_ id: String, plan: String, date: String, json: String) throws {
        try store.database.execute("""
            INSERT INTO sync_tracks(planId, trackId, title, artists, album, albumId, createdAt, discNumber, trackNumber,
                                    syncOrder, rawJson)
            VALUES(?, ?, ?, 'Artist', 'Album', 'album', ?, 0, 0, 0, ?)
            """, .text(plan), .text(id), .text(id), .text(date), .text(json))
    }
}
