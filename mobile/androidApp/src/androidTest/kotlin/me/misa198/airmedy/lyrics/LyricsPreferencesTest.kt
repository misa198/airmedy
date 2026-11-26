package me.misa198.airmedy.lyrics

import androidx.datastore.preferences.core.booleanPreferencesKey
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.stringPreferencesKey
import androidx.test.platform.app.InstrumentationRegistry
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class LyricsPreferencesTest {
    @Test
    fun glowDefaultsOffAndPersists() = runBlocking {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val key = booleanPreferencesKey("lyrics_glow")
        val original = context.lyricsDataStore.data.first()[key]
        try {
            context.lyricsDataStore.edit { it.remove(key) }
            assertFalse(LyricsPreferences(context).settings.first().glowEnabled)
            LyricsPreferences(context).setGlowEnabled(false)
            assertFalse(LyricsPreferences(context).settings.first().glowEnabled)
            LyricsPreferences(context).setGlowEnabled(true)
            assertTrue(LyricsPreferences(context).settings.first().glowEnabled)
        } finally {
            context.lyricsDataStore.edit { preferences ->
                if (original == null) preferences.remove(key) else preferences[key] = original
            }
        }
    }

    @Test
    fun pluginSettingsPersistFormatOrderAndEnablementIndependently() = runBlocking {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val key = stringPreferencesKey("lyrics_plugin_preferences")
        val original = context.lyricsDataStore.data.first()[key]
        try {
            context.lyricsDataStore.edit { it[key] = """{"formats":["LRC","PLAIN_TEXT","TTML"]}""" }
            val service = createLyricsPluginService(context)
            val legacy = service.preferences()
            val formats = listOf(LyricsFormat.LRC, LyricsFormat.PLAIN_TEXT, LyricsFormat.TTML)
            assertEquals(formats, legacy.formats)
            assertTrue(legacy.disabledFormats.isEmpty())
            val saved = service.updatePreferences {
                it.copy(
                    providers = it.providers.reversed().map { provider -> provider.copy(enabled = false) },
                    disabledFormats = setOf(LyricsFormat.LRC),
                )
            }
            assertEquals(saved, createLyricsPluginService(context).preferences())
        } finally {
            context.lyricsDataStore.edit { preferences ->
                if (original == null) preferences.remove(key) else preferences[key] = original
            }
        }
    }
}
