import SwiftUI
import XCTest
@testable import Airmedy

private actor TestLibraryFiles: LibraryFiles {
    var scans: [String: FolderScan] = [:]
    var failures = Set<String>()
    var scansPerformed = 0
    var selecting = false
    var delaySelection = false
    func delaySelectionForTest() { delaySelection = true }
    func set(_ root: String, files: [ScanFile]) { scans[root] = FolderScan(files: files, imageDirectories: []) }
    func fail(_ root: String) { failures.insert(root) }
    func select(_ url: URL) async throws -> AccessibleFolder {
        selecting = true
        defer { selecting = false }
        if delaySelection { try await Task.sleep(for: .milliseconds(30)) }
        return AccessibleFolder(id: UUID().uuidString, path: url.path, bookmark: Data(UUID().uuidString.utf8))
    }
    func scan(_ folder: AccessibleFolder) throws -> FolderScan {
        scansPerformed += 1
        if failures.contains(folder.path) { throw LibraryError.unavailableFolder }
        return scans[folder.path] ?? FolderScan(files: [], imageDirectories: [])
    }
    func audioFile(at path: String, in folder: AccessibleFolder) throws -> ScanFile {
        throw LibraryError.invalidMetadata
    }
    func withAccess<T: Sendable>(_ folder: AccessibleFolder, operation: @Sendable () async throws -> T) async throws -> T { try await operation() }
    func refreshedBookmark(_ folder: AccessibleFolder) -> Data? { nil }
    func artistImage(directory: String) -> Data? { nil }
}

private actor TestExtractor: MetadataExtractor {
    var calls = 0
    var active = 0
    var maximum = 0
    var blocked = false
    var failing = Set<String>()
    func setBlocked(_ value: Bool) { blocked = value }
    func fail(_ path: String) { failing.insert(path) }
    func extract(_ file: ScanFile) async throws -> MetadataRead {
        calls += 1
        active += 1
        maximum = max(maximum, active)
        defer { active -= 1 }
        if blocked { try await Task.sleep(for: .seconds(120)) }
        if failing.contains(file.path) { throw CocoaError(.fileReadCorruptFile) }
        var track = Track()
        track.path = file.path
        track.title = "Song"
        track.rawArtistNames = "Artist A|Artist B"
        track.fileSize = file.size
        track.mtime = file.mtime
        return MetadataRead(track: track, album: Album())
    }
}

private actor TestArtwork: ArtworkCache {
    func save(_ data: Data) -> String { "art.jpg" }
    func artwork(for key: String, size: ArtworkSize) -> Data? { nil }
    func cleanup(activeKeys: @Sendable () async throws -> Set<String>) {}
}

private actor TestLibraryClock: LibraryClock {
    private var waiters: [(UUID, Duration, CheckedContinuation<Void, Error>)] = []
    func sleep(for duration: Duration) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if Task.isCancelled { continuation.resume(throwing: CancellationError()) }
                else { waiters.append((id, duration, continuation)) }
            }
        } onCancel: { Task { await self.cancel(id) } }
    }
    private func cancel(_ id: UUID) {
        if let index = waiters.firstIndex(where: { $0.0 == id }) {
            waiters.remove(at: index).2.resume(throwing: CancellationError())
        }
    }
    func pending() -> [Duration] { waiters.map(\.1) }
    func advance() { if !waiters.isEmpty { waiters.removeFirst().2.resume() } }
}

private actor FavoriteRecorder {
    private(set) var changes: [FavoriteChange] = []
    func record(_ change: FavoriteChange) { changes.append(change) }
}

final class LibraryServiceTests: XCTestCase {
    private struct Fixture {
        let store: SQLiteStore
        let files: TestLibraryFiles
        let extractor: TestExtractor
        let clock: TestLibraryClock
        let service: LibraryService
        let playback: PlaybackService?
        let url: URL
    }

