package me.misa198.airmedy.sync

import me.misa198.airmedy.lyrics.Lyric
import me.misa198.airmedy.lyrics.LyricsFormat
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class DesktopLyricContentTest {
    @Test
    fun keepsDesktopContentFormatAndCredit() {
        val ttml = """<tt><body><div><p begin=\"1\" end=\"2\">Hi</p></div></body></tt>"""
        assertEquals(
            Lyric("<tt><body><div><p begin=\"1\" end=\"2\">Hi</p></div></body></tt>", "local-ttml", LyricsFormat.TTML, "[lrc.red](https://lrc.red)"),
            desktopLyric("""{"track_id":"t","content":"$ttml","source":"local-ttml","format":"TTML","meta":{"credit":"[lrc.red](https://lrc.red)"}}"""),
        )
        assertEquals(Lyric("Plain", "embedded", LyricsFormat.PLAIN_TEXT), desktopLyric("""{"content":"Plain","source":"embedded","format":"PLAIN_TEXT","meta":{}}"""))
    }

    @Test
    fun emptyOrUnknownFormatsStayUntagged() {
        assertEquals(Lyric("[00:01.00]Hello", "local-lrc"), desktopLyric("""{"content":"[00:01.00]Hello","source":"local-lrc","format":"","meta":{}}"""))
        assertEquals(Lyric("x", "s"), desktopLyric("""{"content":"x","source":"s","format":"SRT"}"""))
        assertNull(desktopLyric("""{"source":"s"}"""))
        assertNull(desktopLyric("not json"))
    }
}
