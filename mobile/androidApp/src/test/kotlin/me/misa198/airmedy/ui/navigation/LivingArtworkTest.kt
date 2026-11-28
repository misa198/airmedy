package me.misa198.airmedy.ui.navigation

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.cos
import kotlin.math.sqrt

/** Expected values come from the macOS `LivingArtworkTests` and `BlurredArtworkTests`. */
class LivingArtworkTest {
    private fun assertVertex(geometry: LivingArtworkMesh.Geometry, index: Int, vararg expected: Double) {
        for (lane in 0 until 4) {
            assertEquals("vertex $index lane $lane", expected[lane], geometry.vertices[index * 4 + lane].toDouble(), 2e-5)
        }
    }

    @Test fun presetMeshTessellation() {
        assertEquals(6, LivingArtworkMesh.presets.size)
        val first = LivingArtworkMesh.geometry(LivingArtworkMesh.presets[0])
        assertEquals(40_000, first.vertexCount)
        assertEquals(199 * 199 * 6, first.indices.size)
        assertEquals(listOf(0, 1, 200, 1, 201, 200), first.indices.take(6))
        assertVertex(first, 0, -1.0, -1.0, 0.0, 1.0)
        assertVertex(first, 1, -1.0, -0.9897959232330322, 0.0, 0.9948979616165161)
        assertVertex(first, 1234, -0.9387755393981934, -0.6530612111091614, 0.030612245202064514, 0.8265306353569031)
        assertVertex(first, 20013, -0.000904346932657063, -0.8870126008987427, 0.5, 0.9336734414100647)
        assertVertex(first, 39999, 1.0, 1.0, 1.0, 0.0)

        val small = LivingArtworkMesh.geometry(LivingArtworkMesh.presets[1])
        assertEquals(22_500, small.vertexCount)
        assertVertex(small, 77, -1.0, 0.1562100052833557, 0.0, 0.4829931855201721)
        assertVertex(small, 11263, 0.014746138826012611, -0.7845941185951233, 0.5034013390541077, 0.9115646481513977)

        val rotated = LivingArtworkMesh.geometry(LivingArtworkMesh.presets[3])
        assertVertex(rotated, 1234, -0.9003151655197144, -0.4993577003479004, 0.030612245202064514, 0.8265306353569031)
        assertVertex(rotated, 20013, 0.1890430450439453, -0.8730151653289795, 0.5, 0.9336734414100647)
        assertVertex(rotated, 39949, 1.000000238418579, 0.6214021444320679, 1.0, 0.25)
    }

    @Test fun generatedControlPointsForASeededSequence() {
        var draws = 0
        val preset = LivingArtworkMesh.generateControlPoints(6, 6) {
            draws += 1
            (draws * 0.6180339887498949) % 1.0
        }
        assertEquals(36, preset.points.size)
        val expected = listOf(
            doubleArrayOf(7.0, -0.5163385254244, -0.6580093963299211, 39.277136458387844, 2.2282549799960947, 0.9118513107304201, 1.0833736551382147),
            doubleArrayOf(14.0, -0.18243589857177178, -0.09331476857121591, -1.7211693953089433, -29.52329153450571, 1.0580740549103853, 0.9465939946022518),
            doubleArrayOf(21.0, 0.37956018974291705, 0.16644678991611808, -38.63318671754765, 14.084197751743067, 0.9354672655310121, 1.0919522922230827),
            doubleArrayOf(28.0, 0.583132782010731, 0.7112105831315269, 7.494761509120055, -26.60516875018961, 1.082838448573829, 0.9872622427042614),
        )
        for (values in expected) {
            val point = preset.points[values[0].toInt()]
            assertEquals(values[1], point.x, 1e-9)
            assertEquals(values[2], point.y, 1e-9)
            assertEquals(values[3], point.ur, 1e-7)
            assertEquals(values[4], point.vr, 1e-7)
            assertEquals(values[5], point.up, 1e-9)
            assertEquals(values[6], point.vp, 1e-9)
        }
        assertEquals(LivingArtworkMesh.ControlPoint(0, 0, -1.0, -1.0), preset.points[0])
        val geometry = LivingArtworkMesh.geometry(preset)
        assertEquals(62_500, geometry.vertexCount)
        assertVertex(geometry, 1234, -0.9673504829406738, 0.8779746890068054, 0.016326529905200005, 0.06122449040412903)
        assertVertex(geometry, 33333, 0.1924496740102768, -0.2676238715648651, 0.5346938967704773, 0.6653061509132385)
        assertVertex(geometry, 61000, 0.9591836929321289, -1.0, 0.9795918464660645, 1.0)
    }

