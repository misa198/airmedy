import SharedLogic
import XCTest
@testable import Airmedy

/// The playback port over the SQLite library mirror, against a temporary database.
final class LibraryPlaybackTests: XCTestCase {
    private var directory: URL!
    private var store: IOSLibrarySyncStore!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        store = try IOSLibrarySyncStore(filesDirectory: directory)
        try FileManager.default.createDirectory(at: directory.appendingPathComponent(IOSLibrarySyncStore.assetsDirectory),
                                                withIntermediateDirectories: true)
        let database = store.database
        try database.execute("INSERT INTO sync_plans(planId, desktopId, manifestJson, state, active) VALUES('plan', 'desk', '{}', 'active', 1)")
        try insertTrack("t1", album: "al1", audio: true, analysis: #"{"loudness_lufs": -9.5, "true_peak": -0.3}"#)
        try insertTrack("t2", album: "al1", audio: true, analysis: #"{"loudness_lufs": -12, "true_peak": -1}"#)
        try insertTrack("t3", album: "al2", audio: false, analysis: nil)
    }

    override func tearDownWithError() throws {
        store = nil
        try? FileManager.default.removeItem(at: directory)
    }

    func testResolvesDownloadedTracksOnly() throws {
        let item = try XCTUnwrap(store.playbackItem(trackID: "t1"))
        XCTAssertEqual(item.title, "Song t1")
        XCTAssertEqual(item.artist, "Artist")
        XCTAssertEqual(item.albumArtist, "Album Artist")
        XCTAssertEqual(item.durationHint, 215)
        XCTAssertEqual(item.loudness, PlaybackItem.Loudness(lufs: -9.5, truePeak: -0.3))
        XCTAssertTrue(FileManager.default.fileExists(atPath: item.audioURL.path))
        XCTAssertNil(try store.playbackItem(trackID: "t3"))
        XCTAssertNil(try store.playbackItem(trackID: "missing"))
        XCTAssertEqual(try store.availableTrackIDs(["t1", "t2", "t3", "missing"]), ["t1", "t2"])
        XCTAssertEqual(try store.queueEntries(["t2", "t3"]).keys.sorted(), ["t2", "t3"])
        XCTAssertEqual(try store.albumLoudness(albumID: "al1").count, 2)
        XCTAssertTrue(try store.hasLoudnessAnalysis())
    }

    func testTrackSearchAndIndexFollowVisibleTextAndSortNames() async throws {
        try store.database.execute("""
            UPDATE sync_tracks SET title = 'Đi Giữa Trời', artists = 'Ngô Lan Hương',
                rawJson = '{"sort_title":"Đi Giữa Trời","artists":[{"sort_name":"Hương"}]}' WHERE trackId = 't1'
            """)
        try store.database.execute("UPDATE sync_tracks SET title = '99 Songs' WHERE trackId = 't2'")
        let tracks = try await store.libraryTracks()

        let byName = try await LibraryTrackResults.make(from: tracks, query: "", sort: .name, ascending: true)
        XCTAssertEqual(byName.sections.compactMap(\.label), ["D", "S", "#"])
        XCTAssertEqual(byName.trackIDs, ["t1", "t3", "t2"])

        let byArtist = try await LibraryTrackResults.make(from: tracks, query: "Ngo Lan Huong", sort: .artist, ascending: false)
        XCTAssertEqual(byArtist.sections.compactMap(\.label), ["H"])
        XCTAssertEqual(byArtist.trackIDs, ["t1"])

        let byTitle = try await LibraryTrackResults.make(from: tracks, query: " di giua ", sort: .name, ascending: true)
        XCTAssertEqual(byTitle.trackIDs, ["t1"])
    }

    func testEmptyTrackSearchCommitsAfterDragging48PointsInEitherDirection() {
        XCTAssertFalse(LibraryTrackSearchSnap.opens(offset: 5, slotHeight: 52, wasOpen: false))
        XCTAssertTrue(LibraryTrackSearchSnap.opens(offset: 4, slotHeight: 52, wasOpen: false))
        XCTAssertTrue(LibraryTrackSearchSnap.opens(offset: 47, slotHeight: 52, wasOpen: true))
        XCTAssertFalse(LibraryTrackSearchSnap.opens(offset: 48, slotHeight: 52, wasOpen: true))
    }

    func testTrackSortReadsActiveSnapshotAndLocalPlayCounts() async throws {
        try store.database.execute("INSERT INTO sync_plans VALUES('staging', 'desk', '{}', 'staging', 0)")
        try store.database.execute("UPDATE sync_tracks SET planId = 'staging' WHERE trackId = 't3'")
        try store.database.execute("UPDATE sync_tracks SET playCount = 10 WHERE trackId = 't2'")

        let tracks = try await store.libraryTracks()
        let result = try await LibraryTrackResults.make(from: tracks, query: "", sort: .playCount, ascending: false)
        XCTAssertEqual(result.trackIDs, ["t2", "t1"])
        XCTAssertEqual(result.sections.count, 1)
        XCTAssertNil(result.sections.first?.label)

        try store.clearAll()
        let cleared = try await store.libraryTracks()
        XCTAssertTrue(cleared.isEmpty)
    }

    func testLastFmUsesFirstStructuredArtistWithoutSplittingItsName() throws {
        try store.database.execute("UPDATE sync_tracks SET rawJson = ? WHERE trackId = 't1'", .text("""
            {"title":"Song", "artists":[{"name":"Earth, Wind & Fire"},{"name":"Guest"}],
            "album_artists":[{"name":"First Band"},{"name":"Second Band"}]}
            """))
        let track = try XCTUnwrap(store.playbackItem(trackID: "t1")?.lastFmTrack)
        XCTAssertEqual(track, LastFmTrack(id: "t1", title: "Song", artist: "Earth, Wind & Fire", album: "Album",
                                          albumArtist: "First Band", number: 1))
    }

    func testResolvesAudioQualityFromSyncedMetadata() throws {
        let cases: [(String, PlaybackItem.AudioQuality.Tier?)] = [
            (#"{"format":"flac","bit_depth":16,"sample_rate":48000}"#, .lossless),
            (#"{"format":"flac","sample_rate":96000}"#, .hiRes),
            (#"{"format":"dsf"}"#, .dsd),
            (#"{"format":"mp3","sample_rate":96000}"#, nil),
            (#"{"format":"m4a","codec":"AAC"}"#, nil),
            (#"{"format":"mp4"}"#, nil),
            ("{}", nil),
        ]
        for (document, tier) in cases {
            try store.database.execute("UPDATE sync_tracks SET rawJson = ? WHERE trackId = 't1'", .text(document))
            XCTAssertEqual(try store.playbackItem(trackID: "t1")?.audioQuality?.tier, tier, document)
        }

        let alac = #"{"format":"M4A","codec":" alac ","bit_depth":"24","sample_rate":44100}"#
        try store.database.execute("UPDATE sync_tracks SET rawJson = ? WHERE trackId = 't1'", .text(alac))
        let quality = try XCTUnwrap(store.playbackItem(trackID: "t1")?.audioQuality)
        XCTAssertEqual(quality.tier, .hiRes)
        XCTAssertEqual(quality.sampleRate, 44_100)
        XCTAssertEqual(quality.bitDepth, 24)
        XCTAssertEqual(quality.codec, "ALAC")
    }

    func testListeningWritesAreIdempotentAndAggregated() throws {
        let start = Int64(Date(timeIntervalSince1970: 1_800_000_000).timeIntervalSince1970 * 1000)
        let attempt = PlaybackAttempt(id: "a1", sourceDeviceId: "phone", trackId: "t1", startedAt: start, endedAt: 0,
                                      startPositionMs: 0, listenedSeconds: 0, endReason: nil)
        let session = ListeningSession(id: "s1", sourceDeviceId: "phone", trackId: "t1", startedAt: start,
                                       endedAt: start + 60_000, listenedSeconds: 60, qualifiedPlay: true)
        for _ in 0..<2 {
            try store.recordListening(ListeningWriteAttemptStarted(value: attempt))
            try store.recordListening(ListeningWriteSession(value: session))
            try store.recordListening(ListeningWriteAttemptFinished(value: attempt.doCopy(
                id: "a1", sourceDeviceId: "phone", trackId: "t1", startedAt: start, endedAt: start + 60_000,
                startPositionMs: 0, listenedSeconds: 60, endReason: .completed)))
        }
        try store.recordListening(ListeningWriteQualifiedPlay(sourceDeviceId: "phone", trackId: "t1", occurredAt: start))

        let date = localDate(start)
        let daily = try store.database.query("SELECT * FROM daily_track_listening_stats WHERE trackId = 't1'")
        XCTAssertEqual(daily.count, 1)
        XCTAssertEqual(daily.first?["localDate"]?.string, date)
        XCTAssertEqual(daily.first?["listenedSeconds"]?.int, 60)
        XCTAssertEqual(daily.first?["playCount"]?.int, 1)
        let attempts = try store.database.query("SELECT * FROM daily_playback_attempt_stats")
        XCTAssertEqual(attempts.first?["attempts"]?.int, 1)
        XCTAssertEqual(attempts.first?["completed"]?.int, 1)
        XCTAssertEqual(attempts.first?["listenedSeconds"]?.int, 60)
        let playCount = try store.database.query("SELECT playCount FROM sync_tracks WHERE trackId = 't1'")
        XCTAssertEqual(playCount.first?["playCount"]?.int, 1)

        let snapshot = try awaitSnapshot()
        XCTAssertEqual(snapshot.sessions.map(\.id), ["s1"])
        XCTAssertEqual(snapshot.attempts.first?.endReason, .completed)
    }

    func testRecoveryStopsOpenAttemptsAndDropsOldHistory() throws {
        let old = PlaybackAttempt(id: "old", sourceDeviceId: "phone", trackId: "t1", startedAt: 1_000, endedAt: 2_000,
                                  startPositionMs: 0, listenedSeconds: 1, endReason: nil)
        try store.recordListening(ListeningWriteAttemptStarted(value: old))
        try store.recoverListening(now: 5_000, before: 0)
        let recovered = try store.database.query("SELECT endReason, endedAt FROM playback_attempts WHERE id = 'old'")
        XCTAssertEqual(recovered.first?["endReason"]?.string, "stopped")
        XCTAssertEqual(recovered.first?["endedAt"]?.int64, 5_000)

        try store.recoverListening(now: 10_000, before: 6_000)
        XCTAssertTrue(try store.database.query("SELECT id FROM playback_attempts").isEmpty)
    }

    func testSplitsListeningAcrossMidnight() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let midnight = Int64(try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 2)))
            .timeIntervalSince1970 * 1000)
        let parts = splitListeningByDate(startedAt: midnight - 30_000, endedAt: midnight + 90_000, seconds: 120,
                                         calendar: calendar)
        XCTAssertEqual(parts.map(\.0), ["2026-12-01", "2026-12-02"])
        XCTAssertEqual(parts.map(\.1), [30, 90])
    }

    // MARK: Fixtures

    private func insertTrack(_ id: String, album: String, audio: Bool, analysis: String?) throws {
        let raw = """
            {"id": "\(id)", "title": "Song \(id)", "duration": 215, "album_artists": [{"id": "aa", "name": "Album Artist"}]}
            """
        try store.database.execute("""
            INSERT INTO sync_tracks(planId, trackId, title, artists, album, albumId, artworkKey, playCount, createdAt,
                discNumber, trackNumber, syncOrder, rawJson)
            VALUES('plan', ?, ?, 'Artist', 'Album', ?, NULL, 0, '2026-12-01', 1, 1, 0, ?)
            """, .text(id), .text("Song \(id)"), .text(album), .text(raw))
        if audio {
            let relative = "\(IOSLibrarySyncStore.assetsDirectory)/\(id)"
            try Data([0]).write(to: directory.appendingPathComponent(relative))
            try store.database.execute("""
                INSERT INTO sync_assets(planId, assetId, kind, sha256, size, relativePath) VALUES('plan', ?, 'audio', ?, 1, ?)
                """, .text("audio:\(id)"), .text(id), .text(relative))
        }
        if let analysis {
            try store.database.execute("""
                INSERT INTO sync_documents(planId, kind, documentKey, rawJson) VALUES('plan', 'analysis', ?, ?)
                """, .text(id), .text(analysis))
        }
    }

    private func awaitSnapshot() throws -> ListeningSyncSnapshot {
        let expectation = expectation(description: "snapshot")
        var result: ListeningSyncSnapshot?
        let store = store!
        Task {
            result = try? await store.listeningSnapshot(reconciliationId: "r", sinceMs: 0)
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 5)
        return try XCTUnwrap(result)
    }
}
