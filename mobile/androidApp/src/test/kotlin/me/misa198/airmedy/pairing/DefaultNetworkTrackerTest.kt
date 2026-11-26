package me.misa198.airmedy.pairing

import org.junit.Assert.assertEquals
import org.junit.Test

class DefaultNetworkTrackerTest {
    @Test
    fun reportsLossOnlyForTheNetworkInUse() {
        val tracker = DefaultNetworkTracker<String>()
        assertEquals(false, tracker.available("wifi"))
        assertEquals(false, tracker.available("wifi"))
        assertEquals(false, tracker.lost("cellular"))
        // Wi-Fi off: the default moves to cellular.
        assertEquals(true, tracker.available("cellular"))
        assertEquals(true, tracker.lost("cellular"))
        assertEquals(false, tracker.lost("cellular"))
        assertEquals(false, tracker.available("wifi"))
        tracker.reset()
        assertEquals(false, tracker.available("cellular"))
    }
}
