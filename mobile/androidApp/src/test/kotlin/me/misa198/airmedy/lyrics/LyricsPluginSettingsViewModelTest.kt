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
import org.junit.Assert.assertNull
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
            assertTrue(model.uiState.value.saving)
            runCurrent()
            assertEquals("lrc-red", settings.saved.providers.last().id)
            assertFalse(model.uiState.value.busy)
            assertFalse(model.uiState.value.saving)

            settings.fail = true
            model.dispatch(LyricsPluginSettingsAction.MoveFormat(LyricsFormat.TTML, 1))
            assertEquals(LyricsFormat.TTML, model.uiState.value.preferences?.formats?.get(1))
            runCurrent()
            assertEquals(settings.saved, model.uiState.value.preferences)
            assertEquals(LyricsPluginSettingsFailure.Save, model.uiState.value.failure)
            assertFalse(model.uiState.value.busy)
            model.dispatch(LyricsPluginSettingsAction.DismissInstallError)
            assertEquals(LyricsPluginSettingsFailure.Save, model.uiState.value.failure)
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
            assertEquals("Custom provider", model.uiState.value.providers["custom"]?.name)
            assertEquals("2.3.4", model.uiState.value.providers["custom"]?.version)
            assertEquals(settings.saved, model.uiState.value.preferences)
            assertFalse(model.uiState.value.busy)

            model.install { byteArrayOf() }
            runCurrent()
            assertEquals(settings.saved, model.uiState.value.preferences)
            assertEquals(LyricsPluginSettingsFailure.Install, model.uiState.value.failure)
            assertFalse(model.uiState.value.busy)

            model.dispatch(LyricsPluginSettingsAction.DismissInstallError)
            assertNull(model.uiState.value.failure)
            assertEquals(settings.saved, model.uiState.value.preferences)

            model.install { byteArrayOf() }
            runCurrent()
            assertEquals(LyricsPluginSettingsFailure.Install, model.uiState.value.failure)
        } finally {
            Dispatchers.resetMain()
        }
    }

    @Test
    fun removesOnlyInstalledProviderAndReportsFailureWithoutDroppingItsRow() = runTest {
        Dispatchers.setMain(StandardTestDispatcher(testScheduler))
        try {
            val settings = Settings()
            val store = Store()
            val model = LyricsPluginSettingsViewModel(LyricsPluginService(store, settings))
            model.install { byteArrayOf(1) }
            runCurrent()

            model.dispatch(LyricsPluginSettingsAction.RemoveProvider("lrclib"))
            runCurrent()
            assertTrue(store.removed.isEmpty())

            store.failRemoval = true
            model.dispatch(LyricsPluginSettingsAction.RemoveProvider("custom"))
            assertTrue(model.uiState.value.busy)
            runCurrent()
            assertEquals(LyricsPluginSettingsFailure.Save, model.uiState.value.failure)
            assertEquals("Custom provider", model.uiState.value.providers["custom"]?.name)

            store.failRemoval = false
            model.dispatch(LyricsPluginSettingsAction.RemoveProvider("custom"))
            runCurrent()
            assertEquals(listOf("custom"), store.removed)
            assertEquals(LyricsPluginPreferences(), settings.saved)
            assertEquals(settings.saved, model.uiState.value.preferences)
            assertNull(model.uiState.value.providers["custom"]?.name)
            assertNull(model.uiState.value.failure)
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
        val removed = mutableListOf<String>()
        var failRemoval = false

        override suspend fun inspect(id: String) =
            LyricsPluginInspection(
                LyricsPluginInfo(
                    id,
                    if (id == "custom") "Custom provider" else id,
                    id in LyricsPluginPreferences.bundledIds,
                    LyricsPluginStatus.Ready,
                    version = if (id == "custom") "2.3.4" else null,
                ),
            )

        override suspend fun install(archive: ByteArray): String {
            require(archive.isNotEmpty())
            return "custom"
        }
        override suspend fun remove(id: String) {
            if (failRemoval) throw IOException("Removal failed")
            removed += id
        }
    }
}
