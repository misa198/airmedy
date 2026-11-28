package me.misa198.airmedy.ui.navigation

import kotlin.math.cos
import kotlin.math.floor
import kotlin.math.sin
import kotlin.math.sqrt

/**
 * Mesh layouts for the Mesh gradient living artwork: control-point presets, a random control-point
 * generator, and bicubic Hermite tessellation. Ported from the macOS `LivingArtworkMesh`.
 */
internal object LivingArtworkMesh {
    /** Rotations are in degrees; scales multiply the default tangent length. */
    data class ControlPoint(
        val cx: Int, val cy: Int,
        val x: Double, val y: Double,
        val ur: Double = 0.0, val vr: Double = 0.0, val up: Double = 1.0, val vp: Double = 1.0,
    )

    data class Preset(val width: Int, val height: Int, val points: List<ControlPoint>)

    /** Interleaved `[x, y, u, v]` vertices (clip space, y up; uv with a top-left origin) plus triangle indices. */
    class Geometry(val vertices: FloatArray, val indices: IntArray) {
        val vertexCount: Int get() = vertices.size / 4
    }

    const val SUBDIVISIONS = 50

    /** A generated 6×6 layout 20% of the time, otherwise a random preset. */
    fun chooseControlPoints(random: () -> Double = { kotlin.random.Random.nextDouble() }): Preset =
        if (random() > 0.8) generateControlPoints(6, 6, random)
        else presets[(random() * presets.size).toInt()]

    // Generator

    private fun smoothstep(edge0: Double, edge1: Double, x: Double): Double {
        val t = ((x - edge0) / (edge1 - edge0)).coerceIn(0.0, 1.0)
        return t * t * (3 - 2 * t)
    }

    private fun fract(x: Double): Double = x - floor(x)

    private fun noise(x: Double, y: Double): Double = fract(sin(x * 12.9898 + y * 78.233) * 43758.5453)

    private fun smoothNoise(x: Double, y: Double): Double {
        val x0 = floor(x)
        val y0 = floor(y)
        val xf = x - x0
        val yf = y - y0
        val u = xf * xf * (3 - 2 * xf)
        val v = yf * yf * (3 - 2 * yf)
        val nx0 = noise(x0, y0) * (1 - u) + noise(x0 + 1, y0) * u
        val nx1 = noise(x0, y0 + 1) * (1 - u) + noise(x0 + 1, y0 + 1) * u
        return nx0 * (1 - v) + nx1 * v
    }

    private fun noiseGradient(x: Double, y: Double, epsilon: Double = 0.001): Pair<Double, Double> {
        val dx = (smoothNoise(x + epsilon, y) - smoothNoise(x - epsilon, y)) / (2 * epsilon)
        val dy = (smoothNoise(x, y + epsilon) - smoothNoise(x, y - epsilon)) / (2 * epsilon)
        val length = sqrt(dx * dx + dy * dy)
        val divisor = if (length == 0.0 || length.isNaN()) 1.0 else length
        return dx / divisor to dy / divisor
    }

