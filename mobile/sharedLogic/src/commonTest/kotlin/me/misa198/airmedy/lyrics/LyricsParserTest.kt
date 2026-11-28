package me.misa198.airmedy.lyrics

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class LrcLyricsParserTest {
    @Test
    fun wordSyncLinesMetadataAndComments() {
        val result = LrcLyricsParser.parse(
            "[ti:Song]\r\n[AR:A]\r\n[ar:B]\r\n[ar:A]\r\n# comment\r\n// note\r\n" +
                "[00:01.00]<00:01.00>Hi <00:01.50>there<00:02.00>\r\n[00:03.2]Plain line\r\n[00:05.00]Last",
        )

        assertEquals(listOf(LyricMetadataEntry("ti", listOf("Song")), LyricMetadataEntry("ar", listOf("A", "B"))), result.metadata)
        assertEquals(listOf(1000, 3200, 5000), result.lines.map { it.startTime })
        assertEquals(listOf(LyricWord(1000, 1500, "Hi "), LyricWord(1500, 2000, "there")), result.lines[0].words)
        assertEquals(2000, result.lines[0].endTime)
        assertEquals(listOf(LyricWord(3200, 5000, "Plain line")), result.lines[1].words)
        assertEquals(LrcLyricsParser.MAX_TIMESTAMP, result.lines[2].endTime)
    }

    @Test
    fun followUpLinesBecomeEveryTranslationOfTheirHost() {
        val result = LrcLyricsParser.parse(
            "[00:01.00]Hello\n[00:01.00]Xin chào\nAnnyeong\n[00:04.00]Second\n[00:01.00]Late translation of the first line",
        )

        assertEquals(listOf("Hello", "Second"), result.lines.map { it.text })
        assertEquals(listOf("Xin chào", "Annyeong", "Late translation of the first line"), result.lines[0].translations.map { it.text })
        assertEquals(listOf(null, null, null), result.lines[0].translations.map { it.language })
        assertEquals("Xin chào", result.lines[0].translatedLyric)
        assertEquals(4000, result.lines[0].endTime)
        assertTrue(result.lines[1].translations.isEmpty())
        assertTrue(result.translationLanguages.isEmpty())
    }

    @Test
    fun repeatedTimestampsEndTimesAndBackgroundVocals() {
        val result = LrcLyricsParser.parse(
            "[00:05.00][00:01.00]Chorus\n[00:02.00]Ends early\n[00:03.00]\n[00:06.00](Background)\n[00:07.00](partial) text\n[00:08.00]",
        )

        assertEquals(listOf(1000, 2000, 5000, 6000, 7000), result.lines.map { it.startTime })
        assertEquals(3000, result.lines[1].endTime)
        assertEquals(listOf("Background"), result.lines[3].words.map { it.word })
        assertTrue(result.lines[3].isBG)
        assertEquals(listOf("(partial) text"), result.lines[4].words.map { it.word })
        assertFalse(result.lines[4].isBG)
        assertEquals(8000, result.lines[4].endTime)
    }
}

class TtmlLyricsParserTest {
    private val multiLanguage = """
        <tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata"
            xmlns:itunes="http://music.apple.com/lyric-ttml-internal" itunes:timing="Word" xml:lang="ja">
          <head><metadata>
            <ttm:agent type="person" xml:id="v1"/><ttm:agent type="person" xml:id="v2"/>
            <iTunesMetadata xmlns="http://music.apple.com/lyric-ttml-internal">
              <translations>
                <translation xml:lang="en"><text for="L1">Hello world</text></translation>
                <translation xml:lang="vi"><text for="L1">Xin chào</text></translation>
              </translations>
              <transliterations>
                <transliteration xml:lang="ja-Latn">
                  <text for="L1"><span begin="1.000" end="1.500">kon</span><span begin="1.500" end="2.000">nichiwa</span></text>
                </transliteration>
                <transliteration xml:lang="ja-Hrkt">
                  <text for="L1"><span begin="1.000" end="1.500">こん</span><span begin="1.500" end="2.000">にちは</span></text>
                </transliteration>
              </transliterations>
            </iTunesMetadata>
          </metadata></head>
          <body><div>
            <p begin="1.000" end="2.000" itunes:key="L1" ttm:agent="v1"><span begin="1.000" end="1.500">今</span><span begin="1.500" end="2.000">日は</span><span ttm:role="x-roman" xml:lang="ja-Kana">コンニチハ</span></p>
            <p begin="3.000" end="5.000" itunes:key="L2" ttm:agent="v2"><span begin="3.000" end="3.500">We</span> <span begin="3.500" end="4.000">talk</span><span ttm:role="x-bg" begin="4.000" end="5.000"><span begin="4.000" end="5.000">(oh)</span></span></p>
          </div></body>
        </tt>
    """.trimIndent()

