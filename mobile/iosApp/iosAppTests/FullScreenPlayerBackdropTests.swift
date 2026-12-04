import Metal
import SwiftUI
import XCTest
@testable import Airmedy

final class FullScreenPlayerBackdropTests: XCTestCase {
    func testBothLivingArtworkRenderersLoadTheirShaders() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        XCTAssertNotNil(LivingArtworkRenderer(device: device))
        XCTAssertNotNil(BlurredArtworkRenderer(device: device))
    }

    func testSolidTintUsesCoverColorAndFallsBackWithoutArtwork() async throws {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
                                              bytesPerRow: 4, space: space,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        let tint = await FullScreenPlayerBackdrop.backdropTint(for: context.makeImage())
        let missingTint = await FullScreenPlayerBackdrop.backdropTint(for: nil)
        XCTAssertEqual(tint, Color(.sRGB, red: 1, green: 0, blue: 0))
        XCTAssertNil(missingTint)
    }
}
