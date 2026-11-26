import AVFoundation
import XCTest
@testable import Airmedy

final class MoodRadioTests: XCTestCase {
    func testSelectionDiversifiesAndRestrictsTheFirstThreeDraws() {
        let diverse = [
            candidate("one", album: "a", artist: "a"),
            candidate("two", album: "b", artist: "a"),
            candidate("three", album: "a", artist: "b"),
            candidate("four", album: "c", artist: "c")
        ]
        XCTAssertEqual(MoodRadio.select(from: diverse, random: { 0 }).map(\.id), ["one", "four", "three", "two"])

        let ranked = (0..<MoodRadio.candidateLimit).map { candidate(String($0)) }
        let selected = MoodRadio.select(from: ranked, random: { 0.9999 }).map(\.id)
        XCTAssertEqual(Array(selected.prefix(4)), ["19", "20", "21", "79"])
        XCTAssertEqual(selected.count, 15)
        XCTAssertEqual(Set(selected).count, 15)
    }

    func testSQLiteRanksOnlyCompleteTracksAndExcludesBeforeLimit() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("mood.sqlite")
        let store = SQLiteStore()
        try await store.open(url: url)
        let db = try SQLiteConnection(url: url)
        try db.run("""
            INSERT INTO tracks (id,path,title,sort_title,mtime,created_at,updated_at) VALUES
                ('seed','/seed','seed','seed',0,'2026-01-01','2026-01-01'),
                ('nearest','/nearest','nearest','nearest',0,'2026-01-01','2026-01-01'),
                ('brightness','/brightness','brightness','brightness',0,'2026-01-01','2026-01-01'),
                ('tempo','/tempo','tempo','tempo',0,'2026-01-01','2026-01-01'),
                ('incomplete','/incomplete','incomplete','incomplete',0,'2026-01-01','2026-01-01'),
                ('unanalyzed','/unanalyzed','unanalyzed','unanalyzed',0,'2026-01-01','2026-01-01')
            """)
        try db.run("""
            INSERT INTO track_features (track_id,analyzed_at,energy,danceability,brightness,tempo) VALUES
                ('seed','2026-01-01',0.5,0.5,0.5,100),
                ('nearest','2026-01-01',0.5,0.5,0.5,100),
                ('brightness','2026-01-01',0.5,0.5,0.6,100),
                ('tempo','2026-01-01',0.5,0.5,0.5,140),
                ('incomplete','2026-01-01',0.5,0.5,NULL,100)
            """)
        let ranked = try await store.similarTracks(seedID: "seed", excluding: [], limit: 80)
        XCTAssertEqual(ranked.map(\.id), ["nearest", "brightness", "tempo"])
        let exclusions = (0..<33_000).map { "queued-\($0)" } + ["nearest"]
        let limited = try await store.similarTracks(seedID: "seed", excluding: exclusions, limit: 1)
        XCTAssertEqual(limited.map(\.id), ["brightness"])
        for seed in ["incomplete", "unanalyzed"] {
            let results = try await store.similarTracks(seedID: seed, excluding: [], limit: 80)
            XCTAssertTrue(results.isEmpty)
        }
        await store.close()
    }

    func testCurrentSeedKeepsPausedPositionAndSeedOnlyStationRestoresAsOrdinaryQueue() async throws {
        let repository = MoodRadioTestRepository()
        let player = makePlayer(repository)
        try await player.start()
        try await player.playTracks(["seed", "other"], start: "seed")
        try await player.pause()
        try await player.seek(12)
        try await player.startMoodRadio(seedID: "seed")

        let radio = await player.snapshot()
        XCTAssertTrue(radio.moodRadioActive)
        XCTAssertEqual(radio.current?.id, "seed")
        XCTAssertEqual(radio.queue.map(\.id), ["seed"])
        XCTAssertEqual(radio.state, .paused)
        XCTAssertEqual(radio.position, 12)
        try await player.shutdown()

        let restored = makePlayer(repository)
        try await restored.start()
        let saved = await restored.snapshot()
        XCTAssertEqual(saved.queue.map(\.id), ["seed"])
        XCTAssertFalse(saved.moodRadioActive)
        try await restored.shutdown()
    }

    func testUnshuffleRefillsFromCurrentTrackAndRestoresGeneratedOrder() async throws {
        let repository = MoodRadioTestRepository()
        await repository.setMatches(["a", "b", "c", "d"], for: "seed")
        let player = makePlayer(repository)
        try await player.start()
        try await player.startMoodRadio(seedID: "seed")
        let seedSnapshot = await player.snapshot()
        let firstBatch = seedSnapshot.queue.map(\.id)
        let tail = try XCTUnwrap(firstBatch.last)
        XCTAssertEqual(seedSnapshot.current?.id, "seed")
        XCTAssertEqual(seedSnapshot.state, .playing)
        XCTAssertEqual(firstBatch.first, "seed")
        XCTAssertEqual(firstBatch.count, 5)

        await repository.setMatches(firstBatch + ["e", "f", "g"], for: tail)
        try await player.shuffle(true)
        try await player.reorder(["seed", tail] + firstBatch.dropFirst().dropLast())
        try await player.select(tail)
        try await player.shuffle(false)

        let appended = try await waitForQueue(on: player, count: 8)
        XCTAssertEqual(Array(appended.queue.prefix(5)).map(\.id), firstBatch)
        XCTAssertEqual(Set(appended.queue.suffix(3).map(\.id)), ["e", "f", "g"])
        XCTAssertEqual(appended.current?.id, tail)
        let queries = await repository.queries
        XCTAssertEqual(queries, [
            .init(seed: "seed", excluded: [], limit: 80),
            .init(seed: tail, excluded: firstBatch, limit: 80)
        ])
        try await player.shuffle(true)
        try await player.shuffle(false)
        let unshuffled = await player.snapshot()
        XCTAssertEqual(unshuffled.queue, appended.queue)
        try await player.shutdown()
    }

    func testLateRefillCannotAppendAfterStationReplacementAnalysisDisablementOrDeletion() async throws {
        enum Change: CaseIterable { case station, ordinaryQueue, analysis, deletion }
        for change in Change.allCases {
            let repository = MoodRadioTestRepository()
            let player = makePlayer(repository)
            try await player.start()
            await repository.holdNextRefill(returning: ["obsolete"])
            try await player.startMoodRadio(seedID: "seed")
            try await repository.waitForRefill()
            let updates = await player.updates()
            let appended = expectation(description: "A stale result must never publish the deleted or superseded track")
            appended.isInverted = true
            let observer = Task {
                for await snapshot in updates where snapshot.queue.contains(where: { $0.id == "obsolete" }) {
                    appended.fulfill()
                }
            }

            switch change {
            case .station: try await player.startMoodRadio(seedID: "other")
            case .ordinaryQueue: try await player.playTracks(["other"], start: "other")
            case .analysis: await player.analysisChanged(false)
            case .deletion: try await player.removeDeletedTracks(["obsolete"])
            }
            await repository.releaseRefill()
            if change == .deletion {
                try await repository.waitForQueryCount(3)
            }
            await fulfillment(of: [appended], timeout: 0.1)
            observer.cancel()
            let snapshot = await player.snapshot()
            XCTAssertEqual(snapshot.queue.map(\.id), change == .station || change == .ordinaryQueue ? ["other"] : ["seed"])
            XCTAssertEqual(snapshot.moodRadioActive, change == .station || change == .deletion)
            XCTAssertFalse(snapshot.queue.contains { $0.id == "obsolete" })
            let queries = await repository.queries
            XCTAssertEqual(queries[1], .init(seed: "seed", excluded: ["seed"], limit: 80))
            try await player.shutdown()
        }
    }

    func testNativeAudioKeepsRenderingTheSeedAndPlaysARefilledTrack() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let folder = try await NativeLibraryFiles().select(directory)
        let seedURL = directory.appendingPathComponent("seed.wav")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        do {
            let file = try AVAudioFile(forWriting: seedURL, settings: format.settings,
                                       commonFormat: .pcmFormatFloat32, interleaved: false)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000))
            buffer.frameLength = 48_000
            for _ in 0..<8 { try file.write(from: buffer) }
        }
        for id in ["a", "b", "c", "e", "f", "g"] {
            try FileManager.default.linkItem(at: seedURL, to: directory.appendingPathComponent("\(id).wav"))
        }
        let repository = MoodRadioTestRepository(folder: folder)
        await repository.setMatches(["a", "b", "c"], for: "seed")
        for seed in ["a", "b", "c"] { await repository.setMatches(["e", "f", "g"], for: seed) }
        let audio = SFBAudioOutput(artworkDirectory: directory)
        let player = PlaybackService(repository: repository, audio: audio, power: SettingsPower(), notifier: SettingsNotifier())
        addTeardownBlock { try await player.shutdown() }
        try await player.start()
        try await player.volume(0)
        try await player.playTracks(["seed"], start: "seed")
        try await player.seek(3)
        try await player.startMoodRadio(seedID: "seed")
        let active = await player.snapshot()
        XCTAssertTrue(active.moodRadioActive)
        XCTAssertGreaterThanOrEqual(active.position, 3)
        XCTAssertEqual(active.state, .playing)
        try await player.next()
        let refilled = try await waitForQueue(on: player, count: 7)
        let firstGeneratedSuccessor = try XCTUnwrap(refilled.queue.dropFirst(4).first)
        try await player.select(refilled.queue[3].id)
        try await player.seek(7.6)
        for _ in 0..<100 {
            let snapshot = await player.snapshot()
            if snapshot.current?.id == firstGeneratedSuccessor.id, snapshot.position > 0 { return }
            try await Task.sleep(for: .milliseconds(30))
        }
        XCTFail("Native output did not advance to and render the first refilled track")
    }

    private func makePlayer(_ repository: MoodRadioTestRepository) -> PlaybackService {
        PlaybackService(repository: repository, audio: SettingsAudio(), power: SettingsPower(), notifier: SettingsNotifier())
    }

    private func candidate(_ id: String, album: String? = nil, artist: String? = nil) -> Track {
        Track(id: id, albumID: album, artists: artist.map { [.init(id: $0, name: $0)] } ?? [])
    }

    private func waitForQueue(on player: PlaybackService, count: Int) async throws -> PlaybackSnapshot {
        for _ in 0..<100 {
            let snapshot = await player.snapshot()
            if snapshot.queue.count == count { return snapshot }
            try await Task.sleep(for: .milliseconds(10))
        }
        return try XCTUnwrap(nil, "Radio queue did not reach \(count) tracks")
    }
}