    private func fixture(audio: SettingsAudio? = nil,
                         onFavoriteChanged: @escaping @Sendable (FavoriteChange) async -> Void = { _ in }) async throws -> Fixture {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("library.sqlite")
        let store = SQLiteStore()
        try await store.open(url: url)
        let files = TestLibraryFiles()
        let extractor = TestExtractor()
        let clock = TestLibraryClock()
        let playback = audio.map {
            PlaybackService(repository: store, audio: $0, power: SettingsPower(), notifier: SettingsNotifier())
        }
        try await playback?.start()
        let service = LibraryService(repository: store, files: files, extractor: extractor, artwork: TestArtwork(),
                                     identity: MD5LibraryIdentity(), clock: clock, workers: 2,
                                     onTracksDeleted: { try await playback?.removeDeletedTracks($0) },
                                     onFavoriteChanged: onFavoriteChanged)
        try await service.start()
        addTeardownBlock {
            await service.shutdown()
            try await playback?.shutdown()
            await store.close()
            try FileManager.default.removeItem(at: directory)
        }
        return Fixture(store: store, files: files, extractor: extractor, clock: clock, service: service,
                       playback: playback, url: url)
    }

    private func eventually(_ predicate: () async -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<1000 {
            if await predicate() { return }
            try await Task.sleep(for: .milliseconds(1))
        }
        XCTFail("Condition did not become true", file: file, line: line)
    }

    func testHomeOverviewRanksTracksAndHydratesAfterLibrarySync() async throws {
        let f = try await fixture()
        let empty = try await f.service.homeOverview()
        XCTAssertTrue(empty.isEmpty)

        var settings = await f.service.currentSnapshot().settings
        settings.artists = ["|"]
        try await f.service.saveSettings(settings)
        let root = "/Music/Home"
        let path = root + "/first.mp3"
        await f.files.set(root, files: [ScanFile(path: path, size: 1, mtime: 1)])
        try await f.service.addFolder(URL(fileURLWithPath: root))
        await f.service.waitForSync()
        let unplayed = try await f.service.homeOverview()
        XCTAssertFalse(unplayed.isEmpty)
        XCTAssertTrue(unplayed.recentlyPlayed.isEmpty)
        XCTAssertTrue(unplayed.mostListened.isEmpty)
        let imported = try XCTUnwrap(unplayed.leastListened.first)
        XCTAssertEqual(imported.artists.map(\.name), ["Artist A", "Artist B"])

        let db = try SQLiteConnection(url: f.url)
        try db.run("""
            INSERT INTO albums (id,title,sort_title,normalization_key,artwork_key,created_at,updated_at)
            VALUES ('home-album','Home Album','Home Album','home album','cover.jpg','2026-01-01','2026-01-01')
            """)
        try db.run("""
            UPDATE tracks SET play_count=4, album_id='home-album', artwork_key='', updated_at='2026-01-01' WHERE id=?
            """, values: [.text(imported.id)])
        for index in 0..<30 {
            let id = "fixture-\(index)"
            try db.run("""
                INSERT INTO tracks (id,path,title,sort_title,play_count,mtime,created_at,updated_at)
                VALUES (?,?,?,?,?,0,'2026-01-01',?)
                """, values: [.text(id), .text("/Fixture/\(id).mp3"), .text(id), .text(id),
                              .integer(Int64(index + 1)), .text("2026-03-\(String(format: "%02d", 30 - index))")])
        }

        let ranked = try await f.service.homeOverview()
        XCTAssertEqual(ranked.recentlyPlayed.map(\.id), (0..<28).map { "fixture-\($0)" })
        XCTAssertEqual(ranked.mostListened.count, 28)
        XCTAssertEqual(ranked.mostListened.prefix(3).map(\.id), ["fixture-29", "fixture-28", "fixture-27"])
        XCTAssertEqual(ranked.leastListened.count, 28)
        XCTAssertEqual(ranked.leastListened.prefix(5).map(\.id), ["fixture-0", "fixture-1", "fixture-2", imported.id, "fixture-3"])
        let refreshed = try XCTUnwrap(ranked.leastListened.first { $0.id == imported.id })
        XCTAssertEqual(refreshed.albumTitle, "Home Album")
        XCTAssertEqual(refreshed.artworkKey, "cover.jpg")
        XCTAssertEqual(refreshed.artists, imported.artists)

        try await f.service.addFavorites([imported.id, "fixture-0"])
        let afterFavorite = try await f.service.homeOverview()
        XCTAssertEqual(afterFavorite.recentlyPlayed.map(\.id), ranked.recentlyPlayed.map(\.id))
        XCTAssertEqual(afterFavorite.recentlyPlayed.first?.isFavorite, true)
        XCTAssertEqual(afterFavorite.leastListened.first { $0.id == imported.id }?.isFavorite, true)

        try await f.store.incrementPlayCount(trackID: imported.id)
        let afterPlay = try await f.service.homeOverview()
        XCTAssertEqual(afterPlay.recentlyPlayed.first?.id, imported.id)
    }

