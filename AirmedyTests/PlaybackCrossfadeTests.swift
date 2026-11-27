import XCTest
@testable import Airmedy

/// Audio adapter whose crossfade deck refuses to start, as SFB does when the
/// idle deck lost its preloaded track.
private actor RejectingCrossfadeAudio: PlaybackAudio {
    private let rejects: Bool
    private let playhead: Double
    private(set) var crossfades = 0
    init(rejects: Bool = true, playhead: Double = 0) {
        self.rejects = rejects
        self.playhead = playhead
    }
    private(set) var loads: [String] = []
    private(set) var enqueued: [String] = []
    private(set) var hardStarts = 0
    private var continuation: AsyncStream<PlaybackEvent>.Continuation?
    private var stream: AsyncStream<PlaybackEvent>?

    func prepare() {}
    func supportsStereoWidth() -> Bool { true }
    func load(path: String, folder: AccessibleFolder) { loads.append(path) }
    func enqueue(path: String, folder: AccessibleFolder) { enqueued.append(path) }
    func clearEnqueued() {}
    func setCrossfade(_ seconds: Double) {}
    func beginCrossfade(duration: Double, nextGainDB: Double) throws {
        if rejects { throw PlaybackError.audioUnavailable }
        crossfades += 1
    }
    func startPreloaded(nextGainDB: Double) throws {
        hardStarts += 1
        throw PlaybackError.audioUnavailable
    }
    func finishCrossfade() {}
    func applyEQ(profile: EQProfile, enabled: Bool, preamp: Double, width: Double) {}
    func preampGain(_ db: Double) {}
    func play() {}
    func pause() {}
    func stop() {}
    private(set) var seeks: [Double] = []
    func seek(_ seconds: Double) { seeks.append(seconds) }
    func volume(_ value: Double, muted: Bool) {}
    func position() -> Double { playhead }
    func events() -> AsyncStream<PlaybackEvent> {
        let (stream, continuation) = AsyncStream<PlaybackEvent>.makeStream()
        self.continuation = continuation
        return stream
    }
    func send(_ event: PlaybackEvent) { continuation?.yield(event) }
    func subscribed() -> Bool { continuation != nil }
    func nowPlaying(track: Track?, state: PlaybackState, position: Double, revision: UInt64) {}
    func close() { continuation?.finish() }
}

/// Mirrors `SQLiteConnection`, whose reads throw `CancellationError` in a cancelled task.
private actor CrossfadeRepository: PlaybackRepository {
    private let tracks: [Track]
    private let crossfade: Int
    init(duration: Int = 100, crossfade: Int = 5) {
        // Only the first track is short, so a fixed playhead triggers exactly one fade.
        tracks = ["a", "b", "c"].map { Track(id: $0, path: "/Music/\($0).mp3", title: $0, duration: $0 == "a" ? duration : 100) }
        self.crossfade = crossfade
    }

    func playbackTracks(offset: Int, limit: Int) -> [Track] { Array(tracks.dropFirst(offset).prefix(limit)) }
    func samplePlaybackTracks(limit: Int) -> [Track] { Array(tracks.prefix(limit)) }
    func recentlyAddedTracks(limit: Int) -> [Track] { Array(tracks.prefix(limit)) }
    func albumTracks(id: String, offset: Int, limit: Int?) -> [Track] { [] }
    func playbackTracks(ids: [String]) -> [Track] { ids.compactMap { id in tracks.first { $0.id == id } } }
    func accessibleFolder(for path: String) throws -> AccessibleFolder? {
        try Task.checkCancellation()
        return AccessibleFolder(id: "music", path: "/Music", bookmark: Data())
    }
    func loadPlayback() -> SavedPlayback {
        var saved = SavedPlayback()
        saved.original = ["a", "b", "c"]
        saved.order = ["a", "b", "c"]
        saved.currentID = "a"
        saved.crossfadeSeconds = crossfade
        return saved
    }
    func savePlayback(_ state: SavedPlayback) {}
    func analysisEnabled() -> Bool { false }
    func similarTracks(seedID: String, excluding ids: [String], limit: Int) -> [Track] { [] }
    func gainMetrics(trackID: String, albumID: String?) -> GainMetrics? { nil }
}

