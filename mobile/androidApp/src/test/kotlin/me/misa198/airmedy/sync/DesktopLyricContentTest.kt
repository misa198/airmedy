package me.misa198.airmedy.sync

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class DesktopLyricContentTest {
    @Test
    fun ttmlDocumentsBecomeEnhancedLrc() {
        val document = """{"track_id":"t","content":"<tt><body><div><p begin=\"1\" end=\"2\"><span begin=\"1\" end=\"2\">Hi</span></p></div></body></tt>","source":"lrc.red","format":"TTML","meta":{"credit":"x"}}"""
        assertEquals("[00:01.000]Hi<00:02.000>", desktopLyricContent(document))
    }

    @Test
    fun lrcAndUntaggedTextKeepTheirContent() {
        assertEquals("[00:01.00]Hello", desktopLyricContent("""{"content":"[00:01.00]Hello","source":"local-lrc","format":"","meta":{}}"""))
        assertEquals("Plain", desktopLyricContent("""{"content":"Plain","source":"embedded","format":"PLAIN_TEXT","meta":{}}"""))
        assertNull(desktopLyricContent("not json"))
    }
}
