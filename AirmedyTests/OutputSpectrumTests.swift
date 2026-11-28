import Foundation
import XCTest
@testable import Airmedy

final class OutputSpectrumTests: XCTestCase {
    private func sine(_ frequency: Double, amplitude: Float = 1, rate: Double = 48_000) -> [Float] {
        (0..<SpectrumAnalyzer.size).map { amplitude * Float(sin(2 * .pi * frequency * Double($0) / rate)) }
    }

    func testFullScaleSineFillsOnlyItsBand() {
        var analyzer = SpectrumAnalyzer()
        // Six bands span 40 Hz–16 kHz; 1 kHz falls in the fourth (≈800–2171 Hz).
        let levels = analyzer.bands(sine(1_000), sampleRate: 48_000, count: 6)
        XCTAssertEqual(levels.count, 6)
        XCTAssertEqual(levels[3], 1, accuracy: 0.05)
        XCTAssertLessThan(levels[0], 0.5)
        XCTAssertLessThan(levels[5], 0.5)
    }

    func testLevelsFollowAmplitudeInDecibels() {
        var analyzer = SpectrumAnalyzer()
        // -30 dBFS, +1.2 dB tilt at the 1.32 kHz band center, -0.6 dB Hann scalloping,
        // on the -50...-10 dB display range.
        let level = analyzer.bands(sine(1_000, amplitude: 0.0316), sampleRate: 48_000, count: 6)[3]
        XCTAssertEqual(level, (-30 + 1.19 - 0.63 + 50) / 40, accuracy: 0.03)
    }

    func testTiltLiftsTrebleOverBassAtEqualAmplitude() {
        var analyzer = SpectrumAnalyzer()
        let mix = zip(sine(70, amplitude: 0.03), sine(10_000, amplitude: 0.03)).map { $0 + $1 }
        let levels = analyzer.bands(mix, sampleRate: 48_000, count: 6)
        // 66 Hz sits 3.92 octaves below 1 kHz (-5.9 dB at 1.5 dB/octave) and 9.7 kHz
        // 3.28 above (+14.8 dB at 4.5 dB/octave): ~20.6 dB apart, both inside the scale.
        XCTAssertEqual(levels[5] - levels[0], 20.6 / 40, accuracy: 0.04)
        XCTAssertLessThan(levels[5], 1)
    }

    func testSilenceAndShortInputReadZero() {
        var analyzer = SpectrumAnalyzer()
        XCTAssertEqual(analyzer.bands([Float](repeating: 0, count: SpectrumAnalyzer.size), sampleRate: 44_100, count: 5),
                       [0, 0, 0, 0, 0])
        XCTAssertEqual(analyzer.bands([0.5, -0.5], sampleRate: 44_100, count: 3), [0, 0, 0])
        XCTAssertEqual(analyzer.bands(sine(1_000), sampleRate: 0, count: 2), [0, 0])
    }

    func testNativeMeteringWithoutPlaybackReportsNoLevels() async throws {
        let output = SFBAudioOutput(artworkDirectory: FileManager.default.temporaryDirectory)
        output.spectrum.setMetering(true)
        try await output.prepare()
        XCTAssertNil(output.spectrum.levels(count: 5))
        output.spectrum.setMetering(false)
        output.spectrum.setMetering(true)
        await output.close()
        // Detached: reads and toggles after close must not touch the destroyed player.
        XCTAssertNil(output.spectrum.levels(count: 5))
        output.spectrum.setMetering(false)
    }
}