    /** Draws random values in a fixed order, so a seeded sequence is reproducible. */
    fun generateControlPoints(width: Int, height: Int, random: () -> Double): Preset {
        val w = width
        val h = height
        fun range(lower: Double, upper: Double) = random() * (upper - lower) + lower
        val variationFraction = range(0.4, 0.6)
        val normalOffset = range(0.3, 0.6)
        val blendFactor = 0.8
        val smoothIterations = floor(range(3.0, 5.0)).toInt()
        val smoothFactor = range(0.2, 0.3)
        val smoothModifier = range(-0.1, -0.05)
        val dx = if (w == 1) 0.0 else 2.0 / (w - 1)
        val dy = if (h == 1) 0.0 else 2.0 / (h - 1)
        val points = ArrayList<ControlPoint>(w * h)
        for (j in 0 until h) {
            for (i in 0 until w) {
                val baseX = (if (w == 1) 0.0 else i.toDouble() / (w - 1)) * 2 - 1
                val baseY = (if (h == 1) 0.0 else j.toDouble() / (h - 1)) * 2 - 1
                val isBorder = i == 0 || i == w - 1 || j == 0 || j == h - 1
                val pertX = if (isBorder) 0.0 else range(-variationFraction * dx, variationFraction * dx)
                val pertY = if (isBorder) 0.0 else range(-variationFraction * dy, variationFraction * dy)
                var x = baseX + pertX
                var y = baseY + pertY
                val ur = if (isBorder) 0.0 else range(-60.0, 60.0)
                val vr = if (isBorder) 0.0 else range(-60.0, 60.0)
                val up = if (isBorder) 1.0 else range(0.8, 1.2)
                val vp = if (isBorder) 1.0 else range(0.8, 1.2)
                if (!isBorder) {
                    val uNorm = (baseX + 1) / 2
                    val vNorm = (baseY + 1) / 2
                    val (nx, ny) = noiseGradient(uNorm, vNorm)
                    val weight = smoothstep(0.0, 1.0, minOf(uNorm, 1 - uNorm, minOf(vNorm, 1 - vNorm)))
                    val offsetX = nx * normalOffset * weight
                    val offsetY = ny * normalOffset * weight
                    x = x * (1 - blendFactor) + (x + offsetX) * blendFactor
                    y = y * (1 - blendFactor) + (y + offsetY) * blendFactor
                }
                points += ControlPoint(i, j, x, y, ur, vr, up, vp)
            }
        }
        smoothify(points, w, h, smoothIterations, smoothFactor, smoothModifier)
        return Preset(w, h, points)
    }

    private fun smoothify(
        points: MutableList<ControlPoint>, w: Int, h: Int,
        iterations: Int, factor: Double, modifier: Double,
    ) {
        val kernel = arrayOf(doubleArrayOf(1.0, 2.0, 1.0), doubleArrayOf(2.0, 4.0, 2.0), doubleArrayOf(1.0, 2.0, 1.0))
        var f = factor
        repeat(maxOf(iterations, 0)) {
            val next = points.toMutableList()
            for (j in 1 until maxOf(h - 1, 1)) {
                for (i in 1 until maxOf(w - 1, 1)) {
                    var sx = 0.0; var sy = 0.0; var sur = 0.0; var svr = 0.0; var sup = 0.0; var svp = 0.0
                    for (dj in -1..1) {
                        for (di in -1..1) {
                            val weight = kernel[dj + 1][di + 1]
                            val neighbor = points[(j + dj) * w + i + di]
                            sx += neighbor.x * weight
                            sy += neighbor.y * weight
                            sur += neighbor.ur * weight
                            svr += neighbor.vr * weight
                            sup += neighbor.up * weight
                            svp += neighbor.vp * weight
                        }
                    }
                    val current = points[j * w + i]
                    fun blend(value: Double, total: Double) = value * (1 - f) + total / 16 * f
                    next[j * w + i] = ControlPoint(
                        i, j, blend(current.x, sx), blend(current.y, sy), blend(current.ur, sur),
                        blend(current.vr, svr), blend(current.up, sup), blend(current.vp, svp),
                    )
                }
            }
            for (index in points.indices) points[index] = next[index]
            f = (f + modifier).coerceIn(0.0, 1.0)
        }
    }

    // Tessellation

    /** Row-major Hermite basis; the macOS column-major matrix transposed. */
    private val hermite = floatArrayOf(
        2f, -3f, 0f, 1f,
        -2f, 3f, 0f, 0f,
        1f, -2f, 1f, 0f,
        1f, -1f, 0f, 0f,
    )

    private fun transpose(m: FloatArray) = FloatArray(16) { m[(it % 4) * 4 + it / 4] }

    private fun multiply(a: FloatArray, b: FloatArray) = FloatArray(16) { index ->
        val r = index / 4
        val c = index % 4
        var sum = 0f
        for (k in 0 until 4) sum += a[r * 4 + k] * b[k * 4 + c]
        sum
    }

