import AVFoundation
import Synchronization
import XCTest
@testable import Airmedy

final class AudioEngineBuildingBlockTests: XCTestCase {
    func testRingWrapsAndPreservesOrder() {
        let ring = PCMRingBuffer(capacity: 8, maxChannels: 1)
        var output = [Float](repeating: 0, count: 8)
        var next: Float = 0
        for _ in 0..<5 {
            var input = (0..<6).map { _ in next += 1; return next }
            let written = input.withUnsafeMutableBufferPointer { buffer -> Int in
                var channel: UnsafeMutablePointer<Float> = buffer.baseAddress!
                return withUnsafePointer(to: &channel) { ring.write($0, channelCount: 1, frames: 6) }
            }
            XCTAssertEqual(written, 6)
            let read = Self.read(ring, into: &output, frames: 6)
            XCTAssertEqual(read, 6)
            XCTAssertEqual(Array(output.prefix(6)), (1...6).map { next - 6 + Float($0) })
        }
    }

    func testRingRefusesOverflowAndDiscardSkipsStaleFrames() {
        let ring = PCMRingBuffer(capacity: 4, maxChannels: 1)
        var input: [Float] = [1, 2, 3, 4, 5, 6]
        let written = input.withUnsafeMutableBufferPointer { buffer -> Int in
            var channel: UnsafeMutablePointer<Float> = buffer.baseAddress!
            return withUnsafePointer(to: &channel) { ring.write($0, channelCount: 1, frames: 6) }
        }
        XCTAssertEqual(written, 4)
        XCTAssertEqual(ring.freeFrames, 0)
        ring.discardAll()
        // Discarded frames free space for the producer before the consumer runs.
        XCTAssertEqual(ring.freeFrames, 4)
        XCTAssertEqual(ring.readIndex, 4)
        var output = [Float](repeating: 0, count: 4)
        XCTAssertEqual(Self.read(ring, into: &output, frames: 4), 0)
    }

    func testTimelineReportsPositionAndEachEndOnce() {
        var timeline = DeckTimeline()
        timeline.begin(token: 1, at: 0, offset: 0, sampleRate: 10)
        timeline.finish(at: 30)
        timeline.begin(token: 2, at: 30, offset: 0, sampleRate: 10)
        XCTAssertEqual(timeline.position(at: 15), 1.5)
        XCTAssertEqual(timeline.takeEnded(at: 29), [])
        XCTAssertEqual(timeline.position(at: 35), 0.5)
        XCTAssertEqual(timeline.takeEnded(at: 35), [1])
        XCTAssertEqual(timeline.takeEnded(at: 40), [])
        XCTAssertFalse(timeline.isDrained(at: 40))
        timeline.finish(at: 50)
        XCTAssertEqual(timeline.takeEnded(at: 50), [2])
        XCTAssertTrue(timeline.isDrained(at: 50))
        XCTAssertEqual(timeline.position(at: 60), 2.0)
    }

    func testTimelineRestartAfterSeekKeepsTrackOffsetAndSkipsFailedEnds() {
        var timeline = DeckTimeline()
        timeline.begin(token: 1, at: 0, offset: 0, sampleRate: 10)
        timeline.removeAll()
        timeline.begin(token: 1, at: 100, offset: 40, sampleRate: 10)
        XCTAssertEqual(timeline.position(at: 110), 5.0)
        timeline.finish(at: 120, failed: true)
        XCTAssertEqual(timeline.takeEnded(at: 120), [])
        XCTAssertTrue(timeline.isDrained(at: 120))
    }

    func testIOBufferSizeClampsToDeviceRange() {
        XCTAssertEqual(AudioEngineGraph.ioFrames(preferred: 2048, range: AudioValueRange(mMinimum: 15, mMaximum: 4096)), 2048)
        XCTAssertEqual(AudioEngineGraph.ioFrames(preferred: 2048, range: AudioValueRange(mMinimum: 15, mMaximum: 1024)), 1024)
        XCTAssertEqual(AudioEngineGraph.ioFrames(preferred: 2048, range: AudioValueRange(mMinimum: 4096, mMaximum: 8192)), 4096)
        XCTAssertEqual(AudioEngineGraph.ioFrames(preferred: 2048, range: AudioValueRange()), 2048)
    }

