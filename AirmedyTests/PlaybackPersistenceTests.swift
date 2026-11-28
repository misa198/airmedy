import XCTest
@testable import Airmedy

actor SettingsAudio: PlaybackAudio {
    private(set) var gain = 0.0
    private(set) var loadedPath: String?
    private(set) var enqueuedPath: String?
    private var rejectEnqueue = false
    func prepare() throws {}
    func supportsStereoWidth() -> Bool { true }
    func load(path: String, folder: AccessibleFolder) throws { loadedPath = path }
    func enqueue(path: String, folder: AccessibleFolder) throws {
        if rejectEnqueue { throw PlaybackError.audioUnavailable }
        enqueuedPath = path
    }
    func rejectEnqueues() { rejectEnqueue = true }
    func clearEnqueued() { enqueuedPath = nil }
    func setCrossfade(_ seconds: Double) {}
    func beginCrossfade(duration: Double, nextGainDB: Double) throws {}
    func startPreloaded(nextGainDB: Double) throws {}
    func finishCrossfade() {}
    func applyEQ(profile: EQProfile, enabled: Bool, preamp: Double, width: Double) {}
    func preampGain(_ db: Double) { gain = db }
    func play() throws {}
    func pause() throws {}
    func stop() { loadedPath = nil; enqueuedPath = nil }
    func seek(_ seconds: Double) throws {}
    func volume(_ value: Double, muted: Bool) {}
    func position() -> Double { 0 }
    func events() -> AsyncStream<PlaybackEvent> { AsyncStream { $0.finish() } }
    func nowPlaying(track: Track?, state: PlaybackState, position: Double, revision: UInt64) {}
    func close() {}
}

actor SettingsPower: PlaybackPower {
    func setActive(_ active: Bool) {}
}

actor SettingsNotifier: TrackTransitionNotifier {
    func notify(_ track: Track) {}
}

final class PlaybackPersistenceTests: XCTestCase {
    func testManualQueueBoundariesRespectRepeatAndPreviousRestartRule() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let store = SQLiteStore()
        try await store.open(url: directory.appendingPathComponent("storage.sqlite"))
        try await store.addFolder(AccessibleFolder(id: "fixture", path: "/Music", bookmark: Data()), replacing: [])
        let ids = ["a", "b"]
        for id in ids {
            let track = Track(id: id, path: "/Music/\(id).flac", title: id, sortTitle: id, duration: 100)
            try await store.persist(TrackImport(track: track, album: Album(), artists: [], albumArtists: [],
                                                genres: [], composers: [], lyrics: ""))
        }