private actor CrossfadePower: PlaybackPower { func setActive(_ active: Bool) {} }
private actor CrossfadeNotifier: TrackTransitionNotifier {
    private(set) var trackIDs: [String] = []
    func notify(_ track: Track) { trackIDs.append(track.id) }
}

final class LibraryShuffleTests: XCTestCase {
    func testAlbumPlaybackUsesDiscOrderBeyondDetailPageAndEmptyAlbumKeepsQueue() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("library.sqlite")
        let repository = SQLiteStore()
        try await repository.open(url: url)
        let db = try SQLiteConnection(url: url)
        try db.run("INSERT INTO watched_folders (id,path,bookmark_data,created_at) VALUES ('music','/Music',X'00','2026-01-01')")
        try db.run("""
            INSERT INTO albums (id,title,sort_title,normalization_key,created_at,updated_at)
            VALUES ('album','Album','Album','album','2026-01-01','2026-01-01')
            """)
        try db.run("""
            WITH RECURSIVE fixture(n) AS (VALUES(1) UNION ALL SELECT n+1 FROM fixture WHERE n<120)
            INSERT INTO tracks (id,path,title,sort_title,album_id,disc_number,track_number,mtime,created_at,updated_at)
            SELECT printf('%03d',n),'/Music/'||n||'.mp3',n,n,'album',
                   CASE WHEN n=120 THEN 1 ELSE 2 END,n,0,'2026-01-01','2026-01-01' FROM fixture
            """)
        let audio = RejectingCrossfadeAudio()
        let playback = PlaybackService(repository: repository, audio: audio,
                                       power: CrossfadePower(), notifier: CrossfadeNotifier())
        try await playback.start()
        try await playback.playAlbum(id: "album", shuffled: false)
        let played = await playback.snapshot()
        XCTAssertEqual(played.current?.id, "120")
        XCTAssertEqual(played.queue.map(\.id), ["120"] + (1..<120).map { String(format: "%03d", $0) })
        try await playback.playAlbum(id: "missing", shuffled: false)
        let afterEmpty = await playback.snapshot()
        XCTAssertEqual(afterEmpty.queue, played.queue)

        try await playback.setMaxQueueSize(100)
        try await playback.playAlbum(id: "album", shuffled: true)
        let shuffled = await playback.snapshot()
        XCTAssertTrue(shuffled.shuffle)
        XCTAssertEqual(Set(shuffled.queue.map(\.id)).count, 100)
        let selected = Set(shuffled.queue.map(\.id))
        try await playback.shuffle(false)
        let restored = await playback.snapshot()
        XCTAssertEqual(restored.queue.map(\.id), played.queue.map(\.id).filter(selected.contains))
        XCTAssertEqual(restored.current?.id, shuffled.current?.id)

