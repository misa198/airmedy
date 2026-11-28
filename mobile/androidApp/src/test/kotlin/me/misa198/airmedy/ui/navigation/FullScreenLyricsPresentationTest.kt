package me.misa198.airmedy.ui.navigation

import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.LinkAnnotation
import androidx.compose.ui.unit.dp
import me.misa198.airmedy.lyrics.LyricsInterlude
import me.misa198.airmedy.lyrics.LyricsTimeline
import me.misa198.airmedy.ui.components.lyricsCreditText
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class FullScreenLyricsPresentationTest {
    @Test
    fun rowEmphasisFollowsTheMacFullscreenScale() {
        assertEquals(LyricRowAppearance(1f, 0.dp, 1.06f), LyricRowAppearance.of(0, highlighted = true, browsing = false, enhanced = false))
        assertEquals(LyricRowAppearance(1f, 0.dp, 1f), LyricRowAppearance.of(0, highlighted = true, browsing = false, enhanced = true))
        assertEquals(LyricRowAppearance(0.25f, 1.dp, 1f), LyricRowAppearance.of(1, highlighted = false, browsing = false, enhanced = false))
        assertEquals(LyricRowAppearance(0.1f, 3.5.dp, 1f), LyricRowAppearance.of(4, highlighted = false, browsing = false, enhanced = false))
        assertEquals(6.dp, LyricRowAppearance.of(20, highlighted = false, browsing = false, enhanced = false).blur)
        assertEquals(LyricRowAppearance(1f, 0.dp, 1f), LyricRowAppearance.of(3, highlighted = false, browsing = true, enhanced = false))
    }

    @Test
    fun interludesCountAsANeighbouringRow() {
        val gap = LyricsTimeline.Row.Interlude(LyricsInterlude(0.0, 9_000.0, 2))
        assertEquals(1, LyricRowAppearance.distance(gap, LyricsTimeline.Row.Group(1)))
        assertEquals(1, LyricRowAppearance.distance(gap, LyricsTimeline.Row.Group(2)))
        assertEquals(0, LyricRowAppearance.distance(LyricsTimeline.Row.Group(2), LyricsTimeline.Row.Group(2)))
        assertEquals(3, LyricRowAppearance.distance(LyricsTimeline.Row.Group(2), null))
    }

    @Test
    fun followAnimatesOnlyFromAVisibleRowOrWhenResuming() {
        val active = LyricsTimeline.Row.Group(0)
        val visible = setOf<LyricsTimeline.Row>(LyricsTimeline.Row.Group(3))
        assertTrue(lyricsAnimatesScroll(LyricsFollowState.Resuming, null, active, visible))
        assertFalse(lyricsAnimatesScroll(LyricsFollowState.Following, active, active, visible))
        assertTrue(lyricsAnimatesScroll(LyricsFollowState.Following, LyricsTimeline.Row.Group(3), LyricsTimeline.Row.Group(4), visible))
        assertFalse(lyricsAnimatesScroll(LyricsFollowState.Following, LyricsTimeline.Row.Group(1), LyricsTimeline.Row.Group(2), visible))
    }

    @Test
    fun presentationClockHoldsSmallBackwardCorrectionsButFollowsSeeks() {
        val clock = LyricsPresentationClock()
        assertEquals(1_000.0, clock.milliseconds(1_000.0), 0.0)
        assertEquals(1_000.0, clock.milliseconds(900.0), 0.0)
        assertEquals(500.0, clock.milliseconds(500.0), 0.0)
        assertEquals(800.0, clock.milliseconds(800.0), 0.0)
    }

    @Test
    fun lineSpringsStartAtTheOldSlotStaggerAndSettle() {
        val spring = LyricsLineSpring(maximumArrivalBiasPx = 3f)
        spring.move(listOf("a", "b", "c"), "a", 100.0, time = 10.0)
        assertEquals(100f, spring.offset("a", 10.0), 0.001f)
        assertEquals(100f, spring.offset("c", 10.09), 0.001f)
        assertTrue(spring.offset("a", 10.2) in 0f..100f)
        assertEquals(0f, spring.offset("a", 11.3), 0f)
        assertEquals(0f, spring.offset("missing", 10.0), 0f)
        spring.stop()
        assertNull(spring.endTime)
    }

    @Test
    fun karaokeGlowRisesAndFadesAfterTheWordEnds() {
        assertEquals(0f, karaokeWordGlow(10_000, 11_000, 9_000.0))
        assertEquals(1f, karaokeWordGlow(10_000, 11_000, 10_500.0))
        assertEquals(.5f, karaokeWordGlow(10_000, 11_000, 11_250.0), .001f)
        assertEquals(0f, karaokeWordGlow(10_000, 11_000, 11_500.0))
        assertEquals(0f, karaokeWordGlow(10_000, 10_000, 10_000.0))
    }

    @Test
    fun creditKeepsOnlyWebLinksAndDropsImages() {
        val text = lyricsCreditText("Credit: ", "![logo](https://x/logo.png)[lrc.red](https://lrc.red) via [local](file:///etc) \\*", Color.White)!!
        assertEquals("Credit: lrc.red via local *", text.text)
        val links = text.getLinkAnnotations(0, text.length).map { it.item }
        assertEquals(listOf("https://lrc.red"), links.map { (it as LinkAnnotation.Url).url })
        assertNull(lyricsCreditText("Credit: ", "  ![only](https://x/y.png) ", Color.White))
    }
}
