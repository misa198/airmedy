package me.misa198.airmedy.lyrics

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import androidx.lifecycle.viewmodel.initializer
import androidx.lifecycle.viewmodel.viewModelFactory
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch

internal data class LyricsPluginSettingsState(
    val preferences: LyricsPluginPreferences? = null,
    val providerNames: Map<String, String> = emptyMap(),
    val busy: Boolean = false,
    val failure: LyricsPluginSettingsFailure? = null,
)

internal enum class LyricsPluginSettingsFailure { Load, Save, Install }

internal sealed interface LyricsPluginSettingsAction {
    data object Reload : LyricsPluginSettingsAction
    data object DismissInstallError : LyricsPluginSettingsAction
    data class ToggleProvider(val id: String, val enabled: Boolean) : LyricsPluginSettingsAction
    data class ToggleFormat(val format: LyricsFormat, val enabled: Boolean) : LyricsPluginSettingsAction
    data class MoveProvider(val id: String, val to: Int) : LyricsPluginSettingsAction
    data class MoveFormat(val format: LyricsFormat, val to: Int) : LyricsPluginSettingsAction
    data class RemoveProvider(val id: String) : LyricsPluginSettingsAction
}

internal class LyricsPluginSettingsViewModel(private val service: LyricsPluginService) : ViewModel() {
    private val state = MutableStateFlow(LyricsPluginSettingsState())
    val uiState = state.asStateFlow()

    fun dispatch(action: LyricsPluginSettingsAction) {
        val previous = state.value
        if (previous.busy) return
        if (action == LyricsPluginSettingsAction.DismissInstallError) {
            if (previous.failure == LyricsPluginSettingsFailure.Install) {
                state.value = previous.copy(failure = null)
            }
            return
        }
        if (action == LyricsPluginSettingsAction.Reload) {
            state.value = previous.copy(busy = true, failure = null)
            viewModelScope.launch { state.value = load(previous) }
            return
        }
        val preferences = previous.preferences ?: return
        if (action is LyricsPluginSettingsAction.RemoveProvider) {
            val id = action.id
            if (id in LyricsPluginPreferences.bundledIds || preferences.providers.none { it.id == id }) return
            state.value = previous.copy(busy = true, failure = null)
            viewModelScope.launch {
                state.value = recover(previous, LyricsPluginSettingsFailure.Save) {
                    service.remove(id)
                    load(previous)
                }
            }
            return
        }
        val preview = preferences.applying(action)
        if (preview == preferences) return
        state.value = previous.copy(preferences = preview, busy = true, failure = null)
        viewModelScope.launch {
            state.value = recover(previous, LyricsPluginSettingsFailure.Save) {
                previous.copy(preferences = service.updatePreferences { it.applying(action) }, failure = null)
            }
        }
    }

    fun install(readArchive: suspend () -> ByteArray) {
        viewModelScope.launch {
            val previous = uiState.first { !it.busy }
            state.value = previous.copy(busy = true, failure = null)
            state.value = recover(previous, LyricsPluginSettingsFailure.Install) {
                service.install(readArchive())
                load(previous)
            }
        }
    }

    private suspend fun load(previous: LyricsPluginSettingsState) =
        recover(previous, LyricsPluginSettingsFailure.Load) {
            val names = service.list().associate { it.id to it.name }
            LyricsPluginSettingsState(service.preferences(), names)
        }

    private suspend fun recover(
        previous: LyricsPluginSettingsState,
        failure: LyricsPluginSettingsFailure,
        update: suspend () -> LyricsPluginSettingsState,
    ): LyricsPluginSettingsState = try {
        update()
    } catch (cancelled: CancellationException) {
        throw cancelled
    } catch (_: Exception) {
        previous.copy(failure = failure)
    }

    companion object {
        fun factory(service: LyricsPluginService) = viewModelFactory {
            initializer { LyricsPluginSettingsViewModel(service) }
        }
    }
}

private fun LyricsPluginPreferences.applying(action: LyricsPluginSettingsAction): LyricsPluginPreferences =
    when (action) {
        LyricsPluginSettingsAction.Reload, LyricsPluginSettingsAction.DismissInstallError,
        is LyricsPluginSettingsAction.RemoveProvider -> this
        is LyricsPluginSettingsAction.ToggleProvider -> copy(
            providers = providers.map { if (it.id == action.id) it.copy(enabled = action.enabled) else it },
        )
        is LyricsPluginSettingsAction.ToggleFormat -> copy(
            disabledFormats = if (action.enabled) disabledFormats - action.format else disabledFormats + action.format,
        )
        is LyricsPluginSettingsAction.MoveProvider -> copy(
            providers = providers.moved(providers.indexOfFirst { it.id == action.id }, action.to),
        )
        is LyricsPluginSettingsAction.MoveFormat -> copy(formats = formats.moved(formats.indexOf(action.format), action.to))
    }

private fun <T> List<T>.moved(from: Int, to: Int): List<T> {
    if (from !in indices || to !in indices || from == to) return this
    return toMutableList().apply { add(to, removeAt(from)) }
}
