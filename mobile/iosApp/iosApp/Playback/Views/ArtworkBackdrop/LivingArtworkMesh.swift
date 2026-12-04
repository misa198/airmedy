import simd

/// Mesh layouts: control-point presets, a random control-point generator, and bicubic Hermite
/// tessellation.
nonisolated enum LivingArtworkMesh {
    /// Rotations are in degrees; scales multiply the default tangent length.
    nonisolated struct ControlPoint: Equatable, Sendable {
        var cx, cy: Int
        var x, y, ur, vr, up, vp: Double

        init(_ cx: Int, _ cy: Int, _ x: Double, _ y: Double,
             _ ur: Double = 0, _ vr: Double = 0, _ up: Double = 1, _ vp: Double = 1) {
            (self.cx, self.cy, self.x, self.y, self.ur, self.vr, self.up, self.vp) = (cx, cy, x, y, ur, vr, up, vp)
        }
    }

    nonisolated struct Preset: Equatable, Sendable {
        var width, height: Int
        var points: [ControlPoint]
    }

    /// Interleaved `[x, y, u, v]` vertices plus triangle indices.
    nonisolated struct Geometry: Sendable {
        var vertices: [SIMD4<Float>]
        var indices: [UInt32]
    }

    static let subdivisions = 50

    /// A generated 6×6 layout 20% of the time, otherwise a random preset.
    static func chooseControlPoints(random: () -> Double = { Double.random(in: 0..<1) }) -> Preset {
        random() > 0.8 ? generateControlPoints(width: 6, height: 6, random: random)
            : presets[Int(random() * Double(presets.count))]
    }

    // MARK: Generator

    private static func smoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
        let t = min(max((x - edge0) / (edge1 - edge0), 0), 1)
        return t * t * (3 - 2 * t)
    }

    private static func fract(_ x: Double) -> Double { x - x.rounded(.down) }

    private static func noise(_ x: Double, _ y: Double) -> Double {
        fract(sin(x * 12.9898 + y * 78.233) * 43758.5453)
    }

    private static func smoothNoise(_ x: Double, _ y: Double) -> Double {
        let x0 = x.rounded(.down), y0 = y.rounded(.down)
        let xf = x - x0, yf = y - y0
        let u = xf * xf * (3 - 2 * xf), v = yf * yf * (3 - 2 * yf)
        let nx0 = noise(x0, y0) * (1 - u) + noise(x0 + 1, y0) * u
        let nx1 = noise(x0, y0 + 1) * (1 - u) + noise(x0 + 1, y0 + 1) * u
        return nx0 * (1 - v) + nx1 * v
    }

    private static func noiseGradient(_ x: Double, _ y: Double, epsilon: Double = 0.001) -> (Double, Double) {
        let dx = (smoothNoise(x + epsilon, y) - smoothNoise(x - epsilon, y)) / (2 * epsilon)
        let dy = (smoothNoise(x, y + epsilon) - smoothNoise(x, y - epsilon)) / (2 * epsilon)
        let length = (dx * dx + dy * dy).squareRoot()
        let divisor = length == 0 || length.isNaN ? 1 : length
        return (dx / divisor, dy / divisor)
    }

    /// Draws random values in a fixed order, so a seeded sequence is reproducible.
    static func generateControlPoints(width w: Int, height h: Int, random: () -> Double) -> Preset {
        func range(_ lower: Double, _ upper: Double) -> Double { random() * (upper - lower) + lower }
        let variationFraction = range(0.4, 0.6)
        let normalOffset = range(0.3, 0.6)
        let blendFactor = 0.8
        let smoothIterations = Int(range(3, 5).rounded(.down))
        let smoothFactor = range(0.2, 0.3)
        let smoothModifier = range(-0.1, -0.05)
        let dx = w == 1 ? 0 : 2 / Double(w - 1)
        let dy = h == 1 ? 0 : 2 / Double(h - 1)
        var points: [ControlPoint] = []
        for j in 0..<h {
            for i in 0..<w {
                let baseX = (w == 1 ? 0 : Double(i) / Double(w - 1)) * 2 - 1
                let baseY = (h == 1 ? 0 : Double(j) / Double(h - 1)) * 2 - 1
                let isBorder = i == 0 || i == w - 1 || j == 0 || j == h - 1
                let pertX = isBorder ? 0 : range(-variationFraction * dx, variationFraction * dx)
                let pertY = isBorder ? 0 : range(-variationFraction * dy, variationFraction * dy)
                var x = baseX + pertX
                var y = baseY + pertY
                let ur = isBorder ? 0 : range(-60, 60)
                let vr = isBorder ? 0 : range(-60, 60)
                let up = isBorder ? 1 : range(0.8, 1.2)
                let vp = isBorder ? 1 : range(0.8, 1.2)
                if !isBorder {
                    let uNorm = (baseX + 1) / 2, vNorm = (baseY + 1) / 2
                    let (nx, ny) = noiseGradient(uNorm, vNorm)
                    let weight = smoothstep(0, 1, min(uNorm, 1 - uNorm, vNorm, 1 - vNorm))
                    let offsetX = nx * normalOffset * weight, offsetY = ny * normalOffset * weight
                    x = x * (1 - blendFactor) + (x + offsetX) * blendFactor
                    y = y * (1 - blendFactor) + (y + offsetY) * blendFactor
                }
                points.append(ControlPoint(i, j, x, y, ur, vr, up, vp))
            }
        }
        smoothify(&points, width: w, height: h, iterations: smoothIterations,
                  factor: smoothFactor, modifier: smoothModifier)
        return Preset(width: w, height: h, points: points)
    }

    private static func smoothify(_ points: inout [ControlPoint], width w: Int, height h: Int,
                                  iterations: Int, factor: Double, modifier: Double) {
        let kernel: [[Double]] = [[1, 2, 1], [2, 4, 2], [1, 2, 1]]
        var f = factor
        for _ in 0..<max(iterations, 0) {
            var next = points
            for j in 1..<max(h - 1, 1) {
                for i in 1..<max(w - 1, 1) {
                    var sum = (x: 0.0, y: 0.0, ur: 0.0, vr: 0.0, up: 0.0, vp: 0.0)
                    for dj in -1...1 {
                        for di in -1...1 {
                            let weight = kernel[dj + 1][di + 1]
                            let neighbor = points[(j + dj) * w + i + di]
                            sum.x += neighbor.x * weight
                            sum.y += neighbor.y * weight
                            sum.ur += neighbor.ur * weight
                            sum.vr += neighbor.vr * weight
                            sum.up += neighbor.up * weight
                            sum.vp += neighbor.vp * weight
                        }
                    }
                    let current = points[j * w + i]
                    func blend(_ value: Double, _ total: Double) -> Double { value * (1 - f) + total / 16 * f }
                    next[j * w + i] = ControlPoint(i, j, blend(current.x, sum.x), blend(current.y, sum.y),
                                                   blend(current.ur, sum.ur), blend(current.vr, sum.vr),
                                                   blend(current.up, sum.up), blend(current.vp, sum.vp))
                }
            }
            points = next
            f = min(max(f + modifier, 0), 1)
        }
    }

    // MARK: Tessellation

    private static let hermite = simd_float4x4(columns: (SIMD4(2, -2, 1, 1), SIMD4(-3, 3, -2, -1),
                                                         SIMD4(0, 0, 1, 0), SIMD4(1, 0, 0, 0)))

    private nonisolated struct MeshPoint {
        var location: SIMD2<Float>
        var uTangent: SIMD2<Float>
        var vTangent: SIMD2<Float>
    }

    /// Tessellates a layout with 50 subdivisions per patch.
    static func geometry(for preset: Preset) -> Geometry {
        let width = preset.width, height = preset.height
        precondition(width >= 2 && height >= 2 && preset.points.count == width * height)
        let uPower = 2 / Double(width - 1), vPower = 2 / Double(height - 1)
        var grid = [MeshPoint?](repeating: nil, count: width * height)
        for point in preset.points {
            let uRot = point.ur * .pi / 180, vRot = point.vr * .pi / 180
            let uScale = uPower * point.up, vScale = vPower * point.vp
            grid[point.cx + point.cy * width] = MeshPoint(
                location: SIMD2(Float(point.x), Float(point.y)),
                uTangent: SIMD2(Float(cos(uRot) * uScale), Float(sin(uRot) * uScale)),
                vTangent: SIMD2(Float(-sin(vRot) * vScale), Float(cos(vRot) * vScale)))
        }
        // Points a preset omits keep an even grid with default tangents.
        for y in 0..<height {
            for x in 0..<width where grid[x + y * width] == nil {
                grid[x + y * width] = MeshPoint(
                    location: SIMD2(Float(Double(x) / Double(width - 1) * 2 - 1), Float(Double(y) / Double(height - 1) * 2 - 1)),
                    uTangent: SIMD2(Float(uPower), 0), vTangent: SIMD2(0, Float(vPower)))
            }
        }
        let points = grid.map { $0! }
        let sub = subdivisions
        let vertexWidth = (width - 1) * sub, vertexHeight = (height - 1) * sub
        let invTH = 1 / Float((sub - 1) * (width - 1))
        let invTW = 1 / Float((sub - 1) * (height - 1))
        let powers = (0..<sub).map { i -> SIMD4<Float> in
            let norm = Float(i) / Float(sub - 1)
            return SIMD4(norm * norm * norm, norm * norm, norm, 1)
        }
        var vertices = [SIMD4<Float>](repeating: .zero, count: vertexWidth * vertexHeight)
        for x in 0..<(width - 1) {
            for y in 0..<(height - 1) {
                let p00 = points[x + y * width], p01 = points[x + (y + 1) * width]
                let p10 = points[x + 1 + y * width], p11 = points[x + 1 + (y + 1) * width]
                func coefficients(_ axis: Int) -> simd_float4x4 {
                    let m = simd_float4x4(columns: (
                        SIMD4(p00.location[axis], p01.location[axis], p00.vTangent[axis], p01.vTangent[axis]),
                        SIMD4(p10.location[axis], p11.location[axis], p10.vTangent[axis], p11.vTangent[axis]),
                        SIMD4(p00.uTangent[axis], p01.uTangent[axis], 0, 0),
                        SIMD4(p10.uTangent[axis], p11.uTangent[axis], 0, 0)))
                    return hermite.transpose * m.transpose * hermite
                }
                let accX = coefficients(0), accY = coefficients(1)
                let sX = Float(x) / Float(width - 1), sY = Float(y) / Float(height - 1)
                for u in 0..<sub {
                    let ux = accX * powers[u], uy = accY * powers[u]
                    let row = y * sub + u
                    for v in 0..<sub {
                        let column = x * sub + v
                        vertices[row + column * vertexWidth] = SIMD4(
                            simd_dot(powers[v], ux), simd_dot(powers[v], uy),
                            sX + Float(v) * invTH, 1 - sY - Float(u) * invTW)
                    }
                }
            }
        }
        var indices: [UInt32] = []
        indices.reserveCapacity((vertexWidth - 1) * (vertexHeight - 1) * 6)
        for y in 0..<(vertexHeight - 1) {
            for x in 0..<(vertexWidth - 1) {
                let a = UInt32(y * vertexWidth + x), b = a + 1
                let c = UInt32((y + 1) * vertexWidth + x), d = c + 1
                indices += [a, b, c, b, d, c]
            }
        }
        return Geometry(vertices: vertices, indices: indices)
    }

    // MARK: Presets

    static let presets: [Preset] = [
        Preset(width: 5, height: 5, points: [
            .init(0, 0, -1, -1, 0, 0, 1, 1),
            .init(1, 0, -0.5, -1, 0, 0, 1, 1),
            .init(2, 0, 0, -1, 0, 0, 1, 1),
            .init(3, 0, 0.5, -1, 0, 0, 1, 1),
            .init(4, 0, 1, -1, 0, 0, 1, 1),
            .init(0, 1, -1, -0.5, 0, 0, 1, 1),
            .init(1, 1, -0.5, -0.5, 0, 0, 1, 1),
            .init(2, 1, -0.0052029684413368305, -0.6131420587090777, 0, 0, 1, 1),
            .init(3, 1, 0.5884227308309977, -0.3990805107556692, 0, 0, 1, 1),
            .init(4, 1, 1, -0.5, 0, 0, 1, 1),
            .init(0, 2, -1, 0, 0, 0, 1, 1),
            .init(1, 2, -0.4210024670505933, -0.11895058380429502, 0, 0, 1, 1),
            .init(2, 2, -0.1019613423315412, -0.023812118047224606, 0, -47, 0.629, 0.849),
            .init(3, 2, 0.40275125660925437, -0.06345314544600389, 0, 0, 1, 1),
            .init(4, 2, 1, 0, 0, 0, 1, 1),
            .init(0, 3, -1, 0.5, 0, 0, 1, 1),
            .init(1, 3, 0.06801958477287173, 0.5205913248960121, -31, -45, 1, 1),
            .init(2, 3, 0.21446469120128908, 0.29331610114301043, 6, -56, 0.566, 1.321),
            .init(3, 3, 0.5, 0.5, 0, 0, 1, 1),
            .init(4, 3, 1, 0.5, 0, 0, 1, 1),
            .init(0, 4, -1, 1, 0, 0, 1, 1),
            .init(1, 4, -0.31378372841550195, 1, 0, 0, 1, 1),
            .init(2, 4, 0.26153633255328046, 1, 0, 0, 1, 1),
            .init(3, 4, 0.5, 1, 0, 0, 1, 1),
            .init(4, 4, 1, 1, 0, 0, 1, 1),
        ]),
        Preset(width: 4, height: 4, points: [
            .init(0, 0, -1, -1, 0, 0, 1, 1),
            .init(1, 0, -0.33333333333333337, -1, 0, 0, 1, 1),
            .init(2, 0, 0.33333333333333326, -1, 0, 0, 1, 1),
            .init(3, 0, 1, -1, 0, 0, 1, 1),
            .init(0, 1, -1, -0.04495399932657351, 0, 0, 1, 1),
            .init(1, 1, -0.24056117520129328, -0.22465999020104, 0, 0, 1, 1),
            .init(2, 1, 0.334758885767489, -0.00531297192779423, 0, 0, 1, 1),
            .init(3, 1, 0.9989920470678106, -0.3382976020775408, 8, 0, 0.566, 1.792),
            .init(0, 2, -1, 0.33333333333333326, 0, 0, 1, 1),
            .init(1, 2, -0.3425497314639411, -0.000027501607956947893, 0, 0, 1, 1),
            .init(2, 2, 0.3321437945812673, 0.1981776353859399, 0, 0, 1, 1),
            .init(3, 2, 1, 0.0766118180296832, 0, 0, 1, 1),
            .init(0, 3, -1, 1, 0, 0, 1, 1),
            .init(1, 3, -0.33333333333333337, 1, 0, 0, 1, 1),
            .init(2, 3, 0.33333333333333326, 1, 0, 0, 1, 1),
            .init(3, 3, 1, 1, 0, 0, 1, 1),
        ]),
        Preset(width: 4, height: 4, points: [
            .init(0, 0, -1, -1, 0, 0, 1, 2.075),
            .init(1, 0, -0.33333333333333337, -1, 0, 0, 1, 1),
            .init(2, 0, 0.33333333333333326, -1, 0, 0, 1, 1),
            .init(3, 0, 1, -1, 0, 0, 1, 1),
            .init(0, 1, -1, -0.4545779491139603, 0, 0, 1, 1),
            .init(1, 1, -0.33333333333333337, -0.33333333333333337, 0, 0, 1, 1),
            .init(2, 1, 0.0889403142626457, -0.6025711180694033, -32, 45, 1, 1),
            .init(3, 1, 1, -0.33333333333333337, 0, 0, 1, 1),
            .init(0, 2, -1, -0.07402408608567845, 1, 0, 1, 0.094),
            .init(1, 2, -0.2719422694359541, 0.09775369930903222, 25, -18, 1.321, 0),
            .init(2, 2, 0.19877414408395877, 0.4307383294587789, 48, -40, 0.755, 0.975),
            .init(3, 2, 1, 0.33333333333333326, -37, 0, 1, 1),
            .init(0, 3, -1, 1, 0, 0, 1, 1),
            .init(1, 3, -0.33333333333333337, 1, 0, 0, 1, 1),
            .init(2, 3, 0.5125850864305672, 1, -20, -18, 0, 1.604),
            .init(3, 3, 1, 1, 0, 0, 1, 1),
        ]),
        Preset(width: 5, height: 5, points: [
            .init(0, 0, -1, -1, 0, 0, 1, 1),
            .init(1, 0, -0.4501953125, -1, 0, 55, 1, 2.075),
            .init(2, 0, 0.1953125, -1, 0, 0, 1, 1),
            .init(3, 0, 0.4580078125, -1, 0, -25, 1, 1),
            .init(4, 0, 1, -1, 0, 0, 1, 1),
            .init(0, 1, -1, -0.2514475377525607, -16, 0, 2.327, 0.943),
            .init(1, 1, -0.55859375, -0.6609325945787148, 47, 0, 2.358, 0.377),
            .init(2, 1, 0.232421875, -0.5244375756366635, -66, -25, 1.855, 1.164),
            .init(3, 1, 0.685546875, -0.3753706470552125, 0, 0, 1, 1),
            .init(4, 1, 1, -0.6699125300354287, 0, 0, 1, 1),
            .init(0, 2, -1, 0.035910396862284255, 0, 0, 1, 1),
            .init(1, 2, -0.4921875, 0.005378616309457018, 90, 23, 1, 1.981),
            .init(2, 2, 0.021484375, -0.1365043639066228, 0, 42, 1, 1),
            .init(3, 2, 0.4765625, 0.05925822904974043, -30, 0, 1.95, 0.44),
            .init(4, 2, 1, 0.251428847823418, 0, 0, 1, 1),
            .init(0, 3, -1, 0.6968336464764276, -68, 0, 1, 0.786),
            .init(1, 3, -0.6904296875, 0.5890744209958608, -68, 0, 1, 1),
            .init(2, 3, 0.1845703125, 0.3879238667654693, 61, 0, 1, 1),
            .init(3, 3, 0.60546875, 0.4633553246018661, -47, -59, 0.849, 1.73),
            .init(4, 3, 1, 0.6214021886400309, -33, 0, 0.377, 1.604),
            .init(0, 4, -1, 1, 0, 0, 1, 1),
            .init(1, 4, -0.5, 1, 0, -73, 1, 1),
            .init(2, 4, -0.3271484375, 1, 0, -24, 0.314, 2.704),
            .init(3, 4, 0.5, 1, 0, 0, 1, 1),
            .init(4, 4, 1, 1, 0, 0, 1, 1),
        ]),
        Preset(width: 5, height: 5, points: [
            .init(0, 0, -1, -1, 0, 0, 1, 1),
            .init(1, 0, -0.6393, -1, 0, 0, 1, 2.3884),
            .init(2, 0, 0, -1, 0, 0, 1, 1),
            .init(3, 0, 0.5, -1, 0, 0, 1, 1),
            .init(4, 0, 1, -1, 0, 0, 1, 1),
            .init(0, 1, -1, -0.2301, 0, 0, 1, 1),
            .init(1, 1, -0.6934, -0.331, 0, -0.7188, 1, 1.063),
            .init(2, 1, -0.0082, -0.6814, -0.2583, 0, 1.0964, 1),
            .init(3, 1, 0.5836, -0.531, 0.7029, 0, 1.5466, 1),
            .init(4, 1, 1, -0.6407, 0, 0, 1, 1),
            .init(0, 2, -1, 0.2973, 0, 0, 1.8352, 1),
            .init(1, 2, -0.4082, 0.0602, 0, 0, 1, 1),
            .init(2, 2, -0.1803, -0.3646, -0.2998, 0, 1.1513, 1),
            .init(3, 2, 0.477, -0.1027, 0.8903, -0.1882, 1.0807, 0.8551),
            .init(4, 2, 1, -0.2973, 0, 0, 1, 1),
            .init(0, 3, -1, 0.7628, 0, 0, 2.3868, 1),
            .init(1, 3, -0.2525, 0.4814, -0.8406, -1.6199, 1.4093, 1.2215),
            .init(2, 3, 0.3607, 0.2814, -1.0713, -0.0529, 1.0025, 0.7611),
            .init(3, 3, 0.4885, 0.623, 0, 0.8184, 1, 1.2876),
            .init(4, 3, 1, 0.5, 0, 0, 1, 1),
            .init(0, 4, -1, 1, 0, 0, 1, 1),
            .init(1, 4, -0.4033, 1, 0, 0, 1, 1),
            .init(2, 4, 0.2672, 1, 0, 0, 1, 1),
            .init(3, 4, 0.5967, 1, 0, 0, 1, 1),
            .init(4, 4, 1, 1, 0, 0, 1, 1),
        ]),
        Preset(width: 5, height: 5, points: [
            .init(0, 0, -1, -1, 0, 0, 1, 1),
            .init(1, 0, -0.2197, -1, 0, 0, 1, 1),
            .init(2, 0, 0.0197, -1, 0, 0, 1, 1),
            .init(3, 0, 0.8033, -1, 0, 0, 1, 1),
            .init(4, 0, 1, -1, 0, 0, 1, 1),
            .init(0, 1, -1, -0.5451, 0, 0, 1, 1),
            .init(1, 1, -0.4885, -0.4035, -1.0246, -0.2268, 1.1936, 0.8005),
            .init(2, 1, -0.1213, -0.2867, 0, -0.6981, 1, 0.809),
            .init(3, 1, 0.3246, -0.5628, 0, -1.2188, 1, 1.044),
            .init(4, 1, 1, -0.3292, 0, 0, 1, 1),
            .init(0, 2, -1, 0.1416, 0, 0, 1, 1),
            .init(1, 2, -0.341, -0.0142, 0, -0.4004, 1, 1.1293),
            .init(2, 2, -0.0393, -0.023, 0.2915, -0.373, 1.044, 0.9879),
            .init(3, 2, 0.3148, -0.0673, -0.7853, -0.8962, 1.4709, 1.0247),
            .init(4, 2, 1, 0.1912, 0, 0, 1, 1),
            .init(0, 3, -1, 0.5, 0, 0, 1, 1),
            .init(1, 3, -0.2689, 0.2743, 0.3404, -0.5248, 1.0184, 0.4391),
            .init(2, 3, 0.0721, 0.269, 0.5302, 0.1244, 0.6723, 0.3225),
            .init(3, 3, 0.4148, 0.3894, -0.6977, -0.6783, 0.8094, 0.9247),
            .init(4, 3, 1, 0.446, 0, 0, 1, 1),
            .init(0, 4, -1, 1, 0, 0, 1, 1),
            .init(1, 4, -0.7311, 1, 0, 0, 1, 1),
            .init(2, 4, 0.323, 1, 0, 0, 1, 1),
            .init(3, 4, 0.6393, 1, 0, 0, 1, 1),
            .init(4, 4, 1, 1, 0, 0, 1, 1),
        ]),
    ]
}
