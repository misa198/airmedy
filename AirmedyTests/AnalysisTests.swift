import XCTest
@testable import Airmedy

private actor AnalysisTestFiles: LibraryFiles {
    func select(_ url: URL) throws -> AccessibleFolder { AccessibleFolder(id: "f", path: url.path, bookmark: Data([1])) }
    func scan(_ folder: AccessibleFolder) throws -> FolderScan { FolderScan(files: [], imageDirectories: []) }
    func audioFile(at path: String, in folder: AccessibleFolder) throws -> ScanFile {
        throw LibraryError.invalidMetadata
    }
    func withAccess<T: Sendable>(_ folder: AccessibleFolder, operation: @Sendable () async throws -> T) async throws -> T { try await operation() }
    func refreshedBookmark(_ folder: AccessibleFolder) throws -> Data? { nil }
    func artistImage(directory: String) throws -> Data? { nil }
}

private actor BlockingAnalysisAnalyzer: AudioAnalyzer {
    var started = false
    var cancelled = false
    func analyze(path: String, components: AnalysisComponents) async throws -> TrackFeatures {
        started = true
        do { try await Task.sleep(for: .seconds(120)) }
        catch is CancellationError { cancelled = true; throw CancellationError() }
        return TrackFeatures()
    }
}

final class AnalysisTests: XCTestCase {
    private func database() async throws -> (SQLiteStore, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("analysis.sqlite")
        let store = SQLiteStore()
        try await store.open(url: url)
        return (store, url)
    }

    func testComponentPersistenceFailureRetryAndChangedFile() async throws {
        let (store, url) = try await database()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try await store.addFolder(AccessibleFolder(id: "f", path: "/Music", bookmark: Data([1])), replacing: [])
        var metadata = MetadataRead(track: Track(), album: Album())
        metadata.track.path = "/Music/one.wav"
        metadata.track.title = "One"
        metadata.track.fileSize = 100
        metadata.track.mtime = 1
        let imported = try LibraryPolicy.build(metadata, settings: LibrarySettings(), identity: MD5LibraryIdentity().id)
        try await store.persist(imported)
        let id = imported.track.id
        var track = try await store.analysisTrack(id: id)
        XCTAssertEqual(track?.pending, .all)
        let initial = try await store.analysisSettings()
        XCTAssertEqual(initial.generation, 0)
        var features = TrackFeatures()
        features.loudnessLUFS = -14
        let savedFFmpeg = try await store.saveFeatures(id: id, stamp: (100, 1), features: features, components: .ffmpeg)
        XCTAssertTrue(savedFFmpeg)
        let afterFFmpeg = try await store.analysisSettings()
        XCTAssertEqual(afterFFmpeg.generation, 1)
        track = try await store.analysisTrack(id: id)
        XCTAssertEqual(track?.pending, .aubio)
        try await store.failAnalysis(id: id, stamp: (100, 1), components: .aubio)
        let failed = try await store.analysisProgress(done: 1, active: true)
        XCTAssertEqual(failed.failed, 1)
        let retried = try await store.retryAnalysis()
        XCTAssertEqual(retried, [id])
        track = try await store.analysisTrack(id: id)
        XCTAssertEqual(track?.pending, .aubio)
        let savedAubio = try await store.saveFeatures(id: id, stamp: (100, 1), features: features, components: .aubio)
        XCTAssertTrue(savedAubio)
        let complete = try await store.analysisProgress(done: 2, active: true)
        XCTAssertEqual(complete.libraryDone, 1)
        let generation = try await store.analysisSettings().generation
        try await store.markAnalysisChanged()
        let staleMood = try await store.saveMood([(id, 0.5, 0.5, 0.5)], version: 2, generation: generation)
        XCTAssertFalse(staleMood)
        metadata.track.fileSize = 101
        try await store.persist(LibraryPolicy.build(metadata, settings: LibrarySettings(), identity: MD5LibraryIdentity().id))
        track = try await store.analysisTrack(id: id)
        XCTAssertEqual(track?.pending, .all)
        let staleSaved = try await store.saveFeatures(id: id, stamp: (100, 1), features: features, components: .all)
        XCTAssertFalse(staleSaved)
        let raw = try await store.rawFeatures()
        XCTAssertTrue(raw.isEmpty)
        try await store.markAnalysisChanged()
        let changed = try await store.analysisSettings()
        XCTAssertNotEqual(changed.generation, changed.percentileGeneration)
        await store.close()
    }