private actor MoodRadioTestRepository: PlaybackRepository {
    struct Query: Equatable {
        let seed: String
        let excluded: [String]
        let limit: Int
    }

    private let folder: AccessibleFolder
    private let tracks: [Track]
    private var saved = SavedPlayback()
    private var matches: [String: [String]] = [:]
    private(set) var queries: [Query] = []
    private var heldMatches: [String]?
    private var pendingRefill: CheckedContinuation<Void, Never>?

    init(folder: AccessibleFolder = AccessibleFolder(id: "fixture", path: "/Music", bookmark: Data())) {
        self.folder = folder
        tracks = ["seed", "other", "obsolete", "a", "b", "c", "d", "e", "f", "g"].map {
            Track(id: $0, path: "\(folder.path)/\($0).wav", title: $0, duration: 100)
        }
    }

    func setMatches(_ ids: [String], for seed: String) { matches[seed] = ids }
    func holdNextRefill(returning ids: [String]) { heldMatches = ids }
    func releaseRefill() {
        pendingRefill?.resume()
        pendingRefill = nil
    }

    func waitForRefill() async throws {
        for _ in 0..<100 {
            if pendingRefill != nil { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw PlaybackError.emptyQueue
    }

    func waitForQueryCount(_ count: Int) async throws {
        for _ in 0..<100 {
            if queries.count >= count { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw PlaybackError.emptyQueue
    }

    func similarTracks(seedID: String, excluding ids: [String], limit: Int) async -> [Track] {
        queries.append(Query(seed: seedID, excluded: ids, limit: limit))
        if !ids.isEmpty, let heldMatches {
            self.heldMatches = nil
            await withCheckedContinuation { pendingRefill = $0 }
            return playbackTracks(ids: heldMatches)
        }
        let excluded = Set(ids + [seedID])
        return playbackTracks(ids: Array((matches[seedID] ?? []).filter { !excluded.contains($0) }.prefix(limit)))
    }

    func playbackTracks(offset: Int, limit: Int) -> [Track] { Array(tracks.dropFirst(offset).prefix(limit)) }
    func samplePlaybackTracks(limit: Int) -> [Track] { Array(tracks.prefix(limit)) }
    func recentlyAddedTracks(limit: Int) -> [Track] { [] }
    func albumTracks(id: String, offset: Int, limit: Int?) -> [Track] { [] }
    func playbackTracks(ids: [String]) -> [Track] { ids.compactMap { id in tracks.first { $0.id == id } } }
    func accessibleFolder(for path: String) -> AccessibleFolder? { folder }
    func loadPlayback() -> SavedPlayback { saved }
    func savePlayback(_ state: SavedPlayback) { saved = state }
    func analysisEnabled() -> Bool { true }
    func gainMetrics(trackID: String, albumID: String?) -> GainMetrics? { nil }
}
