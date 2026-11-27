package me.misa198.airmedy.lyrics

import kotlin.test.Test
import kotlin.test.assertEquals

class LyricsSourceFormattingTest {
    @Test
    fun indentsCompactTtmlWithoutChangingMixedContent() {
        val paragraph = """<tt:p begin="1s" end="3s"><tt:span begin="1s" end="2s">A &amp; B</tt:span> <tt:span begin="2s" end="3s"><![CDATA[<C>]]></tt:span></tt:p>"""
        val lyric = Lyric(
            """<?xml version="1.0"?><tt:tt xmlns:tt="http://www.w3.org/ns/ttml"><!-- test >< --><tt:body><tt:div>${paragraph}<tt:div xml:space="preserve">  <tt:p> Text </tt:p> </tt:div></tt:div></tt:body></tt:tt>""",
            "plugin",
            LyricsFormat.TTML,
        )
        val formatted = formatLyricsSource(lyric)
        assertEquals(
            """
            <?xml version="1.0"?>
            <tt:tt xmlns:tt="http://www.w3.org/ns/ttml">
              <!-- test >< -->
              <tt:body>
                <tt:div>
                  $paragraph
                  <tt:div xml:space="preserve">  <tt:p> Text </tt:p> </tt:div>
                </tt:div>
              </tt:body>
            </tt:tt>
            """.trimIndent(),
            formatted,
        )
        assertEquals(formatted, formatLyricsSource(lyric.copy(content = formatted)))
    }

    @Test
    fun keepsMalformedTtmlAndOtherFormatsAsProvided() {
        val malformed = Lyric("<tt><body></tt>", "plugin", LyricsFormat.TTML)
        val lrc = Lyric("[00:01.00]First\n[00:02.00]Second", "plugin", LyricsFormat.LRC)
        assertEquals(malformed.content, formatLyricsSource(malformed))
        assertEquals(lrc.content, formatLyricsSource(lrc))
        assertEquals("<tt>\n  <body/>\n</tt>", formatLyricsSource(Lyric("<tt><body/></tt>", "plugin")))
    }
}
