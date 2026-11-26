package me.misa198.airmedy.ui.screens

import android.graphics.Bitmap
import androidx.compose.foundation.layout.Column
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsOn
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTouchInput
import androidx.test.platform.app.InstrumentationRegistry
import java.io.File
import me.misa198.airmedy.lastfm.LastFmStatus
import me.misa198.airmedy.lyrics.LyricsFormat
import me.misa198.airmedy.lyrics.LyricsPluginPreferences
import me.misa198.airmedy.lyrics.LyricsPluginSettingsAction
import me.misa198.airmedy.lyrics.LyricsPluginSettingsState
import me.misa198.airmedy.lyrics.LyricsSettings
import me.misa198.airmedy.lyrics.LyricsSource
import me.misa198.airmedy.settings.ThemeMode
import me.misa198.airmedy.ui.theme.AirmedyTheme
import org.junit.Assert.assertTrue
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test

class IntegrationContentTest {
    @get:Rule
    val composeTestRule = createComposeRule()

    @Test
    fun connectedAccountShowsUsernameAndDisconnects() {
        var disconnected = false
        composeTestRule.setContent {
            AirmedyTheme(themeMode = ThemeMode.Dark) {
                LastFmContent(
                    status = LastFmStatus(connected = true, username = "listener"),
                    onConnect = {},
                    onDisconnect = { disconnected = true },
                )
            }
        }

        composeTestRule.onNodeWithText("Connected as listener").assertIsDisplayed()
        composeTestRule.onNodeWithTag("lastfm-icon").assertIsDisplayed()
        composeTestRule.onNodeWithText("Disconnect").performClick()
        assertTrue(disconnected)
    }

    @Test
    fun connectedAccountUsesAvatarInsteadOfIcon() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val avatar = File(context.filesDir, "lastfm-test-avatar.png")
        avatar.outputStream().use {
            Bitmap.createBitmap(1, 1, Bitmap.Config.ARGB_8888).compress(Bitmap.CompressFormat.PNG, 100, it)
        }

        composeTestRule.setContent {
            AirmedyTheme(themeMode = ThemeMode.Dark) {
                LastFmContent(
                    status = LastFmStatus(connected = true, username = "listener", avatarPath = avatar.absolutePath),
                    onConnect = {},
                    onDisconnect = {},
                )
            }
        }

