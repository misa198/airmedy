package me.misa198.airmedy.lyrics

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertTrue

class AdditionalLyricsParserTest {
    @Test
    fun preparesAllSixFormatsAndRecognizesUntaggedContent() {
        val samples = mapOf(
            LyricsFormat.SPL to "[00:01.00]Hi [00:01.50]there[00:02.00]",
            LyricsFormat.YRC to "[1000,1000](1000,500,0)Hi (1500,500,0)there",
            LyricsFormat.QRC to "[1000,1000]Hi (1000,500)there(1500,500)",
            LyricsFormat.LYL to "[type:LyricifyLines]\r\n[1000,2000]Hi there",
            LyricsFormat.LYS to "[5]Hi (1000,500)there(1500,500)",
            LyricsFormat.LQE to "[lyrics: format@Lyricify Syllable]\n[5]Hi (1000,500)there(1500,500)",
        )
        for ((format, content) in samples) {
            for (declared in listOf(format, null)) {
                val timeline = timed(content, declared)
                val line = timeline.groups.single().lines.single()
                assertEquals("Hi there", line.text, format.name)
                assertEquals(1_000, line.startTime)
                assertEquals(2_000, line.endTime)
                assertEquals(format != LyricsFormat.LYL, timeline.hasWordTiming)
                assertEquals(format in setOf(LyricsFormat.LYS, LyricsFormat.LQE), line.isDuet)
                if (timeline.hasWordTiming) assertEquals(LyricWord(1_500, 2_000, "there"), line.words.last())
            }
        }
        assertFalse(timed(samples.getValue(LyricsFormat.SPL), LyricsFormat.LRC).hasWordTiming)
    }

    @Test
    fun keepsBackgroundVocalsAndRejectsInvalidTiming() {
        val samples = mapOf(
            LyricsFormat.YRC to "[1500,500](1500,500,0)（echo）\n[2147483647,1](0,10,0)Overflow",
            LyricsFormat.QRC to "[1500,500]（echo）(1500,500)\n[0,10]Overflow(2147483647,1)",
            LyricsFormat.LYL to "[1500,2000]（ echo ）\n[2000,1500]Reversed",
            LyricsFormat.LYS to "[8]（echo）(1500,500)\n[0]Untimed",
        )
        for ((format, content) in samples) {
            val line = PrepareLyrics.parse(content, format).lines.single()
            assertEquals("echo", line.text)
            assertTrue(line.isBG)
            assertEquals(1_500, line.startTime)
            assertEquals(2_000, line.endTime)
        }

        for (format in samples.keys + LyricsFormat.SPL + LyricsFormat.LQE) {
            assertFailsWith<InvalidLyricsException> { PrepareLyrics(Lyric("Untimed", "test", format)) }
        }
        val unplayable = "[0,0](0,0,0)Hello"
        assertEquals(LyricsPlaybackContent.Plain(unplayable), PrepareLyrics(Lyric(unplayable, "embedded")))
        assertFailsWith<InvalidLyricsException> { timed(unplayable, LyricsFormat.YRC) }
    }

    @Test
    fun quickExportAttachesRepeatedAndSparseAuxiliaryTimestampsInSourceOrder() {
        val timeline = timed(
            """
            [Lyricify Quick Export]
            [lyrics: format@Lyricify Syllable]
            [4]A(1000,500)
            [8]B(1000,500)
            [4]C(2000,500)
            [translation: format@LRC]
            [00:00.500]Unmatched
            [00:02.000]Third
            [00:01.000]First
            [00:01.000]Second
            [translation: format@LRC]
            [00:01.000]Ignored duplicate section
            [pronunciation: format@LRC, language@romaji]
            [00:02.000]See
            [notes: example]
            [00:01.000]Ignored
            """.trimIndent(),
            LyricsFormat.LQE,
        )
        assertEquals(2, timeline.groups.size)
        val lines = timeline.groups.flatMap { it.lines }
        assertEquals(listOf("First", "Second", "Third"), lines.map { it.translatedLyric })
        assertEquals(listOf("", "", "See"), lines.map { it.romanLyric })
        assertEquals(listOf(LyricAuxiliaryText(null, "See")), lines.last().romanizations)
    }

    @Test
    fun quickExportAcceptsLongAuxiliaryStampsWithinTheInputLimit() {
        val content = "[lyrics: format@Lyricify Syllable]\n[4]A(1000,500)\n[translation: format@LRC]\n" +
            "[${"0:".repeat(20_000)}1.0]Translation"
        val timeline = timed(content, LyricsFormat.LQE)
        assertEquals("Translation", timeline.groups.single().lines.single().translatedLyric)
    }

    private fun timed(content: String, format: LyricsFormat?): LyricsTimeline =
        assertIs<LyricsPlaybackContent.Timed>(PrepareLyrics(Lyric(content, "test", format))).timeline
}
