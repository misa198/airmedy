import os
import XCTest
@testable import Airmedy

private actor RecordingListeningRepository: ListeningRepository {
    private(set) var sessions: [ListeningSession] = []
    private(set) var starts: [PlaybackAttempt] = []
    private(set) var finishes: [PlaybackAttempt] = []
    private(set) var playCounts: [String] = []
    private(set) var maintenance = 0

    func recordSession(_ session: ListeningSession) { sessions.append(session) }
    func recordAttemptStart(_ attempt: PlaybackAttempt) { starts.append(attempt) }
    func finalizeAttempt(_ attempt: PlaybackAttempt) { finishes.append(attempt) }
    func incrementPlayCount(trackID: String) { playCounts.append(trackID) }
    func recoverOpenAttempts() { maintenance += 1 }
    func cleanupListening(before date: Date) {}
}

private final class TestClock: Sendable {
    private let value = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_800_000_000))
    func now() -> Date { value.withLock { $0 } }
    func advance(_ seconds: TimeInterval) { value.withLock { $0 += seconds } }
}

private actor ListeningAudio: PlaybackAudio {
    func prepare() {}
    func supportsStereoWidth() -> Bool { true }
    func load(path: String, folder: AccessibleFolder) {}
    func enqueue(path: String, folder: AccessibleFolder) {}
    func clearEnqueued() {}
    func setCrossfade(_ seconds: Double) {}
    func beginCrossfade(duration: Double, nextGainDB: Double) {}
    func startPreloaded(nextGainDB: Double) {}
    func finishCrossfade() {}
    func applyEQ(profile: EQProfile, enabled: Bool, preamp: Double, width: Double) {}
    func preampGain(_ db: Double) {}
    func play() {}
    func pause() {}
    func stop() {}
    func seek(_ seconds: Double) {}
    func volume(_ value: Double, muted: Bool) {}
    func position() -> Double { 0 }
    func events() -> AsyncStream<PlaybackEvent> { AsyncStream { _ in } }
    func nowPlaying(track: Track?, state: PlaybackState, position: Double, revision: UInt64) {}
    func close() {}
}

private actor ListeningPlaybackRepository: PlaybackRepository {
    private let tracks = ["a", "b"].map { Track(id: $0, path: "/Music/\($0).mp3", title: $0, duration: 200) }
    func playbackTracks(offset: Int, limit: Int) -> [Track] { Array(tracks.dropFirst(offset).prefix(limit)) }
    func samplePlaybackTracks(limit: Int) -> [Track] { Array(tracks.prefix(limit)) }
    func recentlyAddedTracks(limit: Int) -> [Track] { [] }
    func albumTracks(id: String, offset: Int, limit: Int?) -> [Track] { [] }
    func playbackTracks(ids: [String]) -> [Track] { ids.compactMap { id in tracks.first { $0.id == id } } }
    func accessibleFolder(for path: String) -> AccessibleFolder? { AccessibleFolder(id: "m", path: "/Music", bookmark: Data()) }
    func loadPlayback() -> SavedPlayback { SavedPlayback() }
    func savePlayback(_ state: SavedPlayback) {}
    func analysisEnabled() -> Bool { false }
    func similarTracks(seedID: String, excluding ids: [String], limit: Int) -> [Track] { [] }
    func gainMetrics(trackID: String, albumID: String?) -> GainMetrics? { nil }
}

private actor ListeningPower: PlaybackPower { func setActive(_ active: Bool) {} }
private actor ListeningNotifier: TrackTransitionNotifier { func notify(_ track: Track) {} }