    @Test fun layoutChoice() {
        var values = ArrayDeque(listOf(0.5, 0.99))
        assertEquals(LivingArtworkMesh.presets[5], LivingArtworkMesh.chooseControlPoints { values.removeFirst() })
        values = ArrayDeque(listOf(0.8, 0.0))
        assertEquals(LivingArtworkMesh.presets[0], LivingArtworkMesh.chooseControlPoints { values.removeFirst() })
        var draws = 0
        val generated = LivingArtworkMesh.chooseControlPoints {
            draws += 1
            if (draws == 1) 0.81 else 0.5
        }
        assertEquals(6, generated.width)
        assertEquals(6, generated.height)
    }

    @Test fun coverPixelFilterAndBlur() {
        val pixels = ByteArray(32 * 32 * 4) { -1 }
        for (i in pixels.indices) {
            if (i % 4 != 3) pixels[i] = ((i * 37 + 11 + (i shr 7) * 13) % 256).toByte()
        }
        LivingArtworkImage.adjustColors(pixels, 32 * 32)
        assertEquals(
            listOf(6, 62, 119, 255, 81, 138, 194, 255, 26, 83, 139, 255, 130, 187, 0, 255),
            pixels.take(16).map { it.toInt() and 255 },
        )
        LivingArtworkImage.blur(pixels, 32, 32, radius = 2, quality = 4)
        val samples = mapOf(
            0 to listOf(72, 106, 119, 255), 4 to listOf(75, 105, 118, 255), 516 to listOf(85, 104, 116, 255),
            2048 to listOf(95, 94, 115, 255), 4092 to listOf(94, 93, 107, 255),
        )
        for ((offset, expected) in samples) {
            assertEquals("offset $offset", expected, (offset until offset + 4).map { pixels[it].toInt() and 255 })
        }
        val checksum = pixels.fold(0L) { sum, byte -> (sum * 31 + (byte.toInt() and 255)) % 1_000_000_007 }
        assertEquals(425_848_048L, checksum)
    }

    @Test fun meshFades() {
        val fades = LivingArtworkFades<Int>()
        assertFalse(fades.advance(16.0))
        fades.layers += LivingArtworkFades.Layer(0)
        fades.isNoCover = false
        assertFalse(fades.advance(250.0))
        assertEquals(0.5, fades.layers[0].alpha, 1e-9)
        // The frame that reaches 1.1 already reports that fades settled.
        assertTrue(fades.advance(400.0))
        assertEquals(1.1, fades.layers[0].alpha, 0.0)
        assertTrue(fades.advance(16.0))

        // A cover arriving mid-fade keeps every earlier layer until the newest reaches 1.1.
        fades.layers += LivingArtworkFades.Layer(1)
        assertFalse(fades.advance(100.0))
        fades.layers += LivingArtworkFades.Layer(2)
        assertFalse(fades.advance(500.0))
        assertEquals(3, fades.layers.size)
        assertEquals(0.2, fades.layers[1].alpha, 1e-9)
        assertFalse(fades.advance(100.0))
        assertEquals(1.1, fades.layers.last().alpha, 0.0)
        assertTrue(fades.advance(16.0))
        assertEquals(listOf(2), fades.layers.map { it.content })

        // An empty album fades everything to -0.1, then drops it.
        fades.isNoCover = true
        assertFalse(fades.advance(600.0))
        assertEquals(-0.1, fades.layers[0].alpha, 1e-12)
        assertFalse(fades.advance(16.0))
        assertTrue(fades.advance(16.0))
        assertTrue(fades.layers.isEmpty())

        assertEquals(0.0, LivingArtworkFades.easeInOutSine(0.0), 1e-12)
        assertEquals(0.5, LivingArtworkFades.easeInOutSine(0.5), 1e-12)
        assertEquals(1.0, LivingArtworkFades.easeInOutSine(1.0), 1e-12)
    }

