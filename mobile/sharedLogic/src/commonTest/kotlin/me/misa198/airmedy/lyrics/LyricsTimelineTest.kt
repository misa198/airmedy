package me.misa198.airmedy.lyrics

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertTrue

class LyricsTimelineTest {
    private fun line(start: Int, end: Int) = LyricLine(words = listOf(LyricWord(start, end, "Lyrics")), startTime = start, endTime = end)

    @Test
    fun interludesUseTheLatestEndOfOverlappingLines() {
        val timeline = LyricsTimeline(listOf(line(7_000, 12_000), line(8_000, 9_000), line(19_000, 20_000).copy(isDuet = true)), LyricsFormat.TTML)
        assertEquals(LyricsTimeline.Row.Interlude(LyricsInterlude(0.0, 7_000.0, 0)), timeline.frame(0.0).focus)
        assertEquals(setOf(0), timeline.frame(7_000.0).playing)
        assertEquals(setOf(0, 1), timeline.frame(8_999.0).playing)
        assertEquals(setOf(0), timeline.frame(9_000.0).playing)
        assertEquals(setOf(0, 1), timeline.frame(11_999.0).highlighted)
        val gap = LyricsInterlude(12_000.0, 19_000.0, 2)
        assertEquals(LyricsTimeline.Frame(focus = LyricsTimeline.Row.Interlude(gap)), timeline.frame(12_000.0))
        assertEquals(listOf(LyricsTimeline.Row.Interlude(gap), LyricsTimeline.Row.Group(2)), timeline.rows.takeLast(2))
        assertTrue(timeline.groups[gap.nextGroupIndex].lines[0].isDuet)
        assertEquals(setOf(2), timeline.frame(19_000.0).highlighted)
        assertEquals(LyricsTimeline.Frame(focus = LyricsTimeline.Row.Group(2)), timeline.frame(20_000.0))
        assertEquals(LyricsTimeline.Row.Group(0), timeline.frame(8_000.0).focus)
    }

    @Test
    fun interludeLightsDotsInTheLastThreeSecondsAndDimsAtTheEnd() {
        val gap = LyricsInterlude(2_000.0, 10_000.0, 0)
        fun dots(time: Double) = (0 until LyricsInterlude.DOT_COUNT).map { gap.isDotLit(it, time) }
        assertEquals(listOf(false, false, false), dots(6_999.0))
        assertEquals(listOf(true, false, false), dots(7_000.0))
        assertEquals(listOf(true, true, false), dots(8_000.0))
        assertEquals(listOf(true, true, true), dots(9_999.0))
        assertEquals(listOf(false, false, false), dots(10_000.0))
    }

    @Test
    fun renderTimePinsInactiveRowsWithoutChangingWordProgress() {
        val group = LyricsTimeline.Group(
            listOf(LyricLine(words = listOf(LyricWord(900, 1_500, "a "), LyricWord(1_500, 2_300, "b")), startTime = 1_000, endTime = 2_000)),
        )
        assertEquals(group.renderTime(0.0), group.renderTime(899.0))
        assertEquals(group.renderTime(2_300.0), group.renderTime(60_000.0))
        assertEquals(1_200.0, group.renderTime(1_200.0))
        assertEquals(group.renderTime(60_000.0) + 500, group.renderTime(60_000.0, trailingDuration = 500.0))
        var time = 0.0
        while (time <= 3_000) {
            for (word in group.lines[0].words) {
                assertEquals(
                    LyricsTimeline.wordProgress(word.startTime, word.endTime, time),
                    LyricsTimeline.wordProgress(word.startTime, word.endTime, group.renderTime(time)),
                )
            }
            time += 50
        }
    }

    @Test
    fun shortGapHoldsLineUntilTheNextLineStarts() {
        val timeline = LyricsTimeline(listOf(line(1_000, 2_000), line(8_999, 10_000)), LyricsFormat.LRC)
        assertEquals(LyricsTimeline.Frame(focus = LyricsTimeline.Row.Group(0)), timeline.frame(0.0))
        assertEquals(LyricsTimeline.Frame(highlighted = setOf(0), focus = LyricsTimeline.Row.Group(0)), timeline.frame(8_998.0))
        assertEquals(LyricsTimeline.Frame(setOf(1), setOf(1), LyricsTimeline.Row.Group(1)), timeline.frame(8_999.0))
    }

    @Test
    fun ttmlBackgroundStaysWithItsLeadAndOnlyTtmlHasWordTiming() {
        val lead = line(1_000, 2_000).copy(words = listOf(LyricWord(1_000, 1_300, "First "), LyricWord(1_500, 2_000, "second")))
        val background = line(900, 1_950).copy(isBG = true)
        val ttml = LyricsTimeline(listOf(lead, background), LyricsFormat.TTML, hasWordTiming = true)
        assertEquals(1, ttml.groups.size)
        assertEquals(1_000, ttml.groups.first().seekTime)
        assertEquals(setOf(0), ttml.frame(900.0).playing)
        assertTrue(ttml.hasWordTiming)

        val lrc = LyricsTimeline(listOf(lead), LyricsFormat.LRC, hasWordTiming = true)
        assertEquals(setOf(0), lrc.frame(1_000.0).highlighted)
        assertFalse(lrc.hasWordTiming)
    }

    @Test
    fun wordProgressTracksTheFullSungInterval() {
        assertEquals(0.0, LyricsTimeline.wordProgress(1_000, 1_400, 999.0))
        assertEquals(0.25, LyricsTimeline.wordProgress(1_000, 1_400, 1_100.0))
        assertEquals(1.0, LyricsTimeline.wordProgress(1_000, 1_400, 1_400.0))
        assertEquals(1.0, LyricsTimeline.wordProgress(1_000, 1_000, 1_000.0))
    }