    @MainActor
    func testSettingsModelWaitsForInitialSnapshot() async throws {
        let fixture = try await fixture()
        let model = LibrarySettingsModel(service: fixture.service)
        XCTAssertFalse(model.isLoaded)

        let observation = Task { await model.observe() }
        defer { observation.cancel() }
        try await eventually { model.isLoaded }
        let settings = await fixture.service.currentSnapshot().settings
        XCTAssertEqual(model.snapshot.settings, settings)
    }

    @MainActor
    func testSettingsModelSaveBlocksWithoutLockingControls() async throws {
        let fixture = try await fixture()
        let model = LibrarySettingsModel(service: fixture.service)
        let observation = Task { await model.observe() }
        defer { observation.cancel() }
        try await eventually { model.isLoaded }

        model.binding(\.interval).wrappedValue = "manual"
        let savingBusy = model.busy, savingLocked = model.locked
        XCTAssertTrue(savingBusy)
        XCTAssertFalse(savingLocked)
        try await eventually { !model.busy && model.snapshot.settings.interval == "manual" }
        let savedLocked = model.locked
        XCTAssertFalse(savedLocked)

        model.sync()
        let syncLocked = model.locked
        XCTAssertTrue(syncLocked)
        await fixture.service.waitForSync()
        try await eventually { !model.busy }
    }

    func testSavingSettingsDoesNotReportBackgroundSync() async throws {
        let f = try await fixture()
        await f.service.sync(background: true)
        await f.service.waitForSync()
        expectTrue(await f.service.currentSnapshot().background)
        var settings = await f.service.currentSnapshot().settings
        settings.interval = "manual"
        try await f.service.saveSettings(settings)
        let snapshot = await f.service.currentSnapshot()
        XCTAssertFalse(snapshot.background)
        XCTAssertEqual(snapshot.settings.interval, "manual")
    }

    func testAddSkipChangedAndRemovedFilesAndResplitWithoutReextracting() async throws {
        let f = try await fixture()
        let root = "/Music/A"
        await f.files.set(root, files: [ScanFile(path: root + "/one.mp3", size: 1, mtime: 1)])
        try await f.service.addFolder(URL(fileURLWithPath: root))
        await f.service.waitForSync()
        let initial = try await f.store.state()
        expectEqual(initial.count, 1)
        expectEqual(initial.appliedSignature, initial.settings.signature)
        await f.service.sync()
        await f.service.waitForSync()
        let calls = await f.extractor.calls
        await f.service.sync()
        await f.service.waitForSync()
        expectEqual( await f.extractor.calls, calls)
        await f.files.set(root, files: [ScanFile(path: root + "/one.mp3", size: 2, mtime: 2)])
        await f.service.sync()
        await f.service.waitForSync()
        expectEqual( await f.extractor.calls, calls + 1)
        var settings = initial.settings
        settings.artists = ["|"]
        try await f.service.saveSettings(settings)
        expectTrue(await f.service.currentSnapshot().pendingResync)
        await f.service.sync()
        await f.service.waitForSync()
        expectEqual( await f.extractor.calls, calls + 1)
        let db = try SQLiteConnection(url: f.url)
        expectEqual(try db.integers("SELECT count(*) FROM track_artists"), [2])
        expectFalse(await f.service.currentSnapshot().pendingResync)
        await f.files.set(root, files: [])
        await f.service.sync()
        await f.service.waitForSync()
        expectEqual((try await f.store.state()).count, 0)
        expectEqual(try db.integers("SELECT count(*) FROM artists"), [0])
    }