    private class MeshPoint(
        val x: Float, val y: Float,
        val ux: Float, val uy: Float,
        val vx: Float, val vy: Float,
    ) {
        fun location(axis: Int) = if (axis == 0) x else y
        fun uTangent(axis: Int) = if (axis == 0) ux else uy
        fun vTangent(axis: Int) = if (axis == 0) vx else vy
    }

    /** Tessellates a layout with 50 subdivisions per patch. */
    fun geometry(preset: Preset): Geometry {
        val width = preset.width
        val height = preset.height
        require(width >= 2 && height >= 2 && preset.points.size == width * height)
        val uPower = 2.0 / (width - 1)
        val vPower = 2.0 / (height - 1)
        val grid = arrayOfNulls<MeshPoint>(width * height)
        for (point in preset.points) {
            val uRot = point.ur * Math.PI / 180
            val vRot = point.vr * Math.PI / 180
            val uScale = uPower * point.up
            val vScale = vPower * point.vp
            grid[point.cx + point.cy * width] = MeshPoint(
                point.x.toFloat(), point.y.toFloat(),
                (cos(uRot) * uScale).toFloat(), (sin(uRot) * uScale).toFloat(),
                (-sin(vRot) * vScale).toFloat(), (cos(vRot) * vScale).toFloat(),
            )
        }
        // Points a preset omits keep an even grid with default tangents.
        for (y in 0 until height) {
            for (x in 0 until width) {
                if (grid[x + y * width] == null) {
                    grid[x + y * width] = MeshPoint(
                        (x.toDouble() / (width - 1) * 2 - 1).toFloat(), (y.toDouble() / (height - 1) * 2 - 1).toFloat(),
                        uPower.toFloat(), 0f, 0f, vPower.toFloat(),
                    )
                }
            }
        }
        val points = grid.requireNoNulls()
        val sub = SUBDIVISIONS
        val vertexWidth = (width - 1) * sub
        val vertexHeight = (height - 1) * sub
        val invTH = 1f / ((sub - 1) * (width - 1)).toFloat()
        val invTW = 1f / ((sub - 1) * (height - 1)).toFloat()
        val powers = Array(sub) { i ->
            val norm = i.toFloat() / (sub - 1).toFloat()
            floatArrayOf(norm * norm * norm, norm * norm, norm, 1f)
        }
        val hermiteT = transpose(hermite)
        val vertices = FloatArray(vertexWidth * vertexHeight * 4)
        for (x in 0 until width - 1) {
            for (y in 0 until height - 1) {
                val p00 = points[x + y * width]
                val p01 = points[x + (y + 1) * width]
                val p10 = points[x + 1 + y * width]
                val p11 = points[x + 1 + (y + 1) * width]
                fun coefficients(axis: Int): FloatArray {
                    // Row-major form of the macOS column-major patch matrix.
                    val m = floatArrayOf(
                        p00.location(axis), p10.location(axis), p00.uTangent(axis), p10.uTangent(axis),
                        p01.location(axis), p11.location(axis), p01.uTangent(axis), p11.uTangent(axis),
                        p00.vTangent(axis), p10.vTangent(axis), 0f, 0f,
                        p01.vTangent(axis), p11.vTangent(axis), 0f, 0f,
                    )
                    return multiply(multiply(hermiteT, transpose(m)), hermite)
                }
                val accX = coefficients(0)
                val accY = coefficients(1)
                val sX = x.toFloat() / (width - 1).toFloat()
                val sY = y.toFloat() / (height - 1).toFloat()
                for (u in 0 until sub) {
                    val pu = powers[u]
                    val ux = FloatArray(4) { r -> accX[r * 4] * pu[0] + accX[r * 4 + 1] * pu[1] + accX[r * 4 + 2] * pu[2] + accX[r * 4 + 3] * pu[3] }
                    val uy = FloatArray(4) { r -> accY[r * 4] * pu[0] + accY[r * 4 + 1] * pu[1] + accY[r * 4 + 2] * pu[2] + accY[r * 4 + 3] * pu[3] }
                    val row = y * sub + u
                    for (v in 0 until sub) {
                        val pv = powers[v]
                        val column = x * sub + v
                        val offset = (row + column * vertexWidth) * 4
                        vertices[offset] = pv[0] * ux[0] + pv[1] * ux[1] + pv[2] * ux[2] + pv[3] * ux[3]
                        vertices[offset + 1] = pv[0] * uy[0] + pv[1] * uy[1] + pv[2] * uy[2] + pv[3] * uy[3]
                        vertices[offset + 2] = sX + v.toFloat() * invTH
                        vertices[offset + 3] = 1f - sY - u.toFloat() * invTW
                    }
                }
            }
        }
        val indices = IntArray((vertexWidth - 1) * (vertexHeight - 1) * 6)
        var cursor = 0
        for (y in 0 until vertexHeight - 1) {
            for (x in 0 until vertexWidth - 1) {
                val a = y * vertexWidth + x
                val b = a + 1
                val c = (y + 1) * vertexWidth + x
                val d = c + 1
                indices[cursor++] = a; indices[cursor++] = b; indices[cursor++] = c
                indices[cursor++] = b; indices[cursor++] = d; indices[cursor++] = c
            }
        }
        return Geometry(vertices, indices)
    }

