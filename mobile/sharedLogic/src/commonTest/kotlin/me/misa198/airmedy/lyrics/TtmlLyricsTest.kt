package me.misa198.airmedy.lyrics

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

class TtmlLyricsTest {
    private val wordTimed = """
        <?xml version="1.0" encoding="UTF-8"?>
        <tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata" xmlns:itunes="http://music.apple.com/lyric-ttml-internal">
          <head><metadata><iTunesMetadata><translations><translation xml:lang="en"><text for="L1">Ignored</text></translation></translations></iTunesMetadata></metadata></head>
          <body><div>
            <p begin="0.000" end="12.000" itunes:key="L1"><span begin="0.000" end="6.000">First</span> <span begin="6.500" end="12.000">phrase</span><span ttm:role="x-bg"><span begin="7.000" end="8.000">(echo)</span></span></p>
            <p begin="1:02.5" end="1:05">Rock &amp; roll</p>
          </div></body>
        </tt>
    """.trimIndent()

    @Test fun wordTimingBecomesEnhancedLrcWithGapsAndSkipsBackgroundVocals() {
        assertTrue(TtmlLyrics.isTtml(wordTimed))
        assertEquals(
            "[00:00.000]First<00:06.000> <00:06.500>phrase<00:12.000>\n[01:02.500]Rock & roll",
            TtmlLyrics.toEnhancedLrc(wordTimed),
        )
    }

    @Test fun clockAndOffsetTimesUseSeconds() {
        assertEquals(3723.5, TtmlLyrics.time("01:02:03.5"))
        assertEquals(62.25, TtmlLyrics.time("1:02.25"))
        assertEquals(1.5, TtmlLyrics.time("1500ms"))
        assertEquals(120.0, TtmlLyrics.time("2m"))
        assertNull(TtmlLyrics.time("bad"))
    }

    @Test fun untimedOrEmptyDocumentsAreHandled() {
        assertEquals("Plain line", TtmlLyrics.toEnhancedLrc("<tt><body><div><p>Plain   line</p></div></body></tt>"))
        assertNull(TtmlLyrics.toEnhancedLrc("<tt><body><div></div></body></tt>"))
        assertFalse(TtmlLyrics.isTtml("[00:01.00]Not TTML"))
    }
}