    func testAcceptedAddSurvivesOriginatingTaskCancellation() async throws {
        let f = try await fixture()
        await f.files.delaySelectionForTest()
        await f.files.set("/Music", files: [ScanFile(path: "/Music/one.mp3", size: 1, mtime: 1)])
        let caller = Task { try await f.service.addFolder(URL(fileURLWithPath: "/Music")) }
        try await eventually { await f.files.selecting }
        caller.cancel()
        try await caller.value
        await f.service.waitForSync()
        expectEqual((try await f.store.state()).count, 1)
    }

    func testCommittedLibraryDeletionsUpdatePreloadCurrentTrackAndSavedQueue() async throws {
        let audio = SettingsAudio()
        let f = try await fixture(audio: audio)
        let playback = try XCTUnwrap(f.playback)
        let root = "/Music"
        let files = ["a", "b", "c", "d"].map { ScanFile(path: "\(root)/\($0).mp3", size: 1, mtime: 1) }
        await f.files.set(root, files: files)
        try await f.service.addFolder(URL(fileURLWithPath: root))
        await f.service.waitForSync()
        let idsByPath = Dictionary(uniqueKeysWithValues: try await f.store.playbackTracks(offset: 0, limit: 10)
            .map { ($0.path, $0.id) })
        let ids = try files.map { try XCTUnwrap(idsByPath[$0.path]) }
        try await playback.playTracks(ids, start: ids[0])
        expectEqual(await audio.enqueuedPath, files[1].path)

        await f.files.set(root, files: [files[0], files[2], files[3]])
        await f.service.sync()
        await f.service.waitForSync()
        var snapshot = await playback.snapshot()
        XCTAssertEqual(snapshot.current?.id, ids[0])
        XCTAssertEqual(snapshot.queue.map(\.id), [ids[0], ids[2], ids[3]])
        expectEqual(await audio.enqueuedPath, files[2].path)

        let db = try SQLiteConnection(url: f.url)
        try db.executeScript("""
            CREATE TABLE playback_write_count (count INTEGER);
            INSERT INTO playback_write_count VALUES (0);
            CREATE TRIGGER count_playback_writes AFTER UPDATE ON playback_state BEGIN
                UPDATE playback_write_count SET count = count + 1;
            END;
            """)
        await f.files.set(root, files: [files[3]])
        await f.service.sync()
        await f.service.waitForSync()
        snapshot = await playback.snapshot()
        XCTAssertEqual(snapshot.state, .playing)
        XCTAssertEqual(snapshot.current?.id, ids[3])
        XCTAssertEqual(snapshot.queue.map(\.id), [ids[3]])
        expectEqual(await audio.loadedPath, files[3].path)
        let saved = try await f.store.loadPlayback()
        XCTAssertEqual(saved.original, [ids[3]])
        XCTAssertEqual(saved.order, [ids[3]])
        XCTAssertEqual(saved.currentID, ids[3])
        XCTAssertEqual(try db.integers("SELECT count FROM playback_write_count"), [1])

        let library = try await f.store.state()
        let folder = try XCTUnwrap(library.folders.first?.folder)
        try await f.service.removeFolder(folder)
        snapshot = await playback.snapshot()
        XCTAssertEqual(snapshot.state, .stopped)
        XCTAssertNil(snapshot.current)
        XCTAssertTrue(snapshot.queue.isEmpty)
        expectEqual(await audio.loadedPath, nil)
        let empty = try await f.store.loadPlayback()
        XCTAssertTrue(empty.original.isEmpty)
        XCTAssertNil(empty.currentID)
    }

