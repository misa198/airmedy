package me.misa198.airmedy.lyrics

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class AndroidLyricsIntegrationTest {
    @Test
    fun usesSyncedMetadataAndOnlyKeepsIsrcForTheOriginalTerms() {
        val metadata = Json.parseToJsonElement(
            """{"isrc":" GBAYE9200070 ","duration":238.64,"artists":[{"name":"Radiohead"}]}""",
        ).jsonObject
        val query = trackLyricsQuery("Creep", "Fallback artist, Guest", "Pablo Honey", metadata)

        assertEquals(LyricsPluginQuery("Creep", "Radiohead", "Pablo Honey", "GBAYE9200070", 238), query)
        assertEquals(query, query.withSearchTerms(" Creep ", "Radiohead"))
        assertEquals(query.copy(title = "Other", isrc = ""), query.withSearchTerms(" Other ", "Radiohead"))
        assertEquals(query.copy(artist = "Other", isrc = ""), query.withSearchTerms("Creep", " Other "))
        assertEquals("Fallback artist", trackLyricsQuery("Creep", "Fallback artist, Guest", "", null).artist)
    }

    @Test
    fun legacyToggleOnlyAppliesBeforePluginPreferencesAreSaved() {
        assertFalse(readPluginPreferences(null, false).providers.first { it.id == "lrclib" }.enabled)
        assertTrue(readPluginPreferences(null, null).providers.first { it.id == "lrclib" }.enabled)
        assertTrue(readPluginPreferences("{}", false).providers.first { it.id == "lrclib" }.enabled)
    }

    @Test
    fun upgradesFormatPrioritiesWithoutRetainingOldToggles() {
        val order = listOf(LyricsFormat.LRC, LyricsFormat.TTML, LyricsFormat.PLAIN_TEXT)
        val saved = readPluginPreferences("""{"formats":["LRC","TTML","PLAIN_TEXT"],"disabledFormats":["LRC"]}""", null)
        assertEquals((order + LyricsFormat.entries).distinct(), saved.formats)
    }

    @Test
    fun ttmlPluginLyricKeepsItsFormatAndCreditAndParsesForPlayback() {
        val content = """<tt><body><div><p begin="1s" end="2s">First</p><p begin="2s" end="3s">Second</p></div></body></tt>"""
        val credit = "[lrc.red](https://lrc.red)"
        val lyric = RawPluginLyric(LyricsFormat.TTML, "lrc-red", "Song", "", 0, content, credit = credit).toLyric()

        assertEquals(Lyric(content, "lrc-red-ttml", LyricsFormat.TTML, credit), lyric)
        val playback = PrepareLyrics(lyric) as LyricsPlaybackContent.Timed
        assertEquals(listOf("First", "Second"), playback.timeline.groups.flatMap { it.lines }.map { it.text })
        assertThrows(InvalidLyricsException::class.java) {
            PrepareLyrics(lyric.copy(content = "<tt/>"))
        }
    }
}
