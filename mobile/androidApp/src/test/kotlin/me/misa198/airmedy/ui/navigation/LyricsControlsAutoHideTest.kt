package me.misa198.airmedy.ui.navigation

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class LyricsControlsAutoHideTest {
    private var now = 0L
    private fun ms(value: Long) = value * 1_000_000L

    @Test
    fun countsDownFiveSecondsFromTheLastInteraction() {
        assertEquals(5_000L, lyricsControlsAutoHideRemainingMs(lastInteractionNanos = 0L, nowNanos = 0L))
        assertEquals(1_500L, lyricsControlsAutoHideRemainingMs(0L, ms(3_500L)))
        assertEquals(0L, lyricsControlsAutoHideRemainingMs(0L, ms(9_000L)))
    }

    @Test
    fun controlsPointerInputRestartsTheIdleTimerAndTracksPresses() {
        val state = LyricsControlsAutoHideState { now }
        now = ms(4_000L)
        assertEquals(1_000L, state.remainingMs())
        state.onControlsPointerEvent(pressed = true)
        assertTrue(state.pointerDown)
        assertEquals(5_000L, state.remainingMs())
        now = ms(6_000L)
        state.onControlsPointerEvent(pressed = false)
        assertFalse(state.pointerDown)
        assertEquals(5_000L, state.remainingMs())
    }

    @Test
    fun revealExpandsAndRestartsTheTimer() {
        val state = LyricsControlsAutoHideState { now }
        state.collapse()
        assertTrue(state.collapsed)
        now = ms(20_000L)
        state.reveal()
        assertFalse(state.collapsed)
        assertEquals(5_000L, state.remainingMs())
    }

    @Test
    fun collapsedControlsAreHiddenLikeAQueueReorder() {
        assertFalse(areFullScreenPlayerControlsVisible(isQueueReordering = false, collapsed = true))
        assertTrue(areFullScreenPlayerControlsVisible(isQueueReordering = false, collapsed = false))
    }
}
