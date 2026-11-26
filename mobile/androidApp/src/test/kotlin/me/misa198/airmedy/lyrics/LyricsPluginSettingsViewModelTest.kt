package me.misa198.airmedy.lyrics

import java.io.IOException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.test.setMain
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class LyricsPluginSettingsViewModelTest {
    @Test
    fun persistsReorderAndRestoresSavedPreferencesWhenWriteFails() = runTest {
        Dispatchers.setMain(StandardTestDispatcher(testScheduler))
        try {
            val settings = Settings()
            val model = LyricsPluginSettingsViewModel(LyricsPluginService(Store(), settings))
            model.dispatch(LyricsPluginSettingsAction.Reload)
            runCurrent()

            model.dispatch(LyricsPluginSettingsAction.MoveProvider("lrc-red", 1))
            assertEquals("lrc-red", model.uiState.value.preferences?.providers?.last()?.id)
            assertTrue(model.uiState.value.busy)
            runCurrent()
            assertEquals("lrc-red", settings.saved.providers.last().id)
            assertFalse(model.uiState.value.busy)

            settings.fail = true
            model.dispatch(LyricsPluginSettingsAction.ToggleFormat(LyricsFormat.TTML, false))
            assertEquals(setOf(LyricsFormat.TTML), model.uiState.value.preferences?.disabledFormats)
            runCurrent()
            assertEquals(settings.saved, model.uiState.value.preferences)
            assertEquals(LyricsPluginSettingsFailure.Save, model.uiState.value.failure)
            assertFalse(model.uiState.value.busy)
        } finally {
            Dispatchers.resetMain()
        }
    }

    @Test
    fun installationWaitsForInitialLoadThenRefreshesProvidersAndReportsInvalidArchives() = runTest {
        Dispatchers.setMain(StandardTestDispatcher(testScheduler))
        try {
            val loadGate = CompletableDeferred<Unit>()
            val settings = Settings(loadGate)
            val model = LyricsPluginSettingsViewModel(LyricsPluginService(Store(), settings))
            model.dispatch(LyricsPluginSettingsAction.Reload)
            model.install { byteArrayOf(1) }
            runCurrent()
            assertTrue(model.uiState.value.busy)
            assertEquals(LyricsPluginPreferences.bundledIds, settings.saved.providers.map { it.id })

            loadGate.complete(Unit)
            runCurrent()
            assertEquals(LyricsProviderPreference("custom", true), settings.saved.providers.last())
            assertEquals("Custom provider", model.uiState.value.providerNames["custom"])
            assertEquals(settings.saved, model.uiState.value.preferences)
            assertFalse(model.uiState.value.busy)

            model.install { byteArrayOf() }
            runCurrent()
            assertEquals(settings.saved, model.uiState.value.preferences)
            assertEquals(LyricsPluginSettingsFailure.Install, model.uiState.value.failure)
            assertFalse(model.uiState.value.busy)
        } finally {
            Dispatchers.resetMain()
        }
    }

    private class Settings(private val loadGate: CompletableDeferred<Unit>? = null) : LyricsPluginSettings {
        var saved = LyricsPluginPreferences()
        var fail = false

        override suspend fun read(): LyricsPluginPreferences {
            loadGate?.await()
            return saved
        }

        override suspend fun save(preferences: LyricsPluginPreferences) {
            if (fail) throw IOException("Write failed")
            saved = preferences
        }
    }

    private class Store : LyricsPluginStore {
        override suspend fun inspect(id: String) =
            LyricsPluginInspection(
                LyricsPluginInfo(
                    id,
                    if (id == "custom") "Custom provider" else id,
                    id in LyricsPluginPreferences.bundledIds,
                    LyricsPluginStatus.Ready,
                ),
            )

        override suspend fun install(archive: ByteArray): String {
            require(archive.isNotEmpty())
            return "custom"
        }
        override suspend fun remove(id: String): Unit = error("Unexpected removal")
    }
}
