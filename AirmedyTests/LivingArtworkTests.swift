import AppKit
import Metal
import XCTest
@testable import Airmedy

final class LivingArtworkTests: XCTestCase {
    private func assertVertex(_ geometry: LivingArtworkMesh.Geometry, _ index: Int, _ expected: SIMD4<Float>,
                              file: StaticString = #filePath, line: UInt = #line) {
        let vertex = geometry.vertices[index]
        for lane in 0..<4 {
            XCTAssertEqual(vertex[lane], expected[lane], accuracy: 2e-5, "vertex \(index) lane \(lane)",
                           file: file, line: line)
        }
    }

    func testPresetMeshTessellation() {
        XCTAssertEqual(LivingArtworkMesh.presets.count, 6)
        let first = LivingArtworkMesh.geometry(for: LivingArtworkMesh.presets[0])
        XCTAssertEqual(first.vertices.count, 40_000)
        XCTAssertEqual(first.indices.count, 199 * 199 * 6)
        XCTAssertEqual(Array(first.indices.prefix(6)), [0, 1, 200, 1, 201, 200])
        assertVertex(first, 0, SIMD4(-1, -1, 0, 1))
        assertVertex(first, 1, SIMD4(-1, -0.9897959232330322, 0, 0.9948979616165161))
        assertVertex(first, 1234, SIMD4(-0.9387755393981934, -0.6530612111091614, 0.030612245202064514, 0.8265306353569031))
        assertVertex(first, 20013, SIMD4(-0.000904346932657063, -0.8870126008987427, 0.5, 0.9336734414100647))
        assertVertex(first, 39999, SIMD4(1, 1, 1, 0))

        let small = LivingArtworkMesh.geometry(for: LivingArtworkMesh.presets[1])
        XCTAssertEqual(small.vertices.count, 22_500)
        assertVertex(small, 77, SIMD4(-1, 0.1562100052833557, 0, 0.4829931855201721))
        assertVertex(small, 11263, SIMD4(0.014746138826012611, -0.7845941185951233, 0.5034013390541077, 0.9115646481513977))

        let rotated = LivingArtworkMesh.geometry(for: LivingArtworkMesh.presets[3])
        assertVertex(rotated, 1234, SIMD4(-0.9003151655197144, -0.4993577003479004, 0.030612245202064514, 0.8265306353569031))
        assertVertex(rotated, 20013, SIMD4(0.1890430450439453, -0.8730151653289795, 0.5, 0.9336734414100647))
        assertVertex(rotated, 39949, SIMD4(1.000000238418579, 0.6214021444320679, 1, 0.25))
    }

    func testGeneratedControlPointsForASeededSequence() {
        var draws = 0
        let preset = LivingArtworkMesh.generateControlPoints(width: 6, height: 6) {
            draws += 1
            return (Double(draws) * 0.6180339887498949).truncatingRemainder(dividingBy: 1)
        }
        XCTAssertEqual(preset.points.count, 36)
        let expected: [(Int, Double, Double, Double, Double, Double, Double)] = [
            (7, -0.5163385254244, -0.6580093963299211, 39.277136458387844, 2.2282549799960947, 0.9118513107304201, 1.0833736551382147),
            (14, -0.18243589857177178, -0.09331476857121591, -1.7211693953089433, -29.52329153450571, 1.0580740549103853, 0.9465939946022518),
            (21, 0.37956018974291705, 0.16644678991611808, -38.63318671754765, 14.084197751743067, 0.9354672655310121, 1.0919522922230827),
            (28, 0.583132782010731, 0.7112105831315269, 7.494761509120055, -26.60516875018961, 1.082838448573829, 0.9872622427042614),
        ]
        for (index, x, y, ur, vr, up, vp) in expected {
            let point = preset.points[index]
            XCTAssertEqual(point.x, x, accuracy: 1e-9)
            XCTAssertEqual(point.y, y, accuracy: 1e-9)
            XCTAssertEqual(point.ur, ur, accuracy: 1e-7)
            XCTAssertEqual(point.vr, vr, accuracy: 1e-7)
            XCTAssertEqual(point.up, up, accuracy: 1e-9)
            XCTAssertEqual(point.vp, vp, accuracy: 1e-9)
        }
        XCTAssertEqual(preset.points[0], .init(0, 0, -1, -1))
        let geometry = LivingArtworkMesh.geometry(for: preset)
        XCTAssertEqual(geometry.vertices.count, 62_500)
        assertVertex(geometry, 1234, SIMD4(-0.9673504829406738, 0.8779746890068054, 0.016326529905200005, 0.06122449040412903))
        assertVertex(geometry, 33333, SIMD4(0.1924496740102768, -0.2676238715648651, 0.5346938967704773, 0.6653061509132385))
        assertVertex(geometry, 61000, SIMD4(0.9591836929321289, -1, 0.9795918464660645, 1))
    }

