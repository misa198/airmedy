package me.misa198.airmedy.pairing

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class PairingDeviceNameTest {
    @Test
    fun prefersTheUserDeviceNameOverTheModel() {
        assertEquals("Điện thoại của Thanh", pairingDeviceName(" Điện thoại của Thanh ", "Pixel 8"))
        assertEquals("Pixel 8", pairingDeviceName("  ", "Pixel 8"))
        assertEquals("Pixel 8", pairingDeviceName(null, "Pixel 8"))
        assertEquals("Android device", pairingDeviceName(null, ""))
    }

    @Test
    fun removesControlCharactersAndFitsSixtyFourUtf8Bytes() {
        assertEquals("ab", pairingDeviceName("a\nb\r\u0000", null))
        val name = pairingDeviceName("Điện ".repeat(20) + "😀", null)
        assertTrue(name.encodeToByteArray().size <= 64)
        assertTrue("Điện thoại".startsWith(name.take(4)))
        val emoji = pairingDeviceName("😀".repeat(20), null)
        assertEquals(16, emoji.codePointCount(0, emoji.length))
    }
}