    @Test
    fun auxiliaryTracksCollectLanguagesAndUntaggedOptions() {
        val timeline = LyricsTimeline(
            listOf(
                line(1_000, 2_000).copy(
                    translations = listOf(LyricAuxiliaryText(null, " One "), LyricAuxiliaryText(null, "Two")),
                    romanizations = listOf(LyricAuxiliaryText("ja-Latn", "kon")),
                ),
                line(2_000, 3_000).copy(translations = listOf(LyricAuxiliaryText("en", "Hi"), LyricAuxiliaryText("en", "Dup"))),
            ),
            LyricsFormat.TTML,
        )
        val tracks = LyricsAuxiliaryTracks(timeline)
        assertEquals(
            listOf(LyricsAuxiliaryTrackId.Untagged(1), LyricsAuxiliaryTrackId.Untagged(2), LyricsAuxiliaryTrackId.Language("en")),
            tracks.translations,
        )
        assertEquals(listOf(LyricsAuxiliaryTrackId.Language("ja-Latn")), tracks.romanizations)
        val choices = LyricsAuxiliaryChoices(translation = LyricsAuxiliaryTrackId.Untagged(1))
        assertEquals("One", tracks.lines[0][0].translation(choices))
        assertEquals("Hi", tracks.lines[1][0].translation(choices.copy(translation = LyricsAuxiliaryTrackId.Language("en"))))
        assertTrue(tracks.hasSelection(choices))
        assertFalse(tracks.hasSelection(LyricsAuxiliaryChoices(romanization = LyricsAuxiliaryTrackId.Language("ko"))))
    }
}

class PrepareLyricsTest {
    @Test
    fun lrcLinesTrimWhitespaceAndKeepTranslations() {
        val text = "[00:01.00] Hình như anh đang say\n[00:01.00] Vietnamese lyric\n" +
            "[00:03.00] <00:03.10>  Nếu <00:04.00>muốn khóc  <00:05.00> <00:06.00>"
        val timeline = assertIs<LyricsPlaybackContent.Timed>(PrepareLyrics(Lyric(text, "test", LyricsFormat.LRC))).timeline
        assertEquals(listOf("Hình như anh đang say"), timeline.groups[0].lines[0].words.map { it.word })
        assertEquals("Vietnamese lyric", timeline.groups[0].lines[0].translatedLyric)
        assertEquals(listOf(LyricWord(3_100, 4_000, "Nếu "), LyricWord(4_000, 5_000, "muốn khóc")), timeline.groups[1].lines[0].words)
        assertEquals(3_000, timeline.groups[1].seekTime)
    }

    @Test
    fun usesStoredFormatAndDetectsUntaggedLyrics() {
        val text = "[00:01.00]Hello\n[00:01.00]Xin chào\n"
        assertEquals(LyricsPlaybackContent.Plain(text), PrepareLyrics(Lyric(text, "test", LyricsFormat.PLAIN_TEXT)))
        val lrc = assertIs<LyricsPlaybackContent.Timed>(PrepareLyrics(Lyric(text, "embedded"))).timeline
        assertEquals("Xin chào", lrc.groups[0].lines[0].translatedLyric)

        val xml = """
            <?xml version="1.0"?>
            <!-- embedded -->
            <tt xmlns="http://www.w3.org/ns/ttml" xmlns:itunes="http://music.apple.com/lyric-ttml-internal">
              <body><div><p itunes:key="L1" begin="1s" end="3s">
                <span begin="1s" end="2s">Hi</span> <span begin="2s" end="3s">there</span>
              </p></div></body>
            </tt>
        """.trimIndent()
        val ttml = assertIs<LyricsPlaybackContent.Timed>(PrepareLyrics(Lyric(xml, "embedded"))).timeline
        assertTrue(ttml.hasWordTiming)
        assertEquals("Hi there", ttml.groups[0].lines[0].text)
        assertEquals(LyricsPlaybackContent.Plain("Plain\nLyrics"), PrepareLyrics(Lyric("Plain\nLyrics", "embedded")))

        val lineTtml = xml.replace("<span begin=\"1s\" end=\"2s\">Hi</span> <span begin=\"2s\" end=\"3s\">there</span>", "Hi there")
        assertFalse(assertIs<LyricsPlaybackContent.Timed>(PrepareLyrics(Lyric(lineTtml, "embedded"))).timeline.hasWordTiming)
    }

    @Test
    fun localTtmlSidecarWithoutAppleKeysIsTimed() {
        val ttml = """<?xml version="1.0" encoding="UTF-8"?><tt xmlns="http://www.w3.org/ns/ttml"><body><div><p begin="1s" end="2.5s">Line one</p><p begin="00:00:03.000" end="00:00:04.000">Line two</p></div></body></tt>"""
        val timeline = assertIs<LyricsPlaybackContent.Timed>(PrepareLyrics(Lyric(ttml, "local-ttml", LyricsFormat.TTML))).timeline
        assertEquals(listOf("Line one", "Line two"), timeline.groups.map { it.lines[0].text })
        assertEquals(listOf(1_000, 3_000), timeline.groups.map { it.seekTime })
        assertFalse(timeline.hasWordTiming)
    }

    @Test
    fun rejectsMalformedOrUntimedExplicitLyrics() {
        for (lyric in listOf(
            Lyric("<tt><body></tt>", "test", LyricsFormat.TTML),
            Lyric("No timestamps", "test", LyricsFormat.LRC),
            Lyric("<tt xmlns:itunes=\"http://music.apple.com/lyric-ttml-internal\"><body><p itunes:key=\"L1\">No timing</p></body></tt>", "embedded"),
            Lyric("   ", "test"),
        )) {
            assertFailsWith<InvalidLyricsException> { PrepareLyrics(lyric) }
        }
    }
}