    func testLayoutChoice() {
        var values = [0.5, 0.99]
        XCTAssertEqual(LivingArtworkMesh.chooseControlPoints { values.removeFirst() }, LivingArtworkMesh.presets[5])
        values = [0.8, 0]
        XCTAssertEqual(LivingArtworkMesh.chooseControlPoints { values.removeFirst() }, LivingArtworkMesh.presets[0])
        var draws = 0
        let generated = LivingArtworkMesh.chooseControlPoints {
            draws += 1
            return draws == 1 ? 0.81 : 0.5
        }
        XCTAssertEqual(generated.width, 6)
        XCTAssertEqual(generated.height, 6)
    }

    func testCoverPixelFilterAndBlur() {
        var pixels = [UInt8](repeating: 255, count: 32 * 32 * 4)
        for i in pixels.indices where i % 4 != 3 {
            let value: Int = i * 37 + 11 + (i >> 7) * 13
            pixels[i] = UInt8(value % 256)
        }
        LivingArtworkImage.adjustColors(&pixels, count: 32 * 32)
        XCTAssertEqual(Array(pixels.prefix(16)), [6, 62, 119, 255, 81, 138, 194, 255, 26, 83, 139, 255, 130, 187, 0, 255])
        LivingArtworkImage.blur(&pixels, width: 32, height: 32, radius: 2, quality: 4)
        let samples: [Int: [UInt8]] = [0: [72, 106, 119, 255], 4: [75, 105, 118, 255], 516: [85, 104, 116, 255],
                                       2048: [95, 94, 115, 255], 4092: [94, 93, 107, 255]]
        for (offset, expected) in samples {
            XCTAssertEqual(Array(pixels[offset..<offset + 4]), expected, "offset \(offset)")
        }
        let checksum = pixels.reduce(0) { ($0 * 31 + Int($1)) % 1_000_000_007 }
        XCTAssertEqual(checksum, 425_848_048)
    }