        for mode in [RepeatMode.off, .all, .one] {
            for forward in [true, false] {
                for position in [2.0, 3.0, 10.0] {
                    let current = forward ? "b" : "a"
                    try await store.savePlayback(SavedPlayback(original: ids, order: ids, currentID: current,
                                                               position: position, repeatMode: mode))
                    let audio = SettingsAudio()
                    let playback = PlaybackService(repository: store, audio: audio,
                                                   power: SettingsPower(), notifier: SettingsNotifier())
                    try await playback.start()
                    try await playback.play()
                    if forward { try await playback.next() } else { try await playback.previous() }

                    let wraps = mode == .all && (forward || position <= 3)
                    let stops = mode == .off && (forward || position <= 3)
                    let expected = wraps ? (forward ? "a" : "b") : current
                    let snapshot = await playback.snapshot()
                    let saved = try await store.loadPlayback()
                    let loadedPath = await audio.loadedPath
                    XCTAssertEqual(snapshot.current?.id, expected)
                    XCTAssertEqual(snapshot.state, stops ? .stopped : .playing)
                    XCTAssertEqual(snapshot.position, 0)
                    XCTAssertEqual(snapshot.queue.map(\.id), ids)
                    XCTAssertEqual(saved.currentID, expected)
                    XCTAssertEqual(saved.position, 0)
                    if stops {
                        XCTAssertNil(loadedPath)
                        try await playback.play()
                        let resumed = await playback.snapshot()
                        let resumedPath = await audio.loadedPath
                        XCTAssertEqual(resumed.current?.id, current)
                        XCTAssertEqual(resumed.state, .playing)
                        XCTAssertEqual(resumed.position, 0)
                        XCTAssertEqual(resumedPath, "/Music/\(current).flac")
                    } else {
                        XCTAssertEqual(loadedPath, "/Music/\(expected).flac")
                    }
                    try await playback.shutdown()
                }
            }
        }
        await store.close()
    }

    func testCreatedEQProfileBecomesActiveAndPersists() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let store = SQLiteStore()
        try await store.open(url: directory.appendingPathComponent("storage.sqlite"))
        let playback = PlaybackService(repository: store, audio: SettingsAudio(), power: SettingsPower(), notifier: SettingsNotifier())
        try await playback.start()
        try await playback.setEQEnabled(false)

        do {
            try await playback.createEQ("  ")
            XCTFail("Empty profile name should be rejected")
        } catch {
            let unchanged = await playback.snapshot()
            XCTAssertEqual(unchanged.activeEQ, "flat")
        }

        try await playback.createEQ("  My Profile  ")
        let snapshot = await playback.snapshot()
        let profile = try XCTUnwrap(snapshot.profiles.last)
        XCTAssertEqual(profile.name, "My Profile")
        XCTAssertFalse(profile.builtIn)
        XCTAssertEqual(snapshot.activeEQ, profile.id)
        XCTAssertTrue(snapshot.eqEnabled)
        let saved = try await store.loadPlayback()
        XCTAssertEqual(saved.activeEQ, profile.id)
        XCTAssertTrue(saved.eqEnabled)
        XCTAssertEqual(saved.customEQ.last?.id, profile.id)

        try await playback.shutdown()
        await store.close()
    }

    func testVolumeStepClampsAndUnmutes() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let store = SQLiteStore()
        try await store.open(url: directory.appendingPathComponent("storage.sqlite"))
        let playback = PlaybackService(repository: store, audio: SettingsAudio(), power: SettingsPower(), notifier: SettingsNotifier())
        try await playback.start()

        try await playback.volume(0.98)
        try await playback.mute(true)
        try await playback.stepVolume(up: true)
        var snapshot = await playback.snapshot()
        XCTAssertEqual(snapshot.volume, 1)
        XCTAssertFalse(snapshot.muted)

        try await playback.volume(0.5)
        try await playback.stepVolume(up: false)
        snapshot = await playback.snapshot()
        XCTAssertEqual(snapshot.volume, 0.45, accuracy: 0.0001)

        try await playback.volume(0.02)
        try await playback.stepVolume(up: false)
        snapshot = await playback.snapshot()
        XCTAssertEqual(snapshot.volume, 0)

        // No current track: seek shortcuts are no-ops rather than errors.
        try await playback.fastForward()
        try await playback.rewind()
    }

    func testNativePlaybackStateSurvivesReopen() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("storage.sqlite")
        let store = SQLiteStore()
        try await store.open(url: url)
        var state = try await store.loadPlayback()
        XCTAssertEqual(state.maxQueueSize, 1000)
        XCTAssertEqual(state.repeatMode, .off)
        state.original = ["a", "b"]
        state.order = ["b", "a"]
        state.currentID = "b"
        state.position = 42.5
        state.shuffle = true
        state.repeatMode = .all
        state.crossfadeSeconds = 4
        try await store.savePlayback(state)
        await store.close()

        try await store.open(url: url)
        let restored = try await store.loadPlayback()
        XCTAssertEqual(restored.order, ["b", "a"])
        XCTAssertEqual(restored.currentID, "b")
        XCTAssertEqual(restored.position, 42.5)
        XCTAssertTrue(restored.shuffle)
        XCTAssertEqual(restored.repeatMode, .all)
        XCTAssertEqual(restored.crossfadeSeconds, 4)
        await store.close()
    }

    func testAnalysisToggleUpdatesPlaybackNowAndAfterReopen() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("storage.sqlite")
        let store = SQLiteStore()
        try await store.open(url: url)
        let audio = SettingsAudio()
        let playback = PlaybackService(repository: store, audio: audio, power: SettingsPower(), notifier: SettingsNotifier())
        let analysis = AnalysisService(repository: store, analyzer: FFmpegAudioAnalyzer(), files: NativeLibraryFiles(),
                                       onEnabledChanged: { await playback.analysisChanged($0) })
        try await analysis.start()
        try await playback.start()
        var snapshot = await playback.snapshot()
        XCTAssertFalse(snapshot.analysisEnabled)

        try await analysis.setEnabled(true)
        snapshot = await playback.snapshot()
        XCTAssertTrue(snapshot.analysisEnabled)
        try await playback.setNormalizationEnabled(true)
        snapshot = await playback.snapshot()
        XCTAssertTrue(snapshot.normalizationEnabled)

        try await analysis.setEnabled(false)
        let disabled = await playback.snapshot()
        XCTAssertFalse(disabled.analysisEnabled)
        XCTAssertFalse(disabled.normalizationEnabled)
        let gain = await audio.gain
        XCTAssertEqual(gain, 0)
        var saved = try await store.loadPlayback()
        XCTAssertFalse(saved.normalizationEnabled)

        try await analysis.setEnabled(true)
        snapshot = await playback.snapshot()
        XCTAssertFalse(snapshot.normalizationEnabled)
        try await playback.shutdown()
        await analysis.shutdown()
        await store.close()
        try await store.open(url: url)
        saved = try await store.loadPlayback()
        XCTAssertFalse(saved.normalizationEnabled)
        await store.close()
    }

    func testQueueMoveKeepsCurrentAndPersistsOrderAndNextTrack() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let store = SQLiteStore()
        try await store.open(url: directory.appendingPathComponent("storage.sqlite"))
        try await store.addFolder(AccessibleFolder(id: "fixture", path: "/Music", bookmark: Data()), replacing: [])
        let ids = ["a", "b", "c", "d"]
        for id in ids {
            let track = Track(id: id, path: "/Music/\(id).flac", title: id, sortTitle: id)
            try await store.persist(TrackImport(track: track, album: Album(), artists: [], albumArtists: [],
                                                genres: [], composers: [], lyrics: ""))
        }
        try await store.savePlayback(SavedPlayback(original: ids, order: ids, currentID: "a"))
        let audio = SettingsAudio()
        let playback = PlaybackService(repository: store, audio: audio, power: SettingsPower(), notifier: SettingsNotifier())
        try await playback.start()

        try await playback.move("d", before: "b")
        var nextPath = await audio.enqueuedPath
        XCTAssertEqual(nextPath, "/Music/d.flac")
        try await playback.move("b", before: nil)
        try await playback.move("d", before: "removed")
        try await playback.move("removed", before: "a")

        let snapshot = await playback.snapshot()
        let saved = try await store.loadPlayback()
        nextPath = await audio.enqueuedPath
        XCTAssertEqual(snapshot.queue.map(\.id), ["a", "d", "c", "b"])
        XCTAssertEqual(snapshot.current?.id, "a")
        XCTAssertEqual(snapshot.state, .paused)
        XCTAssertEqual(nextPath, "/Music/d.flac")
        XCTAssertEqual(saved.order, ["a", "d", "c", "b"])
        XCTAssertEqual(saved.original, saved.order)
        XCTAssertEqual(saved.currentID, "a")

        await audio.rejectEnqueues()
        do {
            try await playback.move("b", before: "d")
            XCTFail("The preload failure must reach the caller")
        } catch PlaybackError.audioUnavailable {}
        let afterFailure = await playback.snapshot()
        let savedAfterFailure = try await store.loadPlayback()
        XCTAssertEqual(afterFailure.queue.map(\.id), ["a", "b", "d", "c"])
        XCTAssertEqual(savedAfterFailure.order, ["a", "b", "d", "c"])
        try await playback.shutdown()
        await store.close()
    }

    func testPlayNextSelectionPublishesAndPersistsTheWholeBatch() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let store = SQLiteStore()
        try await store.open(url: directory.appendingPathComponent("storage.sqlite"))
        try await store.addFolder(AccessibleFolder(id: "fixture", path: "/Music", bookmark: Data()), replacing: [])
        for id in ["a", "b", "c", "d"] {
            let track = Track(id: id, path: "/Music/\(id).flac", title: id, sortTitle: id)
            try await store.persist(TrackImport(track: track, album: Album(), artists: [], albumArtists: [],
                                                genres: [], composers: [], lyrics: ""))
        }
        let audio = SettingsAudio()
        try await store.savePlayback(SavedPlayback(original: ["a", "b", "c"], order: ["a", "b", "c"], currentID: "a"))
        let playback = PlaybackService(repository: store, audio: audio, power: SettingsPower(), notifier: SettingsNotifier())
        try await playback.start()
        var updates = await playback.updates().makeAsyncIterator()
        _ = await updates.next()

        do {
            try await playback.enqueueTracks(["c", "missing"], next: true)
            XCTFail("Missing tracks must reject the batch")
        } catch PlaybackError.missingTrack {}
        try await playback.enqueueTracks(["c", "a", "d"], next: true)

        let updated = await updates.next()
        let saved = try await store.loadPlayback()
        let preloaded = await audio.enqueuedPath
        XCTAssertEqual(updated?.queue.map(\.id), ["a", "c", "d", "b"])
        XCTAssertEqual(updated?.current?.id, "a")
        XCTAssertEqual(saved.order, ["a", "c", "d", "b"])
        XCTAssertEqual(preloaded, "/Music/c.flac")
        try await playback.shutdown()
        await store.close()
    }

    func testFavoriteSyncPatchesQueueWithoutReordering() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let store = SQLiteStore()
        try await store.open(url: directory.appendingPathComponent("storage.sqlite"))
        var ids: [String] = []
        for name in ["b", "a"] {
            var metadata = MetadataRead(track: Track(), album: Album())
            metadata.track.path = "/Music/\(name).mp3"
            metadata.track.title = name
            let value = try LibraryPolicy.build(metadata, settings: LibrarySettings(), identity: MD5LibraryIdentity().id)
            try await store.persist(value)
            ids.append(value.track.id)
        }
        var saved = try await store.loadPlayback()
        saved.original = ids
        saved.order = ids
        saved.currentID = ids[0]
        try await store.savePlayback(saved)
        let playback = PlaybackService(repository: store, audio: SettingsAudio(), power: SettingsPower(), notifier: SettingsNotifier())
        try await playback.start()
        let before = await playback.snapshot()

        let favorite = try await store.updateFavorite(id: ids[0], setTo: nil)
        XCTAssertTrue(favorite)
        await playback.syncFavorite(FavoriteChange(trackID: ids[0], isFavorite: favorite))
        let after = await playback.snapshot()
        XCTAssertEqual(after.current?.isFavorite, true)
        XCTAssertEqual(after.queue.map(\.id), before.queue.map(\.id))
        XCTAssertEqual(after.queue.map(\.isFavorite), [true, false])
        XCTAssertEqual(after.state, before.state)
        XCTAssertEqual(after.position, before.position)

        // Restored queues read the persisted flag.
        try await playback.shutdown()
        let restored = PlaybackService(repository: store, audio: SettingsAudio(), power: SettingsPower(), notifier: SettingsNotifier())
        try await restored.start()
        let restoredSnapshot = await restored.snapshot()
        XCTAssertEqual(restoredSnapshot.current?.isFavorite, true)
        try await restored.shutdown()
        await store.close()
    }
}