    func testMoodPercentilesAndFormulas() {
        let low = TrackFeatures(rms: -40, crest: 12, spectralCentroid: 100, spectralFlux: 0.1, tempo: 60, onsetVariance: 5)
        let high = TrackFeatures(rms: -5, crest: 2, spectralCentroid: 5000, spectralFlux: 5, tempo: 115, onsetVariance: 0.1)
        let percentiles = AnalysisMood.percentiles([low, high])
        XCTAssertEqual(percentiles["rms"]?.p50, -22.5)
        XCTAssertEqual(AnalysisMood.normalize(7, nil), 0.5)
        let a = AnalysisMood.derive(low, percentiles)
        let b = AnalysisMood.derive(high, percentiles)
        XCTAssertGreaterThan(b.0, a.0)
        XCTAssertGreaterThan(b.1, a.1)
        XCTAssertGreaterThan(b.2, a.2)
    }

    func testDisablingCancelsInflightAndLeavesTrackPending() async throws {
        let (store, url) = try await database()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try await store.addFolder(AccessibleFolder(id: "f", path: "/Music", bookmark: Data([1])), replacing: [])
        var metadata = MetadataRead(track: Track(), album: Album())
        metadata.track.path = "/Music/one.wav"
        let imported = try LibraryPolicy.build(metadata, settings: LibrarySettings(), identity: MD5LibraryIdentity().id)
        try await store.persist(imported)
        let analyzer = BlockingAnalysisAnalyzer()
        let service = AnalysisService(repository: store, analyzer: analyzer, files: AnalysisTestFiles())
        try await service.start()
        try await service.setEnabled(true)
        var started = false
        for _ in 0..<100 {
            if await analyzer.started { started = true; break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(started)
        try await service.setEnabled(false)
        let cancelled = await analyzer.cancelled
        XCTAssertTrue(cancelled)
        let track = try await store.analysisTrack(id: imported.track.id)
        XCTAssertEqual(track?.pending, .all)
        await service.shutdown()
        await store.close()
    }

    func testNativeAnalyzerReadsSupportedFormats() async throws {
        let bundle = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "LibraryFixtures", withExtension: "bundle"))
        for name in ["sample.wav", "sample.mp3", "sample.flac", "sample.m4a", "sample.ogg", "sample.opus"] {
            let url = bundle.appendingPathComponent(name)
            let result = try await FFmpegAudioAnalyzer().analyze(path: url.path, components: .all)
            XCTAssertTrue(result.loudnessLUFS.isFinite, name)
            XCTAssertTrue(result.spectralCentroid.isFinite, name)
            XCTAssertTrue(result.tempo.isFinite, name)
        }
    }

    func testNativeAnalyzerRunsOnlyRequestedComponentAndReportsMissingFile() async throws {
        let bundle = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "LibraryFixtures", withExtension: "bundle"))
        let path = bundle.appendingPathComponent("sample.wav").path
        let ffmpeg = try await FFmpegAudioAnalyzer().analyze(path: path, components: .ffmpeg)
        XCTAssertEqual(ffmpeg.tempo, 0)
        XCTAssertEqual(ffmpeg.onsetVariance, 0)
        let aubio = try await FFmpegAudioAnalyzer().analyze(path: path, components: .aubio)
        XCTAssertEqual(aubio.loudnessLUFS, 0)
        XCTAssertEqual(aubio.spectralCentroid, 0)
        do {
            _ = try await FFmpegAudioAnalyzer().analyze(path: path + ".missing", components: .all)
            XCTFail("Missing file must fail")
        } catch is CancellationError { XCTFail("Missing file is not cancellation") }
        catch {}
    }
}