    func testParentReplacesChildWithoutDeletingTracksAndDuplicatesFail() async throws {
        let f = try await fixture()
        let file = ScanFile(path: "/Music/A/one.mp3", size: 1, mtime: 1)
        await f.files.set("/Music/A", files: [file])
        try await f.service.addFolder(URL(fileURLWithPath: "/Music/A"))
        await f.service.waitForSync()
        await f.files.set("/Music", files: [file])
        try await f.service.addFolder(URL(fileURLWithPath: "/Music"))
        await f.service.waitForSync()
        let state = try await f.store.state()
        expectEqual(state.folders.map(\.path), ["/Music"])
        expectEqual(state.count, 1)
        do { try await f.service.addFolder(URL(fileURLWithPath: "/Music/A")); XCTFail("Expected covered root") }
        catch { expectEqual(error as? LibraryError, .coveredFolder) }
        do { try await f.service.addFolder(URL(fileURLWithPath: "/Music")); XCTFail("Expected duplicate root") }
        catch { expectEqual(error as? LibraryError, .duplicateFolder) }
        try await f.service.removeFolder(state.folders[0].folder)
        expectEqual((try await f.store.state()).count, 0)
    }

    func testToggleFavoritePersistsAndNotifiesOnlyFavoriteListeners() async throws {
        let recorder = FavoriteRecorder()
        let f = try await fixture(onFavoriteChanged: { await recorder.record($0) })
        await f.files.set("/Music", files: [ScanFile(path: "/Music/one.mp3", size: 1, mtime: 1)])
        try await f.service.addFolder(URL(fileURLWithPath: "/Music"))
        await f.service.waitForSync()
        // Imports must not be reported as favorite changes.
        expectEqual(await recorder.changes, [])
        let imported = try await f.store.playbackTracks(offset: 0, limit: 10)
        let id = try XCTUnwrap(imported.first?.id)
        let stream = await f.service.favoriteChanges()
        let extractions = await f.extractor.calls

        expectTrue(try await f.service.toggleFavorite(id))
        expectFalse(try await f.service.toggleFavorite(id))
        expectTrue(try await f.service.updateFavorite(id, setTo: true))
        expectTrue(try await f.service.updateFavorite(id, setTo: true))

        let expected = [true, false, true, true].map { FavoriteChange(trackID: id, isFavorite: $0) }
        expectEqual(await recorder.changes, expected)
        var received: [FavoriteChange] = []
        for await change in stream {
            received.append(change)
            if received.count == expected.count { break }
        }
        expectEqual(received, expected)
        expectTrue(try await f.store.playbackTracks(ids: [id]).first?.isFavorite == true)
        expectEqual(await f.extractor.calls, extractions)

        do { _ = try await f.service.toggleFavorite("missing"); XCTFail("Expected missing track") }
        catch { expectEqual(error as? LibraryError, .missingTrack) }
        expectEqual(await recorder.changes.count, expected.count)

        // A rescan of the same file keeps the user-owned favorite flag.
        await f.files.set("/Music", files: [ScanFile(path: "/Music/one.mp3", size: 2, mtime: 2)])
        await f.service.sync()
        await f.service.waitForSync()
        expectTrue(try await f.store.playbackTracks(ids: [id]).first?.isFavorite == true)
    }

    func testRestoreAccessKeepsFolderTrackIdentityAndFavorite() async throws {
        let f = try await fixture()
        await f.files.set("/Music", files: [ScanFile(path: "/Music/one.mp3", size: 1, mtime: 1)])
        try await f.service.addFolder(URL(fileURLWithPath: "/Music"))
        await f.service.waitForSync()
        let original = try await f.store.state()
        let db = try SQLiteConnection(url: f.url)
        try db.executeScript("UPDATE tracks SET is_favorite=1, play_count=8")
        try await f.service.restoreAccess(original.folders[0].folder, url: URL(fileURLWithPath: "/Music"))
        await f.service.waitForSync()
        let restored = try await f.store.state()
        expectEqual(restored.folders[0].id, original.folders[0].id)
        expectFalse(restored.folders[0].bookmark == original.folders[0].bookmark)
        expectEqual(try db.integers("SELECT play_count FROM tracks WHERE is_favorite=1"), [8])
        do {
            try await f.service.restoreAccess(original.folders[0].folder, url: URL(fileURLWithPath: "/Other"))
            XCTFail("Must not silently remap path-derived identities")
        } catch { expectEqual(error as? LibraryError, .unavailableFolder) }
        expectEqual((try await f.store.state()).folders, restored.folders)
    }