final class ListeningTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func sessions(_ effects: [ListeningEffect]) -> [ListeningSession] {
        effects.compactMap { if case .session(let value) = $0 { value } else { nil } }
    }

    private func counted(_ effects: [ListeningEffect]) -> Bool {
        effects.contains { if case .playCounted = $0 { true } else { false } }
    }

    // MARK: Tracker (desktop player_service_test listening cases)

    func testFlushPersistsPlayedTimeAndDropsShortSessions() {
        var tracker = ListeningTracker()
        _ = tracker.started(trackID: "t", duration: 200, position: 0, now: t0)
        let short = tracker.ended(.skipped, now: t0 + 9)
        XCTAssertTrue(sessions(short).isEmpty, "sessions under 10 s are not recorded")

        _ = tracker.started(trackID: "t", duration: 200, position: 0, now: t0)
        let effects = tracker.ended(.stopped, now: t0 + 12)
        XCTAssertEqual(sessions(effects).map(\.listenedSeconds), [12])
        XCTAssertEqual(sessions(effects).first?.startedAt, t0)
    }

    func testAttemptSurvivesPauseAndResumeWhileSessionsSplit() {
        var tracker = ListeningTracker()
        let start = tracker.started(trackID: "t", duration: 200, position: 42, now: t0)
        let paused = tracker.paused(now: t0 + 23)
        let resumed = tracker.resumed(trackID: "t", duration: 200, position: 65, now: t0 + 100)
        let ended = tracker.ended(.stopped, now: t0 + 160)

        guard case .attemptStarted(let attempt) = start.first else { return XCTFail("missing attempt start") }
        XCTAssertEqual(attempt.startPositionSeconds, 42)
        XCTAssertTrue(resumed.isEmpty, "resume continues the same attempt")
        XCTAssertEqual(sessions(paused + ended).map(\.listenedSeconds), [23, 60])
        guard case .attemptFinished(let finished) = ended.last else { return XCTFail("missing attempt finish") }
        XCTAssertEqual(finished.id, attempt.id)
        XCTAssertEqual(finished.endReason, .stopped)
        XCTAssertEqual(finished.listenedSeconds, 83)
        XCTAssertEqual(finished.endedAt, t0 + 160)
    }

    func testRestoredTrackResumeStartsSessionAndAttempt() {
        var tracker = ListeningTracker()
        tracker.selected(trackID: "t", duration: 200, position: 50, now: t0)
        XCTAssertTrue(tracker.ended(.skipped, now: t0 + 5).isEmpty, "a loaded but unplayed track records nothing")
        let resumed = tracker.resumed(trackID: "t", duration: 200, position: 50, now: t0 + 10)
        guard case .attemptStarted(let attempt) = resumed.first else { return XCTFail("missing attempt start") }
        XCTAssertEqual(attempt.startPositionSeconds, 50)
        XCTAssertEqual(sessions(tracker.paused(now: t0 + 30)).map(\.listenedSeconds), [20])
    }

    func testNowPlayingAndScrobbleThresholds() {
        var tracker = ListeningTracker()
        _ = tracker.started(trackID: "t", duration: 200, position: 0, now: t0)
        XCTAssertTrue(tracker.tick(trackID: "t", position: 0.5, playing: true, now: t0 + 0.5).isEmpty)
        XCTAssertEqual(tracker.tick(trackID: "t", position: 3, playing: true, now: t0 + 3), [.nowPlaying(trackID: "t")])
        // 99 s also crosses the one-minute checkpoint: that span is not a qualified play.
        let checkpoint = tracker.tick(trackID: "t", position: 99, playing: true, now: t0 + 99)
        XCTAssertFalse(counted(checkpoint))
        XCTAssertEqual(sessions(checkpoint).map(\.qualifiedPlay), [false])
        XCTAssertEqual(tracker.tick(trackID: "t", position: 100, playing: true, now: t0 + 100),
                       [.playCounted(trackID: "t"), .scrobble(trackID: "t", startedAt: t0)])
        XCTAssertTrue(tracker.tick(trackID: "t", position: 150, playing: true, now: t0 + 150).isEmpty, "counted once")
        // The session span containing the threshold is the qualified play.
        let ended = sessions(tracker.ended(.completed, now: t0 + 160))
        XCTAssertEqual(ended.map(\.qualifiedPlay), [true])
        XCTAssertEqual(ended.map(\.listenedSeconds), [61])
    }

    func testScrobbleCapShortTracksStaleReportsAndPausedTicks() {
        var long = ListeningTracker()
        _ = long.started(trackID: "long", duration: 1200, position: 0, now: t0)
        _ = long.tick(trackID: "long", position: 1, playing: true, now: t0 + 1)
        XCTAssertFalse(counted(long.tick(trackID: "long", position: 239, playing: true, now: t0 + 239)))
        XCTAssertTrue(counted(long.tick(trackID: "long", position: 240, playing: true, now: t0 + 240)))

        var short = ListeningTracker()
        _ = short.started(trackID: "short", duration: 29, position: 0, now: t0)
        _ = short.tick(trackID: "short", position: 1, playing: true, now: t0 + 1)
        XCTAssertFalse(counted(short.tick(trackID: "short", position: 28, playing: true, now: t0 + 28)))

        var stale = ListeningTracker()
        _ = stale.started(trackID: "s", duration: 200, position: 0, now: t0)
        // A previous track's position reported right after the switch is ignored.
        XCTAssertTrue(stale.tick(trackID: "s", position: 150, playing: true, now: t0 + 1).isEmpty)
        XCTAssertTrue(stale.tick(trackID: "other", position: 1, playing: true, now: t0 + 1).isEmpty)
        XCTAssertTrue(stale.tick(trackID: "s", position: 1, playing: false, now: t0 + 1).isEmpty)
        XCTAssertFalse(counted(stale.tick(trackID: "s", position: 110, playing: false, now: t0 + 110)), "paused ticks never count")
    }

    func testSeekAdjustsScrobbleStartAndRestartCountsAgain() {
        var tracker = ListeningTracker()
        _ = tracker.started(trackID: "t", duration: 200, position: 0, now: t0)
        tracker.seeked(to: 120, now: t0 + 5)
        let afterSeek = tracker.tick(trackID: "t", position: 120.5, playing: true, now: t0 + 5.5)
        XCTAssertTrue(afterSeek.contains(.scrobble(trackID: "t", startedAt: t0 - 115)))
        // Repeat One / seek to start: the same track may count again.
        XCTAssertFalse(counted(tracker.tick(trackID: "t", position: 0.5, playing: true, now: t0 + 200)))
        XCTAssertTrue(counted(tracker.tick(trackID: "t", position: 100, playing: true, now: t0 + 300)))
    }

    func testCheckpointPersistsEveryMinuteOfUninterruptedPlayback() {
        var tracker = ListeningTracker()
        _ = tracker.started(trackID: "t", duration: 600, position: 0, now: t0)
        XCTAssertTrue(sessions(tracker.tick(trackID: "t", position: 59, playing: true, now: t0 + 59)).isEmpty)
        let first = sessions(tracker.tick(trackID: "t", position: 60, playing: true, now: t0 + 60))
        XCTAssertEqual(first.map(\.listenedSeconds), [60])
        XCTAssertEqual(first.first?.endedAt, t0 + 60)
        XCTAssertEqual(sessions(tracker.ended(.stopped, now: t0 + 75)).map(\.listenedSeconds), [15])
    }

    func testCrossfadeSplitsOverlapBetweenTracks() {
        var tracker = ListeningTracker()
        _ = tracker.started(trackID: "out", duration: 200, position: 0, now: t0)
        let handOff = tracker.crossfadeStarted(outgoingID: "out", incomingID: "in", duration: 200, fadeSeconds: 8, now: t0 + 100)
        XCTAssertEqual(sessions(handOff).map(\.trackID), ["out"])
        XCTAssertTrue(handOff.contains { if case .attemptFinished(let a) = $0 { a.endReason == .completed } else { false } })
        let share = sessions(tracker.crossfadeFinished(now: t0 + 104))
        XCTAssertEqual(share.map(\.trackID), ["out"])
        XCTAssertEqual(share.map(\.listenedSeconds), [2])
        XCTAssertEqual(share.first?.qualifiedPlay, false)
        XCTAssertEqual(sessions(tracker.ended(.stopped, now: t0 + 120)).map(\.listenedSeconds), [18])
        XCTAssertTrue(tracker.crossfadeFinished(now: t0 + 130).isEmpty, "a finished fade is not split twice")
    }

    func testLocalDaySplitAtMidnight() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Ho_Chi_Minh"))
        let start = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 7, day: 22, hour: 23, minute: 59, second: 50)))
        XCTAssertEqual(ListeningDays.split(start: start, end: start + 20, seconds: 20, calendar: calendar),
                       ["2026-07-22": 10, "2026-07-23": 10])
        XCTAssertEqual(ListeningDays.split(start: start, end: start, seconds: 7, calendar: calendar), ["2026-07-22": 7])
    }

    // MARK: Recorder and PlaybackService integration

    func testRecorderRunsMaintenanceFirstAndDrainsOnShutdown() async throws {
        let repository = RecordingListeningRepository()
        let recorder = ListeningRecorder(repository: repository)
        await recorder.start()
        recorder.submit([.playCounted(trackID: "t")])
        await recorder.shutdown()
        recorder.submit([.playCounted(trackID: "late")])
        let maintenance = await repository.maintenance
        let counts = await repository.playCounts
        XCTAssertEqual(maintenance, 1)
        XCTAssertEqual(counts, ["t"])
    }

    func testPlaybackRecordsPauseSkipAndStopBoundaries() async throws {
        let repository = RecordingListeningRepository()
        let recorder = ListeningRecorder(repository: repository)
        await recorder.start()
        let clock = TestClock()
        let playback = PlaybackService(repository: ListeningPlaybackRepository(), audio: ListeningAudio(),
                                       power: ListeningPower(), notifier: ListeningNotifier(),
                                       listening: recorder, clock: { clock.now() })
        try await playback.start()
        try await playback.playTracks(["a", "b"], start: "a")
        clock.advance(15)
        try await playback.pause()
        // Navigation while paused skips the paused attempt (desktop left it open).
        try await playback.next()
        try await playback.play()
        clock.advance(12)
        try await playback.stop()
        try await playback.shutdown()
        await recorder.shutdown()

        let sessions = await repository.sessions
        let starts = await repository.starts
        let finishes = await repository.finishes
        XCTAssertEqual(sessions.map(\.trackID), ["a", "b"])
        XCTAssertEqual(sessions.map(\.listenedSeconds), [15, 12])
        XCTAssertEqual(starts.map(\.trackID), ["a", "b"])
        XCTAssertEqual(finishes.map(\.trackID), ["a", "b"])
        XCTAssertEqual(finishes.map(\.endReason), [.skipped, .stopped])
        XCTAssertEqual(finishes.map(\.listenedSeconds), [15, 12])
    }

    // MARK: SQLite (desktop listening_repository_test write cases)

    func testSQLiteSessionsRollUpByLocalDayOnceAndPlayCountsOnEndDay() async throws {
        let (store, db) = try await openStore()
        let calendar = Calendar.current
        let midnight = calendar.startOfDay(for: Date()) - 86_400
        let session = ListeningSession(id: "s1", trackID: "t1", startedAt: midnight - 30, endedAt: midnight + 30,
                                       listenedSeconds: 60, qualifiedPlay: true)
        try await store.recordSession(session)
        try await store.recordSession(session)
        try await store.recordSession(ListeningSession(id: "s2", trackID: "t1", startedAt: midnight + 60, endedAt: midnight + 105,
                                                       listenedSeconds: 45, qualifiedPlay: false))
        try await store.incrementPlayCount(trackID: "t1")

        XCTAssertEqual(try db.integers("SELECT count(*) FROM listening_sessions"), [2])
        let rows = try db.rows("SELECT local_date,listened_seconds,play_count FROM daily_track_listening_stats ORDER BY local_date")
        XCTAssertEqual(rows.map { $0["local_date"]!.string },
                       [ListeningDays.key(midnight - 30, calendar: calendar), ListeningDays.key(midnight, calendar: calendar)])
        XCTAssertEqual(rows.map { $0["listened_seconds"]!.integer }, [30, 75])
        XCTAssertEqual(rows.map { $0["play_count"]!.integer }, [0, 1])
        XCTAssertEqual(try db.integers("SELECT play_count FROM tracks WHERE id='t1'"), [1])
    }

    func testSQLiteAttemptsAggregateRecoverAndCleanup() async throws {
        let (store, db) = try await openStore()
        let now = Date()
        for (index, reason) in [PlaybackEndReason.completed, .skipped, .stopped].enumerated() {
            var attempt = PlaybackAttempt(id: "a\(index)", trackID: "t1", startedAt: now, startPositionSeconds: 12)
            try await store.recordAttemptStart(attempt)
            attempt.endedAt = now + 60
            attempt.listenedSeconds = 60
            attempt.endReason = reason
            try await store.finalizeAttempt(attempt)
            try await store.finalizeAttempt(attempt)
        }
        // A finish whose start write was dropped still counts one attempt.
        try await store.finalizeAttempt(PlaybackAttempt(id: "lost", trackID: "t1", startedAt: now, startPositionSeconds: 0,
                                                        endedAt: now + 5, listenedSeconds: 5, endReason: .skipped))
        try await store.recordAttemptStart(PlaybackAttempt(id: "open", trackID: "t1", startedAt: now, startPositionSeconds: 0))
        try await store.recoverOpenAttempts()

        let stats = try XCTUnwrap(try db.rows("SELECT attempts,completed,skipped,stopped,listened_seconds FROM daily_playback_attempt_stats").first)
        XCTAssertEqual(stats["attempts"]!.integer, 5)
        XCTAssertEqual(stats["completed"]!.integer, 1)
        XCTAssertEqual(stats["skipped"]!.integer, 2)
        XCTAssertEqual(stats["stopped"]!.integer, 2)
        XCTAssertEqual(stats["listened_seconds"]!.integer, 185)
        XCTAssertEqual(try db.rows("SELECT end_reason FROM playback_attempts WHERE id='open'").first?["end_reason"]?.string, "stopped")

        let old = now - 181 * 86_400
        try await store.recordSession(ListeningSession(id: "old", trackID: "t1", startedAt: old, endedAt: old + 60,
                                                       listenedSeconds: 60, qualifiedPlay: false))
        try await store.cleanupListening(before: now - 180 * 86_400)
        XCTAssertEqual(try db.integers("SELECT count(*) FROM listening_sessions"), [0])
        XCTAssertEqual(try db.integers("SELECT count(*) FROM playback_attempts"), [5])
        XCTAssertEqual(try db.integers("SELECT count(*) FROM daily_track_listening_stats"), [1], "aggregates are kept")
    }

    func testSQLiteLastFmTrackUsesFirstArtistsAndDesktopFieldRules() async throws {
        let (store, db) = try await openStore()
        try db.run("""
            INSERT INTO artists (id,name,sort_name,normalization_key,created_at,updated_at) VALUES
            ('x','Second','Second','second','2026','2026'),('y','First','First','first','2026','2026'),('z','Band','Band','band','2026','2026')
            """)
        try db.run("INSERT INTO track_artists (track_id,artist_id,position) VALUES ('t1','x',1),('t1','y',0)")
        try db.run("INSERT INTO track_album_artists (track_id,artist_id,position) VALUES ('t1','z',0)")
        let track = try await store.lastFmTrack(id: "t1")
        XCTAssertEqual(track, LastFmTrack(artist: "First", title: "Song", album: "Album", albumArtist: "Band",
                                          trackNumber: 3, duration: 241))
        let missing = try await store.lastFmTrack(id: "missing")
        XCTAssertNil(missing)
    }

    private func openStore() async throws -> (SQLiteStore, SQLiteConnection) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("test.sqlite")
        let store = SQLiteStore()
        try await store.open(url: url)
        let db = try SQLiteConnection(url: url)
        try db.run("""
            INSERT INTO albums (id,title,sort_title,normalization_key,created_at,updated_at)
            VALUES ('album','Album','Album','album','2026-01-01','2026-01-01')
            """)
        try db.run("""
            INSERT INTO tracks (id,path,title,sort_title,album_id,track_number,duration,mtime,created_at,updated_at)
            VALUES ('t1','/Music/t1.mp3','Song','Song','album',3,241,0,'2026-01-01','2026-01-01')
            """)
        return (store, db)
    }
}
