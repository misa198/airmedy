package me.misa198.airmedy.lyrics

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class LyricsPluginPreferencesCodecTest {
    @Test
    fun defaultsHonorTheLegacyLrclibSwitchOnlyWithoutSavedJson() {
        assertEquals(LyricsPluginPreferences(), LyricsPluginPreferences.decode(null))
        assertFalse(LyricsPluginPreferences.decode(null, false).providers.first { it.id == "lrclib" }.enabled)
        assertTrue(LyricsPluginPreferences.decode("{}", false).providers.first { it.id == "lrclib" }.enabled)
    }

    @Test
    fun roundTripsAndAppendsFormatsAddedSinceTheSave() {
        val saved = LyricsPluginPreferences(
            providers = listOf(
                LyricsProviderPreference("custom", false),
                LyricsProviderPreference("lrclib", true),
                LyricsProviderPreference("lrc-red", true),
            ),
            formats = LyricsFormat.entries.reversed(),
        )
        assertEquals(saved, LyricsPluginPreferences.decode(saved.encode()))

        val older = LyricsPluginPreferences.decode("""{"formats":["LRC","TTML","PLAIN_TEXT"],"unknown":1}""")
        assertEquals(listOf(LyricsFormat.LRC, LyricsFormat.TTML, LyricsFormat.PLAIN_TEXT), older.formats.take(3))
        assertEquals(LyricsFormat.entries.toSet(), older.formats.toSet())
    }

    @Test
    fun rejectsPreferencesWithoutBundledProviders() {
        assertFailsWith<IllegalArgumentException> {
            LyricsPluginPreferences.decode("""{"providers":[{"id":"lrclib","enabled":true}]}""")
        }
    }
}