    func testEqualPowerRampKeepsConstantPowerAndPacksLosslessly() {
        let fadeIn = CrossfadeRamp(generation: 7, kind: .fadeIn, length: 1000)
        let fadeOut = CrossfadeRamp(generation: 8, kind: .fadeOut, length: 1000)
        XCTAssertEqual(CrossfadeRamp(packed: fadeIn.packed), fadeIn)
        XCTAssertEqual(fadeIn.gain(elapsed: 0), 0)
        XCTAssertEqual(fadeOut.gain(elapsed: 0), 1)
        XCTAssertEqual(fadeIn.gain(elapsed: 1000), 1)
        XCTAssertEqual(fadeOut.gain(elapsed: 5000), 0)
        for elapsed in stride(from: 0, through: 1000, by: 125) {
            let power = pow(fadeIn.gain(elapsed: elapsed), 2) + pow(fadeOut.gain(elapsed: elapsed), 2)
            XCTAssertEqual(power, 1, accuracy: 1e-5)
        }
        XCTAssertTrue(fadeOut.isFinished(elapsed: 1000))
        XCTAssertFalse(fadeOut.isFinished(elapsed: 999))
        XCTAssertEqual(CrossfadeRamp(generation: 1, kind: .fadeIn, length: 0).gain(elapsed: 0), 1)
    }

    private static func read(_ ring: PCMRingBuffer, into output: inout [Float], frames: Int) -> Int {
        output.withUnsafeMutableBufferPointer { buffer in
            let list = AudioBufferList.allocate(maximumBuffers: 1)
            defer { free(list.unsafeMutablePointer) }
            list[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(frames * 4), mData: buffer.baseAddress)
            return ring.read(into: list, frames: frames)
        }
    }
}

/// Real AVAudioEngine graph rendered offline with generated WAV fixtures.
final class AudioEngineGraphTests: XCTestCase {
    private static let rate = 44_100.0
    private var directory: URL!
    nonisolated private final class EventLog: Sendable {
        let items = Mutex<[AudioEngineEvent]>([])
    }

    private var events = EventLog()

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        events = EventLog()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testGaplessSuccessorFollowsWithoutSilenceAndEndsOncePerTrack() async throws {
        let graph = try await makeGraph()
        let first = try tone(value: 0.25, seconds: 1)
        let second = try tone(value: 0.5, seconds: 1)
        XCTAssertTrue(graph.load(path: first.path))
        XCTAssertTrue(graph.enqueueNext(path: second.path))
        XCTAssertTrue(graph.play())

        let left = try render(graph, seconds: 2.2)
        let frames = Int(Self.rate)
        XCTAssertEqual(Double(left[frames / 2]), 0.25, accuracy: 0.01)
        XCTAssertEqual(Double(left[frames + frames / 2]), 0.5, accuracy: 0.01)
        XCTAssertFalse(left[64..<(2 * frames - 64)].contains { abs($0) < 0.1 }, "gap at the track boundary")
        XCTAssertEqual(endedCount, 2)
        XCTAssertFalse(graph.playing)
        graph.close()
    }

    func testSeekBeforePlayStartsAtTargetLikeSessionRestore() async throws {
        let graph = try await makeGraph()
        let ramp = try rampTone(seconds: 2)
        XCTAssertTrue(graph.load(path: ramp.path))
        graph.seek(1.0)
        XCTAssertEqual(graph.position(), 1.0, accuracy: 0.001)
        XCTAssertTrue(graph.play())
        let left = try render(graph, seconds: 0.1)
        XCTAssertEqual(Double(left[0]), 0.5, accuracy: 0.01)
        XCTAssertEqual(graph.position(), 1.0 + Double(left.count) / Self.rate, accuracy: 0.01)
        graph.close()
    }

