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

    /// A fresh graph must render after restoring a track at a different rate
    /// from a 48 kHz output device. A rejected render pull stalls its clock.
    func testRealtimeGraphRendersAfterRestoringResampledTrack() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2))
        do {
            // The file finalizes its header when released.
            let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32,
                                       interleaved: false)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 88_200))
            buffer.frameLength = 88_200
            try file.write(from: buffer)
        }

        for start in [0.0, 0.5] {
            let graph = try await AudioEngineGraph.make { _ in }
            defer { graph.close() }
            graph.setVolume(0)
            XCTAssertTrue(graph.load(path: url.path))
            if start > 0 { graph.seek(start) }
            XCTAssertTrue(graph.play())
            try await Task.sleep(for: .milliseconds(600))
            XCTAssertGreaterThan(graph.position(), start + 0.3)
        }
    }
}
