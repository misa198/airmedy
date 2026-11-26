import XCTest
@testable import Airmedy

@MainActor
final class HomeAnalyticsTests: XCTestCase {
    func testLibraryGrowthCountsExistingTracksAndGapsSeparatelyFromAudioQuality() async throws {
        let (store, db) = try await openStore()
        try addTrack("old", format: "MP3", at: localDate(2023, 6, 1), db: db)
        try addTrack("baseline", format: "m4a", codec: "", at: localDate(2025, 1, 1), db: db)
        try addTrack("first", format: "m4a", codec: "ALAC", at: localDate(2025, 1, 4), db: db)
        try addTrack("today", format: "flac", bitDepth: 24, at: localDate(2025, 1, 10), db: db)
        try addTrack("dsd", format: "DFF", at: localDate(2025, 1, 10), db: db)

        let now = localDate(2025, 1, 10)
        let week = try await store.libraryInsights(range: .sevenDays, now: now)
        XCTAssertEqual(week.growth.map(\.value), [3, 3, 3, 3, 3, 3, 5])
        XCTAssertEqual(week.tracks, 5)
        XCTAssertEqual(week.bytes, 500)
        XCTAssertEqual(week.playlists, 0, "Favorites is a system playlist")
        XCTAssertEqual(week.quality, [.lossy: 1, .lossless: 1, .hiRes: 1, .dsd: 1, .unknown: 1])

        let month = try await store.libraryInsights(range: .thirtyDays, now: now)
        XCTAssertEqual(month.growth.count, 30)
        XCTAssertEqual(month.growth.first?.value, 1)
        XCTAssertEqual(month.growth.last?.value, 5)
        let all = try await store.libraryInsights(range: .all, now: now)
        XCTAssertEqual(all.growth.map(\.value), [1, 1, 5])
    }

    func testListeningSeparatesDevicesRangesAndFinalizedAttempts() async throws {
        let (store, db) = try await openStore()
        let now = localDate(2025, 3, 12)
        for id in ["a", "b", "c"] {
            try addTrack(id, at: now, db: db)
        }
        try addListening(track: "a", source: "desktop", day: "2025-03-12", seconds: 120, plays: 3, db: db)
        try addListening(track: "b", source: "desktop", day: "2025-03-11", seconds: 240, plays: 1, db: db)
        try addListening(track: "b", source: "desktop", day: "2025-03-10", seconds: 80, plays: 1, db: db)
        try addListening(track: "a", source: "desktop", day: "2025-03-05", seconds: 220, plays: 1, db: db)
        try addListening(track: "c", source: "mobile", day: "2025-03-12", seconds: 130, plays: 3, db: db)
        try addListening(track: "a", source: "mobile", day: "2025-02-25", seconds: 70, plays: 1, db: db)
        try db.run("""
            INSERT INTO daily_playback_attempt_stats (source_device_id,local_date,attempts,completed,skipped,stopped,listened_seconds)
            VALUES ('desktop','2025-03-12',6,1,1,1,240), ('mobile','2025-03-12',1,1,0,0,90)
            """)

        let service = AnalyticsService(repository: store, now: { now })
        let week = try await service.listeningInsights(range: .sevenDays, source: .desktop)
        XCTAssertEqual(week.seconds, 440)
        XCTAssertEqual(week.plays, 5)
        XCTAssertEqual(week.change, 1)
        XCTAssertEqual(week.streak, 3)
        XCTAssertEqual(week.activity.map(\.value), [0, 0, 0, 0, 80, 240, 120])
        XCTAssertEqual(week.outcomes, [.completed: 1, .skipped: 1, .stopped: 1])
        XCTAssertEqual(week.averageSessionSeconds, 80)
        XCTAssertEqual(week.topTracks.map(\.id), ["a", "b"])
        XCTAssertEqual(week.topTracks.map(\.plays), [3, 2])
        XCTAssertEqual(week.topTracks.map(\.seconds), [120, 320])

        let allDevices = try await service.listeningInsights(range: .sevenDays, source: .all)
        XCTAssertEqual(allDevices.topTracks.map(\.id), ["c", "a", "b"], "Listening time breaks a tie in plays")
        XCTAssertEqual(allDevices.averageSessionSeconds, 82)
        let thirtyDays = try await service.listeningInsights(range: .thirtyDays, source: .device("mobile"))
        XCTAssertEqual(thirtyDays.seconds, 200)
        let all = try await service.listeningInsights(range: .all, source: .all)
        XCTAssertEqual(all.activity.map(\.value), [70, 790])
        XCTAssertEqual(all.streak, week.streak)
        XCTAssertNil(all.change)

        let yesterday = try await store.listeningInsights(range: .sevenDays, source: .desktop, now: localDate(2025, 3, 13))
        XCTAssertEqual(yesterday.streak, 3)
        let broken = try await store.listeningInsights(range: .sevenDays, source: .desktop, now: localDate(2025, 3, 14))
        XCTAssertEqual(broken.streak, 0)

        try await store.savePairingIdentity(PairingIdentity(deviceID: "paired-mac", publicKey: Data(repeating: 0, count: 32)))
        let afterPairing = try await service.listeningInsights(range: .sevenDays, source: .desktop)
        XCTAssertEqual(afterPairing.seconds, week.seconds)
        XCTAssertEqual(afterPairing.outcomes, week.outcomes)
    }