    func testRestoredVolumeAppliesFromFirstSample() async throws {
        for volume: Float in [0.1, 0] {
            let graph = try await makeGraph()
            defer { graph.close() }
            let track = try tone(value: 0.5, seconds: 2)
            graph.setVolume(volume)
            XCTAssertTrue(graph.load(path: track.path))
            graph.seek(1)
            XCTAssertTrue(graph.play())

            let samples = try render(graph, seconds: 0.1)
            let expected = 0.5 * volume
            XCTAssertEqual(try XCTUnwrap(samples.first), expected, accuracy: 0.001)
            XCTAssertLessThanOrEqual(samples.map(abs).max() ?? 0, expected + 0.001)
        }
    }

    func testResumeAfterPauseContinuesFromPausedFrame() async throws {
        let graph = try await makeGraph()
        let ramp = try rampTone(seconds: 2)
        XCTAssertTrue(graph.load(path: ramp.path))
        XCTAssertTrue(graph.play())
        let before = try render(graph, seconds: 0.2)
        graph.pause()
        let paused = try render(graph, seconds: 0.1)
        XCTAssertLessThan(paused.map(abs).max() ?? 0, 1e-6)
        XCTAssertTrue(graph.play())
        let after = try render(graph, seconds: 0.1)
        let step = Float(1 / (2 * Self.rate))
        XCTAssertEqual(after[0], before[before.count - 1] + step, accuracy: 1e-3)
        graph.close()
    }

    func testCrossfadeSwapsDecksWithoutReportingOutgoingEnd() async throws {
        let graph = try await makeGraph()
        graph.setCrossfade(1)
        let outgoing = try tone(value: 0.5, seconds: 1)
        let incoming = try tone(value: 0.5, seconds: 2)
        XCTAssertTrue(graph.load(path: outgoing.path))
        XCTAssertTrue(graph.enqueueNext(path: incoming.path))
        XCTAssertTrue(graph.play())
        _ = try render(graph, seconds: 0.5)
        XCTAssertTrue(graph.beginCrossfade(duration: 1, nextGainDB: 0))
        let fade = try render(graph, seconds: 1.3)
        XCTAssertLessThanOrEqual(fade.map(abs).max() ?? 0, 0.71)
        // The outgoing track ends mid-fade; that is not a track end for the app.
        XCTAssertEqual(endedCount, 0)
        XCTAssertEqual(Double(fade[fade.count - 1]), 0.5, accuracy: 0.01)
        XCTAssertEqual(graph.position(), 1.3, accuracy: 0.1)
        _ = try render(graph, seconds: 1)
        XCTAssertEqual(endedCount, 1)
        graph.close()
    }

    func testClearingQueueDropsSuccessorAlreadyDecodedAhead() async throws {
        let graph = try await makeGraph()
        let first = try tone(value: 0.25, seconds: 1)
        let second = try tone(value: 0.5, seconds: 1)
        XCTAssertTrue(graph.load(path: first.path))
        XCTAssertTrue(graph.enqueueNext(path: second.path))
        XCTAssertTrue(graph.play())
        let head = try render(graph, seconds: 0.5)
        graph.clearEnqueued()
        let tail = try render(graph, seconds: 1)
        let remaining = Int(Self.rate) - head.count
        XCTAssertFalse(tail[0..<(remaining - 64)].contains { abs($0 - 0.25) > 0.01 }, "audible track glitched")
        XCTAssertLessThan(tail[(remaining + 64)...].map(abs).max() ?? 0, 1e-6, "cleared successor played")
        XCTAssertEqual(endedCount, 1)
        XCTAssertFalse(graph.playing)
        graph.close()
    }