        try await playback.shuffleTracks(["120", "003", "055"])
        let filtered = await playback.snapshot()
        XCTAssertTrue(filtered.shuffle)
        XCTAssertEqual(Set(filtered.queue.map(\.id)), ["120", "003", "055"])
        try await playback.shuffle(false)
        let filteredRestored = await playback.snapshot()
        XCTAssertEqual(filteredRestored.queue.map(\.id), ["120", "003", "055"])
        try await playback.shutdown()
        await repository.close()
    }

    func testShuffleSamplesWholeLibraryAndUnshuffleRestoresSelectedTracksInSourceOrder() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("library.sqlite")
        let repository = SQLiteStore()
        try await repository.open(url: url)
        let audio = RejectingCrossfadeAudio()
        let playback = PlaybackService(repository: repository, audio: audio,
                                       power: CrossfadePower(), notifier: CrossfadeNotifier())
        try await playback.start()
        try await playback.setMaxQueueSize(100)
        try await playback.shuffleLibrary()
        let empty = await playback.snapshot()
        XCTAssertEqual(empty.state, .stopped)
        XCTAssertFalse(empty.shuffle)
        XCTAssertTrue(empty.queue.isEmpty)

        let db = try SQLiteConnection(url: url)
        try db.run("""
            INSERT INTO watched_folders (id,path,bookmark_data,created_at) VALUES ('music','/Music',X'00','2026-01-01');
            """)
        try db.run("""
            WITH RECURSIVE fixture(n) AS (VALUES(1) UNION ALL SELECT n+1 FROM fixture WHERE n<200)
            INSERT INTO tracks (id,path,title,sort_title,mtime,created_at,updated_at)
            SELECT printf('%03d',n),'/Music/'||n||'.mp3',n,printf('%03d',n),0,'2026-01-01','2026-01-01' FROM fixture
            """)
        try await playback.playTracks(["001"], start: "001")
        try await playback.shuffleLibrary()
        let shuffled = await playback.snapshot()
        let ids = shuffled.queue.map(\.id)
        XCTAssertTrue(shuffled.shuffle)
        XCTAssertEqual(shuffled.state, .playing)
        XCTAssertEqual(Set(ids).count, 100)
        XCTAssertTrue(ids.contains { $0 > "100" })
        XCTAssertEqual(shuffled.current?.id, ids.first)
        let loads = await audio.loads
        XCTAssertEqual(loads.last, shuffled.current?.path)

        try await playback.shuffle(false)
        let restored = await playback.snapshot()
        XCTAssertEqual(restored.queue.map(\.id), ids.sorted())
        XCTAssertEqual(restored.current?.id, shuffled.current?.id)
        try await playback.shutdown()
        await repository.close()
    }
}

final class PlaybackCrossfadeTests: XCTestCase {
    /// Regression: a rejected crossfade hand-off surfaced `PlaybackError.audioUnavailable`
    /// and stopped playback. The track end must hard-load the next track instead.
    func testRejectedPreloadedHandOffFallsBackToLoadingNextTrack() async throws {
        let audio = RejectingCrossfadeAudio()
        let notifier = CrossfadeNotifier()
        let playback = PlaybackService(repository: CrossfadeRepository(), audio: audio,
                                       power: CrossfadePower(), notifier: notifier)
        try await playback.start()
        try await playback.play()
        var enqueued = await audio.enqueued
        XCTAssertEqual(enqueued.last, "/Music/b.mp3")
        while !(await audio.subscribed()) { await Task.yield() }

        await audio.send(.ended)
        var snapshot = await playback.snapshot()
        for _ in 0 ..< 1000 where snapshot.current?.id != "b" {
            await Task.yield()
            snapshot = await playback.snapshot()
        }

        XCTAssertEqual(snapshot.current?.id, "b")
        XCTAssertEqual(snapshot.state, .playing)
        XCTAssertNil(snapshot.error)
        let hardStarts = await audio.hardStarts
        let loads = await audio.loads
        enqueued = await audio.enqueued
        XCTAssertEqual(hardStarts, 1)
        XCTAssertEqual(loads.last, "/Music/b.mp3")
        XCTAssertEqual(enqueued.last, "/Music/c.mp3")
        try await assertNotification("b", from: notifier)
        try await playback.shutdown()
    }

