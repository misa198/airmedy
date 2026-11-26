package me.misa198.airmedy.pairing

import org.junit.Assert.assertEquals
import org.junit.Test

class DiscoveryTokenTest {
    /** Same vector as the Mac `testDiscoveryTokenMatchesSharedVector`. */
    @Test
    fun matchesTheDesktopVector() {
        assertEquals("sVZFeF7W7y4HnuxJO_bLbA", discoveryToken(ByteArray(32) { (it + 1).toByte() }))
    }
}
