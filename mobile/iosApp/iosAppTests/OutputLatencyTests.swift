import AVFoundation
import XCTest
@testable import Airmedy

final class OutputLatencyTests: XCTestCase {
    // MARK: Route policy

    func testBuiltInAndWiredOutputsAreNeverCompensated() {
        for port: AVAudioSession.Port in [.builtInSpeaker, .builtInReceiver, .headphones, .usbAudio, .HDMI, .lineOut] {
            XCTAssertEqual(OutputLatency.compensation(outputLatency: 2, ioBufferDuration: 0.02, outputs: [port]), 0,
                           "\(port.rawValue)")
        }
    }

    func testAirPlayIsCompensatedByLatencyAndIOBuffer() {
        XCTAssertEqual(OutputLatency.compensation(outputLatency: 2, ioBufferDuration: 0.02, outputs: [.airPlay]),
                       2.02, accuracy: 1e-9)
    }

    func testBluetoothIsCompensated() {
        XCTAssertEqual(OutputLatency.compensation(outputLatency: 0.2, ioBufferDuration: 0, outputs: [.bluetoothA2DP]),
                       0.2, accuracy: 1e-9)
    }

    func testNegligibleWirelessLatencyIsIgnored() {
        XCTAssertEqual(OutputLatency.compensation(outputLatency: 0.05, ioBufferDuration: 0.02, outputs: [.airPlay]), 0)
    }

    func testMixedRouteWithLocalOutputIsNotCompensated() {
        XCTAssertEqual(OutputLatency.compensation(outputLatency: 2, ioBufferDuration: 0,
                                                  outputs: [.airPlay, .builtInSpeaker]), 0)
    }

    func testUnknownRouteOrInvalidLatencyIsNotCompensated() {
        XCTAssertEqual(OutputLatency.compensation(outputLatency: 2, ioBufferDuration: 0, outputs: []), 0)
        XCTAssertEqual(OutputLatency.compensation(outputLatency: .nan, ioBufferDuration: 0, outputs: [.airPlay]), 0)
    }

    // MARK: Delayed timeline position

    func testZeroDelayKeepsRenderPosition() {
        var timeline = DeckTimeline()
        timeline.begin(token: 1, at: 0, offset: 0, sampleRate: 100)
        XCTAssertEqual(timeline.position(at: 500, delay: 0), timeline.position(at: 500))
        XCTAssertEqual(timeline.position(at: 500), 5)
    }

    func testDelayTrailsRenderClock() {
        var timeline = DeckTimeline()
        timeline.begin(token: 1, at: 0, offset: 0, sampleRate: 100)
        XCTAssertEqual(timeline.position(at: 500, delay: 200), 3)
    }

    func testDelayHoldsAtSeekTargetUntilItIsHeard() {
        var timeline = DeckTimeline()
        // Seek to 60 s: the segment starts at ring index 1_000 at track frame 6_000.
        timeline.begin(token: 1, at: 1_000, offset: 6_000, sampleRate: 100)
        XCTAssertEqual(timeline.position(at: 1_100, delay: 200), 60)
        XCTAssertEqual(timeline.position(at: 1_300, delay: 200), 61)
    }

    func testGaplessSuccessorStartsAtZeroWhileDelayed() {
        var timeline = DeckTimeline()
        timeline.begin(token: 1, at: 0, offset: 0, sampleRate: 100)
        timeline.finish(at: 1_000)
        timeline.begin(token: 2, at: 1_000, offset: 0, sampleRate: 100)
        XCTAssertEqual(timeline.position(at: 1_150, delay: 200), 0)
        XCTAssertEqual(timeline.position(at: 1_450, delay: 200), 2.5)
    }

    func testDelayedPositionStopsAtTrackEnd() {
        var timeline = DeckTimeline()
        timeline.begin(token: 1, at: 0, offset: 0, sampleRate: 100)
        timeline.finish(at: 1_000)
        XCTAssertEqual(timeline.position(at: 1_000, delay: 0), 10)
        XCTAssertEqual(timeline.position(at: 1_100, delay: 50), 10)
    }
}