    func testGaplessAdvanceOnlyNotifiesForADifferentTrackWhenEnabled() async throws {
        let audio = RejectingCrossfadeAudio()
        let notifier = CrossfadeNotifier()
        let playback = PlaybackService(repository: CrossfadeRepository(crossfade: 0), audio: audio,
                                       power: CrossfadePower(), notifier: notifier)
        try await playback.start()
        try await playback.play()
        while !(await audio.subscribed()) { await Task.yield() }

        try await playback.repeatMode(.one)
        await audio.send(.ended)
        await audio.send(.pause)
        try await waitUntilPaused(playback)
        let repeated = await playback.snapshot()
        XCTAssertEqual(repeated.current?.id, "a")
        try await playback.repeatMode(.off)
        try await playback.next()
        try await playback.setAutoAdvanceNotifications(false)
        try await playback.play()
        await audio.send(.ended)
        await audio.send(.pause)
        try await waitUntilPaused(playback)
        let silent = await playback.snapshot()
        XCTAssertEqual(silent.current?.id, "c")

        try await playback.setAutoAdvanceNotifications(true)
        try await playback.repeatMode(.all)
        try await playback.play()
        await audio.send(.ended)
        try await assertNotification("a", from: notifier)
        try await playback.shutdown()
    }

    private func waitUntilPaused(_ playback: PlaybackService) async throws {
        for _ in 0 ..< 100 {
            if await playback.snapshot().state == .paused { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Playback did not pause after the end event")
    }

    private func assertNotification(_ id: String, from notifier: CrossfadeNotifier) async throws {
        for _ in 0 ..< 100 {
            if !(await notifier.trackIDs).isEmpty { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let trackIDs = await notifier.trackIDs
        XCTAssertEqual(trackIDs, [id])
    }

    /// A seek chosen on a track that a transition (such as the crossfade the seek
    /// itself triggered) already replaced must not land on the next track; otherwise
    /// a slider held in the fade window keeps skipping tracks.
    func testSeekForReplacedTrackIsDropped() async throws {
        let audio = RejectingCrossfadeAudio(rejects: false)
        let playback = PlaybackService(repository: CrossfadeRepository(), audio: audio,
                                       power: CrossfadePower(), notifier: CrossfadeNotifier())
        try await playback.start()
        try await playback.play()
        try await playback.next()
        let before = await audio.seeks.count

        try await playback.seek(50, trackID: "a")
        var snapshot = await playback.snapshot()
        var seeks = await audio.seeks
        XCTAssertEqual(snapshot.current?.id, "b")
        XCTAssertEqual(snapshot.position, 0)
        XCTAssertEqual(seeks.count, before)

        try await playback.seek(50, trackID: "b")
        snapshot = await playback.snapshot()
        seeks = await audio.seeks
        XCTAssertEqual(snapshot.position, 50)
        XCTAssertEqual(seeks.last, 50)
        try await playback.shutdown()
    }

    /// Regression: the fade timer cancelled its own task in `finishFade`, so the
    /// follow-up preload's database read surfaced `CancellationError` to the user.
    func testCompletedFadePreloadsFollowingTrackWithoutError() async throws {
        let audio = RejectingCrossfadeAudio(rejects: false, playhead: 1.5)
        let notifier = CrossfadeNotifier()
        let playback = PlaybackService(repository: CrossfadeRepository(duration: 2, crossfade: 1), audio: audio,
                                       power: CrossfadePower(), notifier: notifier)
        try await playback.start()
        try await playback.play()

        var fading = await playback.snapshot()
        for _ in 0 ..< 60 where fading.current?.id != "b" {
            try await Task.sleep(for: .milliseconds(50))
            fading = await playback.snapshot()
        }
        XCTAssertEqual(fading.crossfade?.incomingID, "b")
        XCTAssertEqual(fading.crossfade?.duration, 1)
        try await assertNotification("b", from: notifier)

        var enqueued = await audio.enqueued
        for _ in 0 ..< 60 where enqueued.last != "/Music/c.mp3" {
            try await Task.sleep(for: .milliseconds(100))
            enqueued = await audio.enqueued
        }

        let snapshot = await playback.snapshot()
        XCTAssertNil(snapshot.crossfade)
        let crossfades = await audio.crossfades
        XCTAssertEqual(crossfades, 1)
        XCTAssertEqual(snapshot.current?.id, "b")
        XCTAssertEqual(enqueued.last, "/Music/c.mp3")
        XCTAssertNil(snapshot.error)
        try await playback.shutdown()
    }
}