    func testInaccessibleFolderDoesNotDeleteTracksOrAdvanceSchemaVersion() async throws {
        let f = try await fixture()
        let root = "/Music"
        await f.files.set(root, files: [ScanFile(path: root + "/one.mp3", size: 1, mtime: 1)])
        try await f.service.addFolder(URL(fileURLWithPath: root))
        await f.service.waitForSync()
        await f.files.fail(root)
        await f.service.sync()
        await f.service.waitForSync()
        let state = try await f.store.state()
        expectEqual(state.count, 1)
        expectEqual(state.metadataVersion, 0)
        expectEqual( await f.service.currentSnapshot().failed, 1)
    }

    func testCancellationSingleRunAndBoundedWorkersDoNotPurgeExistingTracks() async throws {
        let f = try await fixture()
        let root = "/Music"
        await f.files.set(root, files: [ScanFile(path: root + "/existing.mp3", size: 1, mtime: 1)])
        try await f.service.addFolder(URL(fileURLWithPath: root))
        await f.service.waitForSync()
        await f.extractor.setBlocked(true)
        await f.files.set(root, files: (0..<20).map { ScanFile(path: root + "/\($0).mp3", size: 1, mtime: 1) })
        await f.service.sync()
        try await eventually { await f.extractor.active == 2 }
        let scans = await f.files.scansPerformed
        await f.service.sync()
        expectEqual( await f.files.scansPerformed, scans)
        await f.service.cancel()
        await f.service.waitForSync()
        let result = await f.service.currentSnapshot()
        expectEqual(result.phase, .cancelled)
        expectFalse(result.busy)
        expectEqual((try await f.store.state()).count, 1)
        expectEqual( await f.extractor.maximum, 2)
    }

    func testMultiFolderBackfillAndPerFileFailure() async throws {
        let f = try await fixture()
        for root in ["/One", "/Two"] {
            await f.files.set(root, files: [ScanFile(path: root + "/one.mp3", size: 1, mtime: 1)])
            try await f.service.addFolder(URL(fileURLWithPath: root))
            await f.service.waitForSync()
        }
        let calls = await f.extractor.calls
        await f.service.sync()
        await f.service.waitForSync()
        expectEqual( await f.extractor.calls, calls + 2)
        expectEqual((try await f.store.state()).metadataVersion, 1)
        await f.files.set("/One", files: [ScanFile(path: "/One/one.mp3", size: 2, mtime: 2), ScanFile(path: "/One/new.mp3", size: 1, mtime: 1)])
        await f.extractor.fail("/One/one.mp3")
        await f.service.sync()
        await f.service.waitForSync()
        expectEqual((try await f.store.state()).count, 3)
        let tracks = try await f.store.tracks(root: "/One")
        expectEqual(tracks.first(where: { $0.track.path == "/One/one.mp3" })?.track.fileSize, 1)
        expectEqual( await f.service.currentSnapshot().failed, 1)
    }

    func testSchedulerStartupDelayManualLaunchAndIntervalReschedule() async throws {
        let f = try await fixture()
        try await eventually { await f.clock.pending() == [.seconds(5)] }
        expectEqual( await f.files.scansPerformed, 0)
        await f.clock.advance()
        try await eventually { await f.clock.pending() == [.seconds(3600)] }
        var settings = LibrarySettings()
        settings.interval = "manual"
        try await f.service.saveSettings(settings)
        try await eventually { await f.clock.pending().isEmpty }
        settings.interval = "15s"
        try await f.service.saveSettings(settings)
        try await eventually { await f.clock.pending() == [.seconds(15)] }
        await f.clock.advance()
        try await eventually { await f.clock.pending() == [.seconds(15)] }
        settings.interval = "launch"
        try await f.service.saveSettings(settings)
        try await eventually {
            let snapshot = await f.service.currentSnapshot()
            return snapshot.background && snapshot.phase == .complete
        }
        try await eventually { await f.clock.pending().isEmpty }
    }

