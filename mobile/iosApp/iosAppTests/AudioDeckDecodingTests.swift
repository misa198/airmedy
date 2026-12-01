import AVFoundation
import XCTest
@testable import Airmedy

/// Decodes real files through SFBAudioEngine and the deck's ring buffer, driving
/// an offline engine so no output device is needed.
final class AudioDeckDecodingTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    /// Synced assets are stored by hash without an extension; the decoder must sniff the content.
    func testDecodesExtensionlessFilesByContent() throws {
        for (name, settings) in [("wav", Self.pcmSettings), ("flac", Self.flacSettings), ("m4a", Self.aacSettings)] {
            let url = try makeTone(seconds: 1, settings: settings, name: name)
            let (engine, deck) = try makeDeck()
            try deck.load(path: url.path)
            let duration = try XCTUnwrap(deck.duration(), name)
            XCTAssertEqual(duration, 1, accuracy: 0.06, name)
            deck.reset()
            engine.stop()
        }
    }

    func testGaplessSuccessorEndsEachTrackOnce() throws {
        let first = try makeTone(seconds: 0.5, settings: Self.pcmSettings, name: "first")
        let second = try makeTone(seconds: 0.5, settings: Self.pcmSettings, name: "second")
        let (engine, deck) = try makeDeck()
        try deck.load(path: first.path)
        try deck.enqueue(path: second.path)
        deck.isRunning = true
        try engine.start()

        var ended: [Int] = []
        var drained = false
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 4096))
        for _ in 0..<64 where !drained {
            deck.fillToCapacity()
            XCTAssertEqual(try engine.renderOffline(4096, to: buffer), .success)
            let events = deck.takeEvents()
            ended += events.ended
            drained = events.drained
            XCTAssertNil(events.failure)
        }
        XCTAssertTrue(drained)
        XCTAssertEqual(ended.count, 2)
        engine.stop()
    }

    func testSeekMovesThePositionOfTheAudibleTrack() throws {
        let url = try makeTone(seconds: 2, settings: Self.pcmSettings, name: "seek")
        let (engine, deck) = try makeDeck()
        try deck.load(path: url.path)
        XCTAssertTrue(deck.seek(1.5))
        XCTAssertEqual(try XCTUnwrap(deck.position()), 1.5, accuracy: 0.01)
        engine.stop()
    }

    func testUnreadableFileFailsToLoad() throws {
        let url = directory.appendingPathComponent("garbage")
        try Data(repeating: 0x5A, count: 4096).write(to: url)
        let (engine, deck) = try makeDeck()
        XCTAssertThrowsError(try deck.load(path: url.path))
        engine.stop()
    }

    // MARK: Fixtures

    private static let pcmSettings: [String: Any] = [
        AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 2,
        AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
    ]
    private static let flacSettings: [String: Any] = [
        AVFormatIDKey: kAudioFormatFLAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 2,
    ]
    private static let aacSettings: [String: Any] = [
        AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 2,
    ]

    /// Writes a sine tone, then strips the extension the way synced assets are stored.
    private func makeTone(seconds: Double, settings: [String: Any], name: String) throws -> URL {
        let fileExtension = settings[AVFormatIDKey] as? AudioFormatID == kAudioFormatLinearPCM ? "wav"
            : settings[AVFormatIDKey] as? AudioFormatID == kAudioFormatFLAC ? "flac" : "m4a"
        let source = directory.appendingPathComponent("\(name).\(fileExtension)")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2))
        let frames = AVAudioFrameCount(seconds * 44_100)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        for channel in 0..<2 {
            let data = try XCTUnwrap(buffer.floatChannelData?[channel])
            for frame in 0..<Int(frames) { data[frame] = 0.25 * sin(2 * .pi * 440 * Float(frame) / 44_100) }
        }
        do {
            let file = try AVAudioFile(forWriting: source, settings: settings, commonFormat: .pcmFormatFloat32,
                                       interleaved: false)
            try file.write(from: buffer)
        }
        let stored = directory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.moveItem(at: source, to: stored)
        return stored
    }

    private func makeDeck() throws -> (AVAudioEngine, AudioDeck) {
        let engine = AVAudioEngine()
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2))
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4096)
        let mixer = AVAudioMixerNode()
        engine.attach(mixer)
        engine.connect(mixer, to: engine.mainMixerNode, format: format)
        let deck = try AudioDeck(engine: engine, mixer: mixer, bus: 0, format: format)
        return (engine, deck)
    }
}
