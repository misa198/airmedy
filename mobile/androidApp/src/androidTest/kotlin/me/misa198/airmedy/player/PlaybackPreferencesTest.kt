package me.misa198.airmedy.player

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

class PlaybackPreferencesTest {
    @Test
    fun livingArtworkDefaultsToLivingAndPersistsBothChoices() = runBlocking {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val key = booleanPreferencesKey("living_artwork_background")
        val original = context.playbackPreferencesDataStore.data.first()[key]
        try {
            context.playbackPreferencesDataStore.edit { it.remove(key) }
            assertTrue(PlaybackPreferences(context).livingArtworkBackground.first())
            PlaybackPreferences(context).setLivingArtworkBackground(true)
            assertTrue(PlaybackPreferences(context).livingArtworkBackground.first())
            PlaybackPreferences(context).setLivingArtworkBackground(false)
            assertFalse(PlaybackPreferences(context).livingArtworkBackground.first())
        } finally {
            context.playbackPreferencesDataStore.edit { preferences ->
                if (original == null) preferences.remove(key) else preferences[key] = original
            }
        }
    }

    @Test
    fun livingArtworkStyleDefaultsToMeshAndPersistsMacStorageValues() = runBlocking {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val key = stringPreferencesKey("living_artwork_style")
        val original = context.playbackPreferencesDataStore.data.first()[key]
        try {
            context.playbackPreferencesDataStore.edit { it.remove(key) }
            assertEquals(LivingArtworkStyle.Mesh, PlaybackPreferences(context).livingArtworkStyle.first())
            PlaybackPreferences(context).setLivingArtworkStyle(LivingArtworkStyle.Blurred)
            assertEquals(LivingArtworkStyle.Blurred, PlaybackPreferences(context).livingArtworkStyle.first())
            assertEquals("blurred", context.playbackPreferencesDataStore.data.first()[key])
            context.playbackPreferencesDataStore.edit { it[key] = "unknown" }
            assertEquals(LivingArtworkStyle.Mesh, PlaybackPreferences(context).livingArtworkStyle.first())
        } finally {
            context.playbackPreferencesDataStore.edit { preferences ->
                if (original == null) preferences.remove(key) else preferences[key] = original
            }
        }
    }

    @Test
    fun keepScreenOnForLyricsDefaultsOffAndPersists() = runBlocking {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val key = booleanPreferencesKey("keep_screen_on_for_lyrics")
        val original = context.playbackPreferencesDataStore.data.first()[key]
        try {
            context.playbackPreferencesDataStore.edit { it.remove(key) }
            assertFalse(PlaybackPreferences(context).keepScreenOnForLyrics.first())
            PlaybackPreferences(context).setKeepScreenOnForLyrics(true)
            assertTrue(PlaybackPreferences(context).keepScreenOnForLyrics.first())
        } finally {
            context.playbackPreferencesDataStore.edit { preferences ->
                if (original == null) preferences.remove(key) else preferences[key] = original
            }
        }
    }
}