    func testStopDiscardsPreloadedCrossfadeTrack() async throws {
        let graph = try await makeGraph()
        defer { graph.close() }
        graph.setCrossfade(1)
        let first = try tone(value: 0.25, seconds: 1)
        let second = try tone(value: 0.5, seconds: 1)
        XCTAssertTrue(graph.load(path: first.path))
        XCTAssertTrue(graph.enqueueNext(path: second.path))
        XCTAssertTrue(graph.play())

        graph.stop()

        XCTAssertFalse(graph.startPreloaded())
        XCTAssertFalse(graph.playing)
    }

    func testSuccessorWithDifferentSampleRateStillPlays() async throws {
        let graph = try await makeGraph()
        let first = try tone(value: 0.25, seconds: 0.5)
        let second = try tone(value: 0.5, seconds: 1, rate: 48_000)
        XCTAssertTrue(graph.load(path: first.path))
        XCTAssertTrue(graph.enqueueNext(path: second.path))
        XCTAssertTrue(graph.play())
        let left = try render(graph, seconds: 1.2)
        XCTAssertEqual(endedCount, 1)
        XCTAssertEqual(Double(left[Int(Self.rate)]), 0.5, accuracy: 0.02)
        graph.close()
    }

    func testNormalizationBoostAndMasterPreampApplyBeyondUnity() async throws {
        let graph = try await makeGraph()
        let quiet = try tone(value: 0.125, seconds: 1)
        XCTAssertTrue(graph.load(path: quiet.path))
        graph.setNormalizationGain(20 * log10(2))
        graph.setEQEnabled(false)
        graph.setEQPreamp(20 * log10(2))
        XCTAssertTrue(graph.play())
        let left = try render(graph, seconds: 0.3)
        XCTAssertEqual(Double(left[left.count / 2]), 0.5, accuracy: 0.02)
        graph.close()
    }

    func testUnreadableFileFailsToLoad() async throws {
        let graph = try await makeGraph()
        let junk = directory.appendingPathComponent("junk.flac")
        try Data("not audio".utf8).write(to: junk)
        XCTAssertFalse(graph.load(path: junk.path))
        XCTAssertFalse(graph.play())
        graph.close()
    }

    // MARK: Helpers

    private var endedCount: Int {
        events.items.withLock { $0.filter { if case .ended = $0 { true } else { false } }.count }
    }

    private func makeGraph() async throws -> AudioEngineGraph {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: Self.rate, channels: 2))
        let events = events
        return try await AudioEngineGraph.make(mode: .offline(format)) { event in
            events.items.withLock { $0.append(event) }
        }
    }

    private func render(_ graph: AudioEngineGraph, seconds: Double) throws -> [Float] {
        var left: [Float] = []
        var remaining = Int(seconds * Self.rate)
        while remaining > 0 {
            let frames = AVAudioFrameCount(min(remaining, 1024))
            let buffer = try graph.renderOffline(frames: frames)
            let channel = try XCTUnwrap(buffer.floatChannelData)[0]
            left.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
            remaining -= Int(frames)
        }
        return left
    }

    private func tone(value: Float, seconds: Double, rate: Double = AudioEngineGraphTests.rate) throws -> URL {
        try write(seconds: seconds, rate: rate) { _, _ in value }
    }

    /// Linear ramp from 0 to 1 over the file, so each sample identifies its frame.
    private func rampTone(seconds: Double) throws -> URL {
        try write(seconds: seconds, rate: Self.rate) { frame, count in Float(frame) / Float(count) }
    }

    private func write(seconds: Double, rate: Double, sample: (Int, Int) -> Float) throws -> URL {
        let url = directory.appendingPathComponent("\(UUID().uuidString).wav")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2))
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate,
                                       AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 32,
                                       AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let count = Int(seconds * rate)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)))
        buffer.frameLength = AVAudioFrameCount(count)
        let channels = try XCTUnwrap(buffer.floatChannelData)
        for frame in 0..<count {
            let value = sample(frame, count)
            channels[0][frame] = value
            channels[1][frame] = value
        }
        try file.write(from: buffer)
        return url
    }
}