        composeTestRule.waitUntil {
            composeTestRule.onAllNodesWithTag("lastfm-avatar").fetchSemanticsNodes().isNotEmpty()
        }
        composeTestRule.onNodeWithTag("lastfm-avatar").assertIsDisplayed()
        composeTestRule.onAllNodesWithTag("lastfm-icon").assertCountEquals(0)
        avatar.delete()
    }

    @Test
    fun lyricsSourceSelectionReportsAutoFetch() {
        var source = LyricsSource.Desktop
        composeTestRule.setContent {
            AirmedyTheme(themeMode = ThemeMode.Dark) {
                LyricsContent(
                    settings = LyricsSettings(),
                    onSourceChanged = { source = it },
                    onRomanizationEnabledChanged = {},
                    onGlowChanged = {},
                )
            }
        }

        composeTestRule.onNodeWithText("Desktop sync").performClick()
        composeTestRule.onNodeWithText("Auto fetch").performClick()
        assertEquals(LyricsSource.AutoFetch, source)
    }

    @Test
    fun romanizationSettingReportsItsNewValue() {
        var enabled = false
        composeTestRule.setContent {
            AirmedyTheme(themeMode = ThemeMode.Dark) {
                LyricsContent(
                    settings = LyricsSettings(),
                    onSourceChanged = {},
                    onRomanizationEnabledChanged = { enabled = it },
                    onGlowChanged = {},
                )
            }
        }

        composeTestRule.onNodeWithText("Enable romanization").performClick()
        assertTrue(enabled)
    }

    @Test
    fun glowSettingReportsItsNewValue() {
        var enabled = false
        composeTestRule.setContent {
            AirmedyTheme(themeMode = ThemeMode.Dark) {
                LyricsContent(
                    settings = LyricsSettings(),
                    onSourceChanged = {},
                    onRomanizationEnabledChanged = {},
                    onGlowChanged = { enabled = it },
                )
            }
        }

        composeTestRule.onNodeWithText("Lyrics glow").performClick()
        assertTrue(enabled)
    }

    @Test
    fun pluginCardsExposeSeparateProviderAndFormatSwitches() {
        var installRequested = false
        val actions = showPluginCards(onInstall = { installRequested = true })

        composeTestRule.onNodeWithText("Providers").assertIsDisplayed()
        composeTestRule.onNodeWithText("Formats").assertIsDisplayed()
        composeTestRule.onNodeWithText("Install plugin").performClick()
        composeTestRule.onNodeWithContentDescription("LRCLIB").assertIsOn().performClick()
        composeTestRule.onNodeWithContentDescription("TTML").assertIsOn().performClick()

        composeTestRule.runOnIdle {
            assertTrue(installRequested)
            assertEquals(
                listOf(
                    LyricsPluginSettingsAction.ToggleProvider("lrclib", false),
                    LyricsPluginSettingsAction.ToggleFormat(LyricsFormat.TTML, false),
                ),
                actions,
            )
        }
    }

    @Test
    fun formatDragLocksHorizontalMovementAndStaysInFormatCard() {
        val actions = showPluginCards()
        val handle = composeTestRule.onNodeWithContentDescription("Reorder TTML")
        val initial = handle.fetchSemanticsNode().boundsInRoot
        val finalSlot = composeTestRule.onNodeWithContentDescription("Reorder Plain text").fetchSemanticsNode().boundsInRoot
        val provider = composeTestRule.onNodeWithContentDescription("Reorder LRCLIB")
        val providerBounds = provider.fetchSemanticsNode().boundsInRoot
        val moveDown = finalSlot.center.y - initial.center.y

        handle.performTouchInput {
            down(center)
            moveBy(Offset(-width.toFloat(), 0f))
            up()
        }
        composeTestRule.runOnIdle { assertTrue(actions.isEmpty()) }
        handle.performTouchInput {
            down(center)
            moveBy(Offset(0f, moveDown))
            moveBy(Offset(-width.toFloat(), height.toFloat()))
        }
        val dragged = handle.fetchSemanticsNode().boundsInRoot
        assertEquals(initial.left, dragged.left, 1f)
        assertEquals(finalSlot.bottom, dragged.bottom, 2f)
        assertEquals(providerBounds, provider.fetchSemanticsNode().boundsInRoot)
        handle.performTouchInput { up() }
        composeTestRule.runOnIdle {
            assertEquals(listOf(LyricsPluginSettingsAction.MoveFormat(LyricsFormat.TTML, 2)), actions)
        }
    }

    @Test
    fun cancelRestoresProviderOrderWithoutSaving() {
        val actions = showPluginCards()
        val handle = composeTestRule.onNodeWithContentDescription("Reorder lrc.red")
        val middle = composeTestRule.onNodeWithContentDescription("Reorder LRCLIB")
        val initial = handle.fetchSemanticsNode().boundsInRoot
        val middleBounds = middle.fetchSemanticsNode().boundsInRoot
        val step = middleBounds.center.y - initial.center.y

        handle.performTouchInput {
            down(center)
            moveBy(Offset(0f, step * 1.3f))
        }
        assertTrue(middle.fetchSemanticsNode().boundsInRoot.top < middleBounds.top)
        handle.performTouchInput { cancel() }
        assertEquals(initial, handle.fetchSemanticsNode().boundsInRoot)
        assertEquals(middleBounds, middle.fetchSemanticsNode().boundsInRoot)
        composeTestRule.runOnIdle { assertTrue(actions.isEmpty()) }
    }

    private fun showPluginCards(onInstall: () -> Unit = {}): MutableList<LyricsPluginSettingsAction> {
        val actions = mutableListOf<LyricsPluginSettingsAction>()
        composeTestRule.setContent {
            AirmedyTheme(themeMode = ThemeMode.Dark) {
                Column {
                    LyricsPluginCards(
                        LyricsPluginSettingsState(
                            preferences = LyricsPluginPreferences(),
                            providerNames = mapOf("lrc-red" to "lrc.red", "lrclib" to "LRCLIB"),
                        ),
                        actions::add,
                        onInstall,
                    )
                }
            }
        }
        return actions
    }
}