    // Presets

    val presets: List<Preset> = listOf(
        Preset(5, 5, listOf(
            ControlPoint(0, 0, -1.0, -1.0, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(1, 0, -0.5, -1.0, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(2, 0, 0.0, -1.0, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(3, 0, 0.5, -1.0, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(4, 0, 1.0, -1.0, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(0, 1, -1.0, -0.5, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(1, 1, -0.5, -0.5, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(2, 1, -0.0052029684413368305, -0.6131420587090777, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(3, 1, 0.5884227308309977, -0.3990805107556692, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(4, 1, 1.0, -0.5, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(0, 2, -1.0, 0.0, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(1, 2, -0.4210024670505933, -0.11895058380429502, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(2, 2, -0.1019613423315412, -0.023812118047224606, 0.0, -47.0, 0.629, 0.849),
            ControlPoint(3, 2, 0.40275125660925437, -0.06345314544600389, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(4, 2, 1.0, 0.0, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(0, 3, -1.0, 0.5, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(1, 3, 0.06801958477287173, 0.5205913248960121, -31.0, -45.0, 1.0, 1.0),
            ControlPoint(2, 3, 0.21446469120128908, 0.29331610114301043, 6.0, -56.0, 0.566, 1.321),
            ControlPoint(3, 3, 0.5, 0.5, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(4, 3, 1.0, 0.5, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(0, 4, -1.0, 1.0, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(1, 4, -0.31378372841550195, 1.0, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(2, 4, 0.26153633255328046, 1.0, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(3, 4, 0.5, 1.0, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(4, 4, 1.0, 1.0, 0.0, 0.0, 1.0, 1.0),
        )),
        Preset(4, 4, listOf(
            ControlPoint(0, 0, -1.0, -1.0, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(1, 0, -0.33333333333333337, -1.0, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(2, 0, 0.33333333333333326, -1.0, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(3, 0, 1.0, -1.0, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(0, 1, -1.0, -0.04495399932657351, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(1, 1, -0.24056117520129328, -0.22465999020104, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(2, 1, 0.334758885767489, -0.00531297192779423, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(3, 1, 0.9989920470678106, -0.3382976020775408, 8.0, 0.0, 0.566, 1.792),
            ControlPoint(0, 2, -1.0, 0.33333333333333326, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(1, 2, -0.3425497314639411, -0.000027501607956947893, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(2, 2, 0.3321437945812673, 0.1981776353859399, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(3, 2, 1.0, 0.0766118180296832, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(0, 3, -1.0, 1.0, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(1, 3, -0.33333333333333337, 1.0, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(2, 3, 0.33333333333333326, 1.0, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(3, 3, 1.0, 1.0, 0.0, 0.0, 1.0, 1.0),
        )),
        Preset(4, 4, listOf(
            ControlPoint(0, 0, -1.0, -1.0, 0.0, 0.0, 1.0, 2.075),
            ControlPoint(1, 0, -0.33333333333333337, -1.0, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(2, 0, 0.33333333333333326, -1.0, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(3, 0, 1.0, -1.0, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(0, 1, -1.0, -0.4545779491139603, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(1, 1, -0.33333333333333337, -0.33333333333333337, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(2, 1, 0.0889403142626457, -0.6025711180694033, -32.0, 45.0, 1.0, 1.0),
            ControlPoint(3, 1, 1.0, -0.33333333333333337, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(0, 2, -1.0, -0.07402408608567845, 1.0, 0.0, 1.0, 0.094),
            ControlPoint(1, 2, -0.2719422694359541, 0.09775369930903222, 25.0, -18.0, 1.321, 0.0),
            ControlPoint(2, 2, 0.19877414408395877, 0.4307383294587789, 48.0, -40.0, 0.755, 0.975),
            ControlPoint(3, 2, 1.0, 0.33333333333333326, -37.0, 0.0, 1.0, 1.0),
            ControlPoint(0, 3, -1.0, 1.0, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(1, 3, -0.33333333333333337, 1.0, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(2, 3, 0.5125850864305672, 1.0, -20.0, -18.0, 0.0, 1.604),
            ControlPoint(3, 3, 1.0, 1.0, 0.0, 0.0, 1.0, 1.0),
        )),
        Preset(5, 5, listOf(
            ControlPoint(0, 0, -1.0, -1.0, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(1, 0, -0.4501953125, -1.0, 0.0, 55.0, 1.0, 2.075),
            ControlPoint(2, 0, 0.1953125, -1.0, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(3, 0, 0.4580078125, -1.0, 0.0, -25.0, 1.0, 1.0),
            ControlPoint(4, 0, 1.0, -1.0, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(0, 1, -1.0, -0.2514475377525607, -16.0, 0.0, 2.327, 0.943),
            ControlPoint(1, 1, -0.55859375, -0.6609325945787148, 47.0, 0.0, 2.358, 0.377),
            ControlPoint(2, 1, 0.232421875, -0.5244375756366635, -66.0, -25.0, 1.855, 1.164),
            ControlPoint(3, 1, 0.685546875, -0.3753706470552125, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(4, 1, 1.0, -0.6699125300354287, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(0, 2, -1.0, 0.035910396862284255, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(1, 2, -0.4921875, 0.005378616309457018, 90.0, 23.0, 1.0, 1.981),
            ControlPoint(2, 2, 0.021484375, -0.1365043639066228, 0.0, 42.0, 1.0, 1.0),
            ControlPoint(3, 2, 0.4765625, 0.05925822904974043, -30.0, 0.0, 1.95, 0.44),
            ControlPoint(4, 2, 1.0, 0.251428847823418, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(0, 3, -1.0, 0.6968336464764276, -68.0, 0.0, 1.0, 0.786),
            ControlPoint(1, 3, -0.6904296875, 0.5890744209958608, -68.0, 0.0, 1.0, 1.0),
            ControlPoint(2, 3, 0.1845703125, 0.3879238667654693, 61.0, 0.0, 1.0, 1.0),
            ControlPoint(3, 3, 0.60546875, 0.4633553246018661, -47.0, -59.0, 0.849, 1.73),
            ControlPoint(4, 3, 1.0, 0.6214021886400309, -33.0, 0.0, 0.377, 1.604),
            ControlPoint(0, 4, -1.0, 1.0, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(1, 4, -0.5, 1.0, 0.0, -73.0, 1.0, 1.0),
            ControlPoint(2, 4, -0.3271484375, 1.0, 0.0, -24.0, 0.314, 2.704),
            ControlPoint(3, 4, 0.5, 1.0, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(4, 4, 1.0, 1.0, 0.0, 0.0, 1.0, 1.0),
        )),
        Preset(5, 5, listOf(
            ControlPoint(0, 0, -1.0, -1.0, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(1, 0, -0.6393, -1.0, 0.0, 0.0, 1.0, 2.3884),
            ControlPoint(2, 0, 0.0, -1.0, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(3, 0, 0.5, -1.0, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(4, 0, 1.0, -1.0, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(0, 1, -1.0, -0.2301, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(1, 1, -0.6934, -0.331, 0.0, -0.7188, 1.0, 1.063),
            ControlPoint(2, 1, -0.0082, -0.6814, -0.2583, 0.0, 1.0964, 1.0),
            ControlPoint(3, 1, 0.5836, -0.531, 0.7029, 0.0, 1.5466, 1.0),
            ControlPoint(4, 1, 1.0, -0.6407, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(0, 2, -1.0, 0.2973, 0.0, 0.0, 1.8352, 1.0),
            ControlPoint(1, 2, -0.4082, 0.0602, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(2, 2, -0.1803, -0.3646, -0.2998, 0.0, 1.1513, 1.0),
            ControlPoint(3, 2, 0.477, -0.1027, 0.8903, -0.1882, 1.0807, 0.8551),
            ControlPoint(4, 2, 1.0, -0.2973, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(0, 3, -1.0, 0.7628, 0.0, 0.0, 2.3868, 1.0),
            ControlPoint(1, 3, -0.2525, 0.4814, -0.8406, -1.6199, 1.4093, 1.2215),
            ControlPoint(2, 3, 0.3607, 0.2814, -1.0713, -0.0529, 1.0025, 0.7611),
            ControlPoint(3, 3, 0.4885, 0.623, 0.0, 0.8184, 1.0, 1.2876),
            ControlPoint(4, 3, 1.0, 0.5, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(0, 4, -1.0, 1.0, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(1, 4, -0.4033, 1.0, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(2, 4, 0.2672, 1.0, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(3, 4, 0.5967, 1.0, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(4, 4, 1.0, 1.0, 0.0, 0.0, 1.0, 1.0),
        )),
        Preset(5, 5, listOf(
            ControlPoint(0, 0, -1.0, -1.0, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(1, 0, -0.2197, -1.0, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(2, 0, 0.0197, -1.0, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(3, 0, 0.8033, -1.0, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(4, 0, 1.0, -1.0, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(0, 1, -1.0, -0.5451, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(1, 1, -0.4885, -0.4035, -1.0246, -0.2268, 1.1936, 0.8005),
            ControlPoint(2, 1, -0.1213, -0.2867, 0.0, -0.6981, 1.0, 0.809),
            ControlPoint(3, 1, 0.3246, -0.5628, 0.0, -1.2188, 1.0, 1.044),
            ControlPoint(4, 1, 1.0, -0.3292, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(0, 2, -1.0, 0.1416, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(1, 2, -0.341, -0.0142, 0.0, -0.4004, 1.0, 1.1293),
            ControlPoint(2, 2, -0.0393, -0.023, 0.2915, -0.373, 1.044, 0.9879),
            ControlPoint(3, 2, 0.3148, -0.0673, -0.7853, -0.8962, 1.4709, 1.0247),
            ControlPoint(4, 2, 1.0, 0.1912, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(0, 3, -1.0, 0.5, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(1, 3, -0.2689, 0.2743, 0.3404, -0.5248, 1.0184, 0.4391),
            ControlPoint(2, 3, 0.0721, 0.269, 0.5302, 0.1244, 0.6723, 0.3225),
            ControlPoint(3, 3, 0.4148, 0.3894, -0.6977, -0.6783, 0.8094, 0.9247),
            ControlPoint(4, 3, 1.0, 0.446, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(0, 4, -1.0, 1.0, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(1, 4, -0.7311, 1.0, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(2, 4, 0.323, 1.0, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(3, 4, 0.6393, 1.0, 0.0, 0.0, 1.0, 1.0),
            ControlPoint(4, 4, 1.0, 1.0, 0.0, 0.0, 1.0, 1.0),
        )),
    )
}