    @Test fun blurredTickMovesSprites() {
        val scene = BlurredArtworkScene<Int>()
        scene.push(BlurredArtworkScene.Container(0, listOf(0.0, 1.0, 2.0, 3.0)))
        assertFalse(scene.tick(2.0, 1200.0, 800.0, staticMode = false))
        val current = checkNotNull(scene.current)
        assertEquals(2.0 / 60, current.alpha, 1e-12)
        assertEquals(2.0, current.time, 0.0)
        val sprites = current.sprites
        assertEquals(listOf(600.0, 400.0), listOf(sprites[0].centerX, sprites[0].centerY))
        assertEquals(listOf(480.0, 320.0), listOf(sprites[1].centerX, sprites[1].centerY))
        assertEquals(listOf(1200 * sqrt(2.0), 960.0, 600.0, 300.0), sprites.map { it.size })
        assertEquals(0.002, sprites[0].rotation, 1e-12)
        assertEquals(1 - 0.004, sprites[1].rotation, 1e-12)
        assertEquals(2.002, sprites[2].rotation, 1e-12)
        assertEquals(3 - 2.0 / 750, sprites[3].rotation, 1e-12)
        // s3 orbits by a quarter of the width on both axes; s4 only wobbles by ±1 px.
        val orbit = 300 * cos(2.0 / 1000 * 0.75)
        assertEquals(600 + orbit, sprites[2].centerX, 1e-9)
        assertEquals(400 + orbit, sprites[2].centerY, 1e-9)
        assertEquals(630 + cos(2 * 0.006 * 0.75), sprites[3].centerX, 1e-9)
    }

    @Test fun blurredCoversCrossfadeAndStaticModeStopsWhenSettled() {
        val scene = BlurredArtworkScene<Int>()
        scene.push(BlurredArtworkScene.Container(0, listOf(0.0, 1.0, 2.0, 3.0)))
        // delta / 60 per tick: two 30-frame ticks fade a cover fully in.
        assertFalse(scene.tick(30.0, 100.0, 100.0, staticMode = true))
        assertTrue(scene.tick(30.0, 100.0, 100.0, staticMode = true))
        assertFalse(scene.tick(30.0, 100.0, 100.0, staticMode = false))

        scene.push(BlurredArtworkScene.Container(1, listOf(0.0, 1.0, 2.0, 3.0)))
        assertEquals(1, scene.last.size)
        assertFalse(scene.tick(30.0, 100.0, 100.0, staticMode = true))
        assertEquals(0.5, scene.last[0].alpha, 1e-12)
        assertEquals(0.5, scene.current?.alpha ?: 0.0, 1e-12)
        // Old containers stop moving once replaced.
        assertEquals(90.0, scene.last[0].time, 0.0)
        assertTrue(scene.tick(30.0, 100.0, 100.0, staticMode = true))
        assertTrue(scene.last.isEmpty())
        assertEquals(listOf(1), scene.drawOrder.map { it.content })
    }

    @Test fun blurredFilterChainDependsOnCanvasSize() {
        val small = BlurredArtworkFilters(1000, 700, flipBulges = true)
        assertEquals(listOf(5.0 to 1.0, 10.0 to 1.0, 20.0 to 2.0, 40.0 to 2.0, 80.0 to 2.0), small.blurs)
        assertEquals(listOf(0.25f to 1f, 0.75f to 0f), small.bulgeCenters)
        assertEquals(850f, small.bulgeRadius, 0f)
        // One dense Gaussian matches the stacked chain's variance: 1.670026 × Σ strength² / quality.
        assertEquals(sqrt(1.670026 * 4325), small.sigma, 1e-6)
        assertEquals(8, small.downsample)
        assertEquals(125 to 88, small.targetWidth to small.targetHeight)
        val resized = BlurredArtworkFilters(993, 697, flipBulges = true)
        assertEquals(125 to 88, resized.targetWidth to resized.targetHeight)
        assertEquals(sqrt(1.670026 * 25), BlurredArtworkFilters.finalSigma, 1e-6)
        val medium = BlurredArtworkFilters(1200, 800, flipBulges = false)
        assertEquals(160.0 to 4.0, medium.blurs.last())
        assertEquals(sqrt(1.670026 * 10725), medium.sigma, 1e-6)
        assertEquals(16, medium.downsample)
        assertEquals(listOf(0.75f to 1f, 0.25f to 0f), medium.bulgeCenters)
        val large = BlurredArtworkFilters(2400, 1600, flipBulges = true)
        assertEquals(listOf(160.0 to 4.0, 320.0 to 4.0), large.blurs.takeLast(2))
    }
}
