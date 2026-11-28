package me.misa198.airmedy.player

import android.content.Context
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.booleanPreferencesKey
import androidx.datastore.preferences.core.intPreferencesKey
import androidx.datastore.preferences.core.stringPreferencesKey
import androidx.datastore.preferences.preferencesDataStore
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.map

internal val Context.playbackPreferencesDataStore by preferencesDataStore(name = "playback_preferences")
private val CrossfadeSecondsKey = intPreferencesKey("crossfade_seconds")
private val LastEnabledCrossfadeSecondsKey = intPreferencesKey("last_enabled_crossfade_seconds")
private val BlendArtworkDuringCrossfadeKey = booleanPreferencesKey("blend_artwork_during_crossfade")
private val ShowFullscreenQualityBadgeKey = booleanPreferencesKey("show_fullscreen_quality_badge")
private val LivingArtworkBackgroundKey = booleanPreferencesKey("living_artwork_background")
private val LivingArtworkStyleKey = stringPreferencesKey("living_artwork_style")
private val KeepScreenOnForLyricsKey = booleanPreferencesKey("keep_screen_on_for_lyrics")

/** Animation drawn where the background is set to Living artwork; values match the macOS setting. */
internal enum class LivingArtworkStyle(val storageValue: String) {
    Mesh("mesh"),
    Blurred("blurred");

    companion object {
        fun fromStorage(value: String?): LivingArtworkStyle = entries.firstOrNull { it.storageValue == value } ?: Mesh
    }
}

internal data class CrossfadeSettings(
    val seconds: Int,
    val lastEnabledSeconds: Int,
    val blendArtworkDuringCrossfade: Boolean,
)

/** Persistent playback options, deliberately separate from the resumable queue session. */
internal class PlaybackPreferences(private val context: Context) {
    val settings: Flow<CrossfadeSettings> = context.playbackPreferencesDataStore.data.map { preferences ->
        val seconds = clampCrossfadeSeconds(preferences[CrossfadeSecondsKey] ?: CrossfadeDisabledSeconds)
        CrossfadeSettings(
            seconds = seconds,
            lastEnabledSeconds = clampEnabledCrossfadeSeconds(
                preferences[LastEnabledCrossfadeSecondsKey] ?: CrossfadeDefaultSeconds,
            ),
            blendArtworkDuringCrossfade = preferences[BlendArtworkDuringCrossfadeKey] ?: true,
        )
    }

    val livingArtworkBackground: Flow<Boolean> = context.playbackPreferencesDataStore.data.map {
        it[LivingArtworkBackgroundKey] ?: true
    }

    suspend fun setLivingArtworkBackground(enabled: Boolean) {
        context.playbackPreferencesDataStore.edit { it[LivingArtworkBackgroundKey] = enabled }
    }

    val livingArtworkStyle: Flow<LivingArtworkStyle> = context.playbackPreferencesDataStore.data.map {
        LivingArtworkStyle.fromStorage(it[LivingArtworkStyleKey])
    }

    suspend fun setLivingArtworkStyle(style: LivingArtworkStyle) {
        context.playbackPreferencesDataStore.edit { it[LivingArtworkStyleKey] = style.storageValue }
    }

    val crossfadeSeconds: Flow<Int> = settings.map { it.seconds }
    val showFullscreenQualityBadge: Flow<Boolean> = context.playbackPreferencesDataStore.data.map {
        it[ShowFullscreenQualityBadgeKey] ?: true
    }
    val keepScreenOnForLyrics: Flow<Boolean> = context.playbackPreferencesDataStore.data.map {
        it[KeepScreenOnForLyricsKey] ?: false
    }

    suspend fun setCrossfadeSeconds(seconds: Int) {
        context.playbackPreferencesDataStore.edit { preferences ->
            val clamped = clampCrossfadeSeconds(seconds)
            preferences[CrossfadeSecondsKey] = clamped
            if (clamped > CrossfadeDisabledSeconds) {
                preferences[LastEnabledCrossfadeSecondsKey] = clamped
            }
        }
    }

    suspend fun setBlendArtworkDuringCrossfade(enabled: Boolean) {
        context.playbackPreferencesDataStore.edit { preferences ->
            preferences[BlendArtworkDuringCrossfadeKey] = enabled
        }
    }

    suspend fun setShowFullscreenQualityBadge(enabled: Boolean) {
        context.playbackPreferencesDataStore.edit { it[ShowFullscreenQualityBadgeKey] = enabled }
    }

    suspend fun setKeepScreenOnForLyrics(enabled: Boolean) {
        context.playbackPreferencesDataStore.edit { it[KeepScreenOnForLyricsKey] = enabled }
    }
}

internal const val CrossfadeDisabledSeconds = 0
internal const val CrossfadeDefaultSeconds = 4
internal const val CrossfadeMaxSeconds = 12

internal fun clampCrossfadeSeconds(seconds: Int): Int = seconds.coerceIn(CrossfadeDisabledSeconds, CrossfadeMaxSeconds)
internal fun clampEnabledCrossfadeSeconds(seconds: Int): Int = seconds.coerceIn(1, CrossfadeMaxSeconds)