    func testFades() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let buffer = try XCTUnwrap(device.makeBuffer(length: 16))
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false)
        let texture = try XCTUnwrap(device.makeTexture(descriptor: descriptor))
        let layer = LivingArtworkRenderer.Layer(vertices: buffer, indices: buffer, indexCount: 0, texture: texture)

        var fades = LivingArtworkRenderer.Fades()
        XCTAssertFalse(fades.advance(delta: 16))
        fades.layers.append(layer)
        fades.isNoCover = false
        XCTAssertFalse(fades.advance(delta: 250))
        XCTAssertEqual(fades.layers[0].alpha, 0.5, accuracy: 1e-9)
        // The frame that reaches 1.1 already reports that fades settled.
        XCTAssertTrue(fades.advance(delta: 400))
        XCTAssertEqual(fades.layers[0].alpha, 1.1)
        XCTAssertTrue(fades.advance(delta: 16))

        // A cover arriving mid-fade keeps every earlier layer until the newest reaches 1.1.
        fades.layers.append(layer)
        XCTAssertFalse(fades.advance(delta: 100))
        fades.layers.append(layer)
        XCTAssertFalse(fades.advance(delta: 500))
        XCTAssertEqual(fades.layers.count, 3)
        XCTAssertEqual(fades.layers[1].alpha, 0.2, accuracy: 1e-9)
        XCTAssertFalse(fades.advance(delta: 100))
        XCTAssertEqual(fades.layers.last?.alpha, 1.1)
        XCTAssertTrue(fades.advance(delta: 16))
        XCTAssertEqual(fades.layers.count, 1)

        // An empty album fades everything to -0.1, then drops it.
        fades.isNoCover = true
        XCTAssertFalse(fades.advance(delta: 600))
        XCTAssertEqual(fades.layers[0].alpha, -0.1, accuracy: 1e-12)
        XCTAssertFalse(fades.advance(delta: 16))
        XCTAssertEqual(fades.layers[0].alpha, -0.1)
        XCTAssertTrue(fades.advance(delta: 16))
        XCTAssertTrue(fades.layers.isEmpty)

        XCTAssertEqual(LivingArtworkRenderer.easeInOutSine(0), 0, accuracy: 1e-12)
        XCTAssertEqual(LivingArtworkRenderer.easeInOutSine(0.5), 0.5, accuracy: 1e-12)
        XCTAssertEqual(LivingArtworkRenderer.easeInOutSine(1), 1, accuracy: 1e-12)
    }

    func testCoverTextureIsBoundedAndKeepsColorRegions() async throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let bitmap = try XCTUnwrap(CGContext(data: nil, width: 96, height: 48, bitsPerComponent: 8,
                                            bytesPerRow: 384, space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        bitmap.setFillColor(CGColor(red: 0.8, green: 0.1, blue: 0.1, alpha: 1))
        bitmap.fill(CGRect(x: 0, y: 0, width: 48, height: 48))
        bitmap.setFillColor(CGColor(red: 0.1, green: 0.1, blue: 0.8, alpha: 1))
        bitmap.fill(CGRect(x: 48, y: 0, width: 48, height: 48))
        let image = try XCTUnwrap(bitmap.makeImage())
        let prepared = await LivingArtworkBackground.Coordinator.makeArtworkTexture(image, device: device)
        let texture = try XCTUnwrap(prepared)
        XCTAssertEqual(texture.width, 32)
        XCTAssertEqual(texture.height, 32)
        XCTAssertEqual(texture.pixelFormat, .rgba8Unorm)
        var pixels = [UInt8](repeating: 0, count: 32 * 32 * 4)
        pixels.withUnsafeMutableBytes {
            texture.getBytes($0.baseAddress!, bytesPerRow: 128, from: MTLRegionMake2D(0, 0, 32, 32), mipmapLevel: 0)
        }
        let left = (16 * 32 + 4) * 4
        let right = (16 * 32 + 27) * 4
        XCTAssertGreaterThan(Int(pixels[left]) - Int(pixels[left + 2]), 80)
        XCTAssertGreaterThan(Int(pixels[right + 2]) - Int(pixels[right]), 80)
        XCTAssertTrue(stride(from: 3, to: pixels.count, by: 4).allSatisfy { pixels[$0] == 255 })

        let preparedLayer = await LivingArtworkBackground.Coordinator.makeLayer(image, device: device)
        let layer = try XCTUnwrap(preparedLayer)
        XCTAssertGreaterThan(layer.indexCount, 0)
        XCTAssertEqual(layer.alpha, 0)
    }

    func testCoverPreparationRejectsCancellation() async throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let bitmap = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
                                            bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try XCTUnwrap(bitmap.makeImage())
        let task = Task { await LivingArtworkBackground.Coordinator.makeLayer(image, device: device) }
        task.cancel()
        let result = await task.value
        XCTAssertNil(result)
    }
}