    @Test
    fun keepsEveryTranslationAndRomanization() {
        val result = TtmlLyricsParser.parse(multiLanguage)
        val line = result.lines[0]

        assertEquals(listOf("en", "vi"), line.translations.map { it.language })
        assertEquals(listOf("Hello world", "Xin chào"), line.translations.map { it.text })
        assertEquals("Hello world", line.translatedLyric)
        // Inline romanization comes first, then sidecar entries in document order.
        assertEquals(listOf("ja-Kana", "ja-Latn", "ja-Hrkt"), line.romanizations.map { it.language })
        assertEquals("コンニチハ", line.romanLyric)
        assertEquals(emptyList(), line.romanizations[0].alignedWords)
        assertEquals(listOf("kon", "nichiwa"), line.romanizations[1].alignedWords)
        assertEquals(listOf("こん", "にちは"), line.romanizations[2].alignedWords)
        assertEquals(listOf(1000, 1500), line.romanizations[1].words.map { it.startTime })
        // The single romanWord follows only the first romanization, which is line-level.
        assertEquals(listOf("", ""), line.words.map { it.romanWord })
        assertEquals(listOf("en", "vi"), result.translationLanguages)
        assertEquals(listOf("ja-Kana", "ja-Latn", "ja-Hrkt"), result.romanizationLanguages)
    }

    @Test
    fun wordSpacingBackgroundVocalsAndDuets() {
        val result = TtmlLyricsParser.parse(multiLanguage)

        assertEquals(3, result.lines.size)
        assertEquals(listOf("We ", "talk"), result.lines[1].words.map { it.word })
        assertTrue(result.lines[1].isDuet)
        assertEquals(listOf("oh"), result.lines[2].words.map { it.word })
        assertTrue(result.lines[2].isBG)
        assertTrue(result.lines[2].isDuet)
        assertEquals(5000, result.lines[1].endTime)
        assertEquals("ja", result.metadataValue("language"))
        assertEquals("Word", result.metadataValue("timingMode"))
    }

    @Test
    fun keepsTimedLinesWithoutITunesKey() {
        val result = TtmlLyricsParser.parse(
            """
            <?xml version="1.0" encoding="UTF-8"?>
            <tt xmlns="http://www.w3.org/ns/ttml" xmlns:itunes="http://music.apple.com/lyric-ttml-internal">
              <head><metadata><iTunesMetadata xmlns="http://music.apple.com/lyric-ttml-internal">
                <translations><translation xml:lang="en"><text for="L2">Keyed</text></translation></translations>
              </iTunesMetadata></metadata></head>
              <body><div>
                <p begin="0.000" end="1.000">First</p>
                <p begin="1.000" end="2.000" itunes:key="L2">Second</p>
                <p><span begin="2.000" end="2.500">Span</span> <span begin="2.500" end="3.000">timed</span></p>
                <p>untimed</p>
              </div></body>
            </tt>
            """.trimIndent(),
        )

        assertEquals(listOf("First", "Second", "Span timed"), result.lines.map { it.text })
        assertEquals(listOf(0, 1000, 2000), result.lines.map { it.startTime })
        assertEquals(listOf(1000, 2000, 3000), result.lines.map { it.endTime })
        assertEquals(listOf("", "Keyed", ""), result.lines.map { it.translatedLyric })
    }

    @Test
    fun decodesEntitiesCdataAndClockTimes() {
        val result = TtmlLyricsParser.parse(
            "<tt><body><div><p begin=\"00:01:02.5\" end=\"1:03\">Rock &amp; roll &#x1F600;<![CDATA[ignored]]></p></div></body></tt>",
        )
        assertEquals("Rock & roll 😀", result.lines.single().text)
        assertEquals(62_500, result.lines.single().startTime)
        assertEquals(63_000, result.lines.single().endTime)
        assertEquals(1500, TtmlLyricsParser.parseTime("1.5s"))
        assertEquals(0, TtmlLyricsParser.parseTime("bad"))
    }

    @Test
    fun rejectsMalformedXmlAndDocumentTypes() {
        assertFailsWith<TtmlLyricsParser.ParseException> { TtmlLyricsParser.parse("<tt><body><p>") }
        assertFailsWith<TtmlLyricsParser.ParseException> { TtmlLyricsParser.parse("") }
        assertFailsWith<TtmlLyricsParser.ParseException> { TtmlLyricsParser.parse("<tt><body></tt>") }
        assertFailsWith<TtmlLyricsParser.ParseException> {
            TtmlLyricsParser.parse("<!DOCTYPE tt [<!ENTITY x \"y\">]><tt><body><p begin=\"1s\" end=\"2s\">&x;</p></body></tt>")
        }
    }
}
