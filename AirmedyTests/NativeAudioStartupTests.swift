import AVFoundation
import XCTest
@testable import Airmedy

final class NativeAudioStartupTests: XCTestCase {
    func testAudioUnitGraphInitializes() async throws {
        let output = SFBAudioOutput(artworkDirectory: FileManager.default.temporaryDirectory)
        try await output.prepare()
        let stereoWidthAvailable = await output.supportsStereoWidth()
        XCTAssertTrue(stereoWidthAvailable)
        await output.close()
    }

    /// Renders through the real output device: a unit rejecting the requested IO
    /// cycle size (-10874) stops the pull, so the deck clock would not advance.
    func testRealtimeGraphRendersAtPreferredIOBufferSize() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        do {
            // The file finalizes its header when released.
            let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32,
                                       interleaved: false)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 96_000))
            buffer.frameLength = 96_000
            try file.write(from: buffer)
        }

        let graph = try await AudioEngineGraph.make { _ in }
        defer { graph.close() }
        graph.setVolume(0)
        XCTAssertTrue(graph.load(path: url.path))
        XCTAssertTrue(graph.play())
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertGreaterThan(graph.position(), 0.3)
    }
}
