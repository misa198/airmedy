package me.misa198.airmedy.ui.navigation

import android.graphics.Bitmap
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.toPixelMap
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.test.captureToImage
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.unit.dp
import dev.chrisbanes.haze.hazeSource
import dev.chrisbanes.haze.rememberHazeState
import me.misa198.airmedy.player.LivingArtworkStyle
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Rule
import org.junit.Test
import kotlin.math.abs

class LivingArtworkBackgroundTest {
    @get:Rule val compose = createComposeRule()

    private val backdrop = Color(0xff18181b)

    private fun cover(source: String) = FullScreenArtwork(
        Bitmap.createBitmap(64, 64, Bitmap.Config.ARGB_8888).apply { eraseColor(android.graphics.Color.rgb(40, 90, 220)) }.asImageBitmap(),
        dominant = Color.Blue,
        source = source,
    )

    @Test fun meshStaysTransparentUntilTheFirstCover() = transparentUntilTheFirstCover(LivingArtworkStyle.Mesh)

    @Test fun blurredStaysTransparentUntilTheFirstCover() = transparentUntilTheFirstCover(LivingArtworkStyle.Blurred)

    private fun transparentUntilTheFirstCover(style: LivingArtworkStyle) {
        var artwork by mutableStateOf<FullScreenArtwork?>(null)
        var failed by mutableStateOf(false)
        compose.setContent {
            Box(Modifier.size(160.dp).background(backdrop).testTag("background_probe")) {
                LivingArtworkBackground(style = style, artwork = artwork, onFailure = { failed = true })
            }
        }
        assertColor(backdrop, centerPixel())
        compose.runOnIdle { artwork = cover("blue") }
        compose.waitUntil(timeoutMillis = 5_000) { failed || distance(centerPixel(), backdrop) > 8f / 255f }
        assertFalse("GPU initialization must succeed", failed)
        val frame = centerPixel()
        assertEquals("$style keeps the cover's blue cast", true, frame.blue > frame.red)
    }

    @Test fun meshFadesOutWhenTheCoverIsRemoved() {
        var artwork by mutableStateOf<FullScreenArtwork?>(cover("blue"))
        var failed by mutableStateOf(false)
        compose.setContent {
            Box(Modifier.size(160.dp).background(backdrop).testTag("background_probe")) {
                LivingArtworkBackground(style = LivingArtworkStyle.Mesh, artwork = artwork, onFailure = { failed = true })
            }
        }
        compose.waitUntil(timeoutMillis = 5_000) { failed || distance(centerPixel(), backdrop) > 8f / 255f }
        assertFalse("GPU initialization must succeed", failed)
        compose.runOnIdle { artwork = null }
        compose.waitUntil(timeoutMillis = 5_000) { distance(centerPixel(), backdrop) <= 2f / 255f }
    }

    @Test fun meshStaysInsideThePanelWhileItMoves() = staysInsideThePanelWhileItMoves(LivingArtworkStyle.Mesh)

    @Test fun blurredStaysInsideThePanelWhileItMoves() = staysInsideThePanelWhileItMoves(LivingArtworkStyle.Blurred)

    private fun staysInsideThePanelWhileItMoves(style: LivingArtworkStyle) {
        run {
            var panelOffset by mutableStateOf(128.dp)
            var failed by mutableStateOf(false)
            val artwork = cover("blue")
            compose.setContent {
                val haze = rememberHazeState()
                Box(Modifier.size(240.dp, 320.dp).background(backdrop).testTag("background_probe")) {
                    Box(Modifier.fillMaxSize().offset(y = panelOffset).hazeSource(haze)) {
                        LivingArtworkBackground(style = style, artwork = artwork, onFailure = { failed = true })
                    }
                }
            }
            compose.waitUntil(timeoutMillis = 5_000) {
                val pixels = compose.onNodeWithTag("background_probe").captureToImage().toPixelMap()
                failed || distance(pixels[pixels.width / 2, pixels.height * 3 / 4], backdrop) > 8f / 255f
            }
            assertFalse("GPU initialization must succeed", failed)
            for (offset in listOf(128.dp, 64.dp)) {
                compose.runOnIdle { panelOffset = offset }
                val pixels = compose.onNodeWithTag("background_probe").captureToImage().toPixelMap()
                val panelTop = (offset.value / 320f * pixels.height).toInt()
                for (y in listOf(0, panelTop / 2, panelTop - 2)) {
                    for (x in listOf(pixels.width / 4, pixels.width / 2, pixels.width * 3 / 4)) {
                        assertColor(backdrop, pixels[x, y], "$style artwork escaped above the moving panel")
                    }
                }
            }
        }
    }

    private fun distance(a: Color, b: Color): Float = maxOf(abs(a.red - b.red), abs(a.green - b.green), abs(a.blue - b.blue))

    private fun assertColor(expected: Color, actual: Color, message: String = "Unexpected color") {
        assertEquals(message, expected.red, actual.red, 2f / 255f)
        assertEquals(message, expected.green, actual.green, 2f / 255f)
        assertEquals(message, expected.blue, actual.blue, 2f / 255f)
    }

    private fun centerPixel(): Color {
        val pixels = compose.onNodeWithTag("background_probe").captureToImage().toPixelMap()
        return pixels[pixels.width / 2, pixels.height / 2]
    }
}
