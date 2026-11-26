import Metal
import XCTest
@testable import Airmedy

final class BlurredArtworkTests: XCTestCase {
    private func container() throws -> BlurredArtworkRenderer.Container {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false)
        return BlurredArtworkRenderer.Container(texture: try XCTUnwrap(device.makeTexture(descriptor: descriptor)),
                                             rotations: [0, 1, 2, 3])
    }

    func testTickMovesSprites() throws {
        var scene = BlurredArtworkRenderer.Scene()
        scene.push(try container())
        XCTAssertFalse(scene.tick(delta: 2, width: 1200, height: 800, staticMode: false))
        let current = try XCTUnwrap(scene.current)
        XCTAssertEqual(current.alpha, 2.0 / 60, accuracy: 1e-12)
        XCTAssertEqual(current.time, 2)
        let sprites = current.sprites
        XCTAssertEqual(sprites[0].center, SIMD2(600, 400))
        XCTAssertEqual(sprites[1].center, SIMD2(480, 320))
        XCTAssertEqual(sprites.map(\.size), [1200 * 2.0.squareRoot(), 960, 600, 300])
        XCTAssertEqual(sprites[0].rotation, 0.002, accuracy: 1e-12)
        XCTAssertEqual(sprites[1].rotation, 1 - 0.004, accuracy: 1e-12)
        XCTAssertEqual(sprites[2].rotation, 2.002, accuracy: 1e-12)
        XCTAssertEqual(sprites[3].rotation, 3 - 2.0 / 750, accuracy: 1e-12)
        // s3 orbits by a quarter of the width on both axes; s4 only wobbles by ±1 px.
        let orbit = 300 * cos(2.0 / 1000 * 0.75)
        XCTAssertEqual(sprites[2].center.x, 600 + orbit, accuracy: 1e-9)
        XCTAssertEqual(sprites[2].center.y, 400 + orbit, accuracy: 1e-9)
        XCTAssertEqual(sprites[3].center.x, 630 + cos(2 * 0.006 * 0.75), accuracy: 1e-9)
    }

    func testCoversCrossfadeAndStaticModeStopsWhenSettled() throws {
        var scene = BlurredArtworkRenderer.Scene()
        scene.push(try container())
        // delta / 60 per tick: two 30-frame ticks fade a cover fully in.
        XCTAssertFalse(scene.tick(delta: 30, width: 100, height: 100, staticMode: true))
        XCTAssertTrue(scene.tick(delta: 30, width: 100, height: 100, staticMode: true))
        XCTAssertFalse(scene.tick(delta: 30, width: 100, height: 100, staticMode: false))

        scene.push(try container())
        XCTAssertEqual(scene.last.count, 1)
        XCTAssertFalse(scene.tick(delta: 30, width: 100, height: 100, staticMode: true))
        XCTAssertEqual(scene.last[0].alpha, 0.5, accuracy: 1e-12)
        XCTAssertEqual(scene.current?.alpha ?? 0, 0.5, accuracy: 1e-12)
        // Old containers stop moving once replaced.
        XCTAssertEqual(scene.last[0].time, 90)
        XCTAssertTrue(scene.tick(delta: 30, width: 100, height: 100, staticMode: true))
        XCTAssertTrue(scene.last.isEmpty)
        XCTAssertEqual(scene.drawOrder.count, 1)
    }

    func testFilterChainDependsOnCanvasSize() {
        let small = BlurredArtworkRenderer.Filters(width: 1000, height: 700, flipBulges: true)
        XCTAssertEqual(small.blurs, [SIMD2(5, 1), SIMD2(10, 1), SIMD2(20, 2), SIMD2(40, 2), SIMD2(80, 2)])
        XCTAssertEqual(small.bulgeCenters, [SIMD2(0.25, 1), SIMD2(0.75, 0)])
        XCTAssertEqual(small.bulgeRadius, 850)
        // One dense Gaussian matches the stacked chain's variance: 1.670026 × Σ strength² / quality.
        XCTAssertEqual(small.sigma, (1.670026 * 4325).squareRoot(), accuracy: 1e-6)
        XCTAssertEqual(small.downsample, 8)
        // Drawable sizes inside one downsampled texel share render targets during a live resize.
        XCTAssertEqual(small.targetSize, SIMD2(125, 88))
        XCTAssertEqual(BlurredArtworkRenderer.Filters(width: 993, height: 697, flipBulges: true).targetSize, SIMD2(125, 88))
        XCTAssertEqual(BlurredArtworkRenderer.Filters.finalSigma, (1.670026 * 25).squareRoot(), accuracy: 1e-6)
        let medium = BlurredArtworkRenderer.Filters(width: 1200, height: 800, flipBulges: false)
        XCTAssertEqual(medium.blurs.last, SIMD2(160, 4))
        XCTAssertEqual(medium.sigma, (1.670026 * 10725).squareRoot(), accuracy: 1e-6)
        XCTAssertEqual(medium.downsample, 16)
        XCTAssertEqual(medium.bulgeCenters, [SIMD2(0.75, 1), SIMD2(0.25, 0)])
        let large = BlurredArtworkRenderer.Filters(width: 2400, height: 1600, flipBulges: true)
        XCTAssertEqual(large.blurs.suffix(2), [SIMD2(160, 4), SIMD2(320, 4)])
    }
}