    private func expectEqual<T: Equatable>(_ actual: T, _ expected: T, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(actual, expected, file: file, line: line)
    }
    private func expectTrue(_ value: Bool, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(value, file: file, line: line)
    }
    private func expectFalse(_ value: Bool, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(value, file: file, line: line)
    }
}

final class NativeLibraryImportTests: XCTestCase {
    func testRealFolderImportPersistsBookmarksAndReconcilesAfterReopen() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let music = directory.appendingPathComponent("Music")
        let artworkDirectory = directory.appendingPathComponent("artwork")
        try FileManager.default.createDirectory(at: music, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixtures = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "LibraryFixtures", withExtension: "bundle"))
        let song = music.appendingPathComponent("one.flac")
        try FileManager.default.copyItem(at: fixtures.appendingPathComponent("sample.flac"), to: song)
        try Data("ignored".utf8).write(to: music.appendingPathComponent("notes.txt"))
        try FileManager.default.copyItem(at: song, to: music.appendingPathComponent(".hidden.flac"))
        let outside = directory.appendingPathComponent("outside.flac")
        try FileManager.default.copyItem(at: song, to: outside)
        try FileManager.default.createSymbolicLink(at: music.appendingPathComponent("escape.flac"), withDestinationURL: outside)
        let files = NativeLibraryFiles()
        let folder = try await files.select(music)
        let scan = try await files.withAccess(folder) { try await files.scan(folder) }
        XCTAssertEqual(scan.files.map(\.path), [song.resolvingSymlinksInPath().path])
        let store = SQLiteStore()
        let database = directory.appendingPathComponent("library.sqlite")
        try await store.open(url: database)
        let service = LibraryService(repository: store, files: files, extractor: TagLibMetadataExtractor(),
                                     artwork: DiskArtworkCache(directory: artworkDirectory), identity: MD5LibraryIdentity(), clock: TestLibraryClock())
        try await service.start()
        try await service.addFolder(music)
        await service.waitForSync()
        let imported = try await store.state()
        XCTAssertEqual(imported.count, 1)
        XCTAssertFalse(imported.folders[0].bookmark.isEmpty)
        let denied = music.appendingPathComponent("Denied")
        try FileManager.default.createDirectory(at: denied, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: denied.path)
        await service.sync()
        await service.waitForSync()
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: denied.path)
        try FileManager.default.removeItem(at: denied)
        let afterDeniedTraversal = try await store.state()
        XCTAssertEqual(afterDeniedTraversal.count, 1)
        let failure = await service.currentSnapshot()
        XCTAssertGreaterThan(failure.failed, 0)
        await service.shutdown()
        await store.close()
        try await store.open(url: database)
        let reopened = try await store.state()
        XCTAssertEqual(reopened.folders, imported.folders)
        let restoredScan = try await files.withAccess(reopened.folders[0]) { try await files.scan(reopened.folders[0]) }
        XCTAssertEqual(restoredScan.files.count, 1)
        try FileManager.default.removeItem(at: song)
        let resumed = LibraryService(repository: store, files: files, extractor: TagLibMetadataExtractor(),
                                     artwork: DiskArtworkCache(directory: artworkDirectory), identity: MD5LibraryIdentity(), clock: TestLibraryClock())
        try await resumed.start()
        await resumed.sync()
        await resumed.waitForSync()
        let reconciled = try await store.state()
        let resumedSnapshot = await resumed.currentSnapshot()
        XCTAssertEqual(resumedSnapshot.failed, 0, "\(resumedSnapshot)")
        XCTAssertEqual(reconciled.count, 0)
        await resumed.shutdown()
        await store.close()
    }
}
