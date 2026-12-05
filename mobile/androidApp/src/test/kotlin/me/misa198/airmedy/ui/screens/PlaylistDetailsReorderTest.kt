package me.misa198.airmedy.ui.screens

import org.junit.Assert.assertEquals
import org.junit.Test

class PlaylistDetailsReorderTest {
    @Test fun lazyListIndexesSkipThePlaylistHero() {
        assertEquals(0, playlistTrackIndex(1))
        assertEquals(2, playlistTrackIndex(3))
    }

    @Test fun moveAndAnchorsDescribeTheDroppedTrackPosition() {
        val moved = movePlaylistTrack(listOf("a", "b", "c"), fromIndex = 0, toIndex = 2)

        assertEquals(listOf("b", "c", "a"), moved)
        assertEquals("c" to null, playlistMoveAnchors(moved, "a"))
        assertEquals(null to "c", playlistMoveAnchors(moved, "b"))
    }

    @Test fun heldRowStaysBetweenTheHeroAndTheEndOfTheList() {
        // Hero ends at 500 and the last track ends at 1400; rows are 100 tall.
        assertEquals(60f, playlistDragClamp(rowTop = 440f, rowHeight = 100f, upper = 500f, lower = 1400f))
        assertEquals(0f, playlistDragClamp(rowTop = 700f, rowHeight = 100f, upper = 500f, lower = 1400f))
        assertEquals(-50f, playlistDragClamp(rowTop = 1350f, rowHeight = 100f, upper = 500f, lower = 1400f))
        // Off-screen edges do not constrain the row, so auto-scroll can carry it on.
        assertEquals(0f, playlistDragClamp(rowTop = -80f, rowHeight = 100f, upper = null, lower = null))
    }

    @Test fun autoScrollTowardTheHeroStopsWhenItReachesTheHeldRow() {
        assertEquals(-40f, playlistBackwardScroll(pixels = -40f, room = 120f), 0f)
        assertEquals(-25f, playlistBackwardScroll(pixels = -40f, room = 25f), 0f)
        assertEquals(0f, playlistBackwardScroll(pixels = -40f, room = -10f), 0f)
        assertEquals(-40f, playlistBackwardScroll(pixels = -40f, room = Float.POSITIVE_INFINITY), 0f)
    }
}
