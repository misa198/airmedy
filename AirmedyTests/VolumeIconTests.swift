import SwiftUI
import XCTest
@testable import Airmedy

@MainActor
final class VolumeIconTests: XCTestCase {
    func testVolumeLevelsRenderDistinctWaveHighlightsAtTheSameSize() throws {
        let fullVolumePixels = try [false, true].map { filled in
            let images = try [0.0, 0.15, 0.5, 1.0].map { volume in
                try render(volumeIcon(volume: volume, muted: false, filled: filled))
            }
            XCTAssertEqual(Set(images.map(\.width)).count, 1)
            XCTAssertEqual(Set(images.map(\.height)).count, 1)
            let pixels = try images.map { try XCTUnwrap($0.dataProvider?.data) as Data }
            XCTAssertEqual(Set(pixels).count, images.count)
            return try XCTUnwrap(pixels.last)
        }
        XCTAssertNotEqual(fullVolumePixels[0], fullVolumePixels[1])
    }

    func testMuteUsesSlashedSymbolAtZeroAndNonzeroVolume() throws {
        for filled in [false, true] {
            let slash = try render(Image(systemName: filled ? "speaker.slash.fill" : "speaker.slash"))
            let expected = try XCTUnwrap(slash.dataProvider?.data) as Data
            for volume in [0.0, 0.5] {
                let muted = try render(volumeIcon(volume: volume, muted: true, filled: filled))
                let audible = try render(volumeIcon(volume: volume, muted: false, filled: filled))
                XCTAssertEqual(try XCTUnwrap(muted.dataProvider?.data) as Data, expected)
                XCTAssertNotEqual(try XCTUnwrap(audible.dataProvider?.data) as Data, expected)
            }
        }
    }

    private func render(_ icon: Image) throws -> CGImage {
        try XCTUnwrap(ImageRenderer(content: icon.font(.system(size: 32)).foregroundStyle(.white)).cgImage)
    }
}