    func testRankingsAreBoundedAndOtherGenreStaysLast() async throws {
        let (store, db) = try await openStore()
        let now = localDate(2025, 1, 10)
        try db.transaction {
            for index in 1...51 {
                let id = "track-\(index)"
                try addTrack(id, at: now, db: db)
                try addListening(track: id, source: "desktop", day: "2025-01-10", seconds: 52 - index, plays: 1, db: db)
                try db.run("""
                    INSERT INTO artists (id,name,sort_name,normalization_key,created_at,updated_at)
                    VALUES (?, ?, ?, ?, ?, ?)
                    """, values: Array(repeating: .text(id), count: 4) + Array(repeating: .text(SQLiteStore.timestamp(now)), count: 2))
                try db.run("INSERT INTO track_artists (track_id,artist_id,position) VALUES (?, ?, 0)",
                           values: [.text(id), .text(id)])
                if index <= 7 {
                    try db.run("INSERT INTO genres (id,name,normalization_key) VALUES (?, ?, ?)",
                               values: Array(repeating: .text(id), count: 3))
                    try db.run("INSERT INTO track_genres (track_id,genre_id,position) VALUES (?, ?, 0)",
                               values: [.text(id), .text(id)])
                }
            }
        }
        let insights = try await store.listeningInsights(range: .all, source: .all, now: now)
        XCTAssertEqual(insights.topTracks.count, 50)
        XCTAssertEqual(insights.topArtists.count, 50)
        XCTAssertEqual(insights.topTracks.first?.track.artists.first?.name, "track-1")
        XCTAssertEqual(insights.topArtists.last?.id, "track-50")
        XCTAssertEqual(insights.genres.map(\.seconds), [51, 50, 49, 48, 47, 91])
        XCTAssertNil(insights.genres.last?.id)
        XCTAssertNil(insights.averageSessionSeconds)
    }

    func testSectionFailuresAndCancelledOrSupersededLoads() async {
        let library = HomeInsightsLoad<ListeningRange, Int>()
        let listening = HomeInsightsLoad<ListeningRange, Int>()
        await library.load(.sevenDays) { 7 }
        await listening.load(.sevenDays) { throw LibraryError.storageClosed }
        XCTAssertTrue(listening.hasFailed(for: .sevenDays))
        XCTAssertEqual(library.snapshot?.value, 7)
        await library.load(.thirtyDays) { throw LibraryError.storageClosed }
        XCTAssertEqual(library.snapshot?.value, 7)
        XCTAssertEqual(library.snapshot?.filter, .sevenDays)
        XCTAssertTrue(library.hasFailed(for: .thirtyDays))

        await listening.load(.sevenDays) { 7 }
        let old = AsyncStream<Int>.makeStream()
        let started = AsyncStream<Void>.makeStream()
        let olderLoad = Task {
            await listening.load(.all) {
                started.continuation.yield(())
                return await old.stream.first { _ in true } ?? 0
            }
        }
        _ = await started.stream.first { _ in true }
        XCTAssertTrue(listening.loading)
        XCTAssertEqual(listening.snapshot?.value, 7)
        XCTAssertEqual(listening.snapshot?.filter, .sevenDays)
        await listening.load(.thirtyDays) { 30 }
        old.continuation.yield(100)
        await olderLoad.value
        XCTAssertEqual(listening.snapshot?.value, 30)
        XCTAssertEqual(listening.snapshot?.filter, .thirtyDays)

        await Task {
            await listening.load(.all) {
                withUnsafeCurrentTask { $0?.cancel() }
                return 99
            }
        }.value
        XCTAssertFalse(listening.hasFailed(for: .all))
        XCTAssertEqual(listening.snapshot?.value, 30)
        XCTAssertEqual(listening.snapshot?.filter, .thirtyDays)
    }

    private func openStore() async throws -> (SQLiteStore, SQLiteConnection) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = SQLiteStore()
        addTeardownBlock {
            await store.close()
            try FileManager.default.removeItem(at: directory)
        }
        let url = directory.appendingPathComponent("analytics.sqlite")
        try await store.open(url: url)
        return (store, try SQLiteConnection(url: url))
    }

    private func addTrack(_ id: String, format: String = "mp3", codec: String = "", bitDepth: Int = 16,
                          at date: Date, db: SQLiteConnection) throws {
        let stamp = SQLiteValue.text(SQLiteStore.timestamp(date))
        try db.run("""
            INSERT INTO tracks (id,path,title,sort_title,format,codec,bit_depth,file_size,mtime,created_at,updated_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, 100, 0, ?, ?)
            """, values: [.text(id), .text("/fixture/\(id)"), .text(id), .text(id), .text(format),
                          .text(codec), .integer(Int64(bitDepth)), stamp, stamp])
    }

    private func addListening(track: String, source: String, day: String, seconds: Int, plays: Int,
                              db: SQLiteConnection) throws {
        try db.run("""
            INSERT INTO daily_track_listening_stats (source_device_id,local_date,track_id,listened_seconds,play_count)
            VALUES (?, ?, ?, ?, ?)
            """, values: [.text(source), .text(day), .text(track), .integer(Int64(seconds)), .integer(Int64(plays))])
    }

    private func localDate(_ year: Int, _ month: Int, _ day: Int) -> Date {
        Calendar(identifier: .gregorian).date(from: DateComponents(timeZone: .current, year: year, month: month, day: day, hour: 12))!
    }
}
