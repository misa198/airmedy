package me.misa198.airmedy

import me.misa198.airmedy.sync.SyncIncompatibility
import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.flowOf
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.Job
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.delay
import me.misa198.airmedy.pairing.DesktopRouteStore
import me.misa198.airmedy.pairing.PairingFailure
import me.misa198.airmedy.pairing.PairingEndpoint
import me.misa198.airmedy.pairing.PairingQrParser
import me.misa198.airmedy.pairing.PairingResult
import me.misa198.airmedy.pairing.MobilePairingUseCase
import me.misa198.airmedy.pairing.PairedDesktop
import me.misa198.airmedy.pairing.SyncSession
import me.misa198.airmedy.pairing.TrustedDesktopDiscovery
import me.misa198.airmedy.sync.AndroidSyncState
import me.misa198.airmedy.sync.AndroidSyncRuntime
import me.misa198.airmedy.pairing.PairingPreferences
import me.misa198.airmedy.sync.AndroidPlaylistReconciliationTransport
import me.misa198.airmedy.sync.PlaylistReconciliationClock
import me.misa198.airmedy.sync.PlaylistReconciliationCoordinator
import me.misa198.airmedy.sync.PlaylistReconciliationPublisher
import me.misa198.airmedy.sync.PlaylistSyncProtocol
import me.misa198.airmedy.sync.LibraryAnalysisProgress

import android.util.Log

data class SyncUiState(
    val localNetworkAccess: LocalNetworkAccess = LocalNetworkAccess.Granted,
    val desktop: PairedDesktop? = null,
    val isMqttConnected: Boolean = false,
    /** The desktop refused the latest session; the pairing is kept until the user revokes it. */
    val incompatibility: SyncIncompatibility? = null,
    val isPairing: Boolean = false,
    val failure: PairingFailure? = null,
    val librarySync: AndroidSyncState = AndroidSyncState.Idle,
    val lastSyncedAtMillis: Long? = null,
    val libraryAnalysis: LibraryAnalysisProgress = LibraryAnalysisProgress(),
    val libraryAnalysisEnabled: Boolean = false,
)

class SyncViewModel(
    private val pairing: MobilePairingUseCase,
    private val mqttSession: SyncSession,
    private val discovery: TrustedDesktopDiscovery,
    private val onSyncRequest: (String, PairingEndpoint, SyncSession) -> Unit = { _, _, _ -> },
    private val onPlaylistReconciliationRequest: suspend (String) -> Unit = {},
    private val onBeforeUnpair: suspend () -> Unit = {},
    private val isForegroundSyncRunning: () -> Boolean = { AndroidSyncRuntime.state.value is AndroidSyncState.Running },
    lastSyncedAt: Flow<Long?> = flowOf(null),
    libraryAnalysis: Flow<LibraryAnalysisProgress> = flowOf(LibraryAnalysisProgress()),
    libraryAnalysisEnabled: Flow<Boolean> = flowOf(false),
    initialLocalNetworkAccess: LocalNetworkAccess = LocalNetworkAccess.Granted,
    private val onLocalNetworkAccessRevoked: () -> Unit = {},
    private val routes: DesktopRouteStore? = null,
    /** True while foreground sync runs or the desktop prepares a plan; the session must stay open. */
    syncHold: Flow<Boolean> = flowOf(false),
    private val onSyncAborted: suspend (String) -> Unit = {},
) : ViewModel() {
    private val _uiState = MutableStateFlow(SyncUiState(localNetworkAccess = initialLocalNetworkAccess))
    val uiState: StateFlow<SyncUiState> = _uiState.asStateFlow()

    /** Reconnection runs only while the app is visible; an open session survives backgrounding. */
    private var appForeground = true
    private var discoverySession = false
    private var discoveryEndpoint: PairingEndpoint? = null
    private var syncWasRunning = false
    private var pairingJob: Job? = null
    private var pendingPairingLink: String? = null
    private var reconciliationJob: Job? = null
    private var reconnectJob: Job? = null
    private var discoveryWindow: Job? = null
    private var idleDisconnectJob: Job? = null
    private var externalHold = false

    init {
        viewModelScope.launch {
            lastSyncedAt.collectLatest { timestamp ->
                _uiState.update { it.copy(lastSyncedAtMillis = timestamp) }
            }
        }
        viewModelScope.launch {
            libraryAnalysis.collectLatest { progress ->
                _uiState.update { it.copy(libraryAnalysis = progress) }
            }
        }
        viewModelScope.launch {
            libraryAnalysisEnabled.collectLatest { enabled ->
                _uiState.update { it.copy(libraryAnalysisEnabled = enabled) }
            }
        }
        viewModelScope.launch {
            pairing.pairedDesktop.collectLatest { desktop ->
                Log.d(LogTag, "Paired desktop updated: ${desktop?.desktopId} (${desktop?.displayName})")
                _uiState.update { it.copy(desktop = desktop, isPairing = false, failure = null) }
                if (desktop == null) {
                    reconnectJob?.cancel()
                    stopDiscovery()
                    discoverySession = false
                    discoveryEndpoint = null
                    mqttSession.disconnect()
                } else requestReconnect()
            }
        }
        viewModelScope.launch {
            mqttSession.syncRequests.collectLatest { request ->
                if (!hasNetworkAccess()) return@collectLatest
                Log.i(LogTag, "Handling sync request in ViewModel")
                mqttSession.connectedEndpoint.value?.let { endpoint -> onSyncRequest(request, endpoint, mqttSession) }
            }
        }
        viewModelScope.launch {
            mqttSession.playlistReconciliationRequests.collectLatest { request ->
                reconciliationJob?.cancelAndJoin()
                if (!hasNetworkAccess()) return@collectLatest
                Log.i(LogTag, "Handling playlist reconciliation request")
                val job = viewModelScope.launch { onPlaylistReconciliationRequest(request) }
                reconciliationJob = job
                holdChanged()
                viewModelScope.launch { job.join(); holdChanged() }
            }
        }
        viewModelScope.launch {
            mqttSession.syncAborts.collectLatest { payload ->
                if (!hasNetworkAccess()) return@collectLatest
                Log.i(LogTag, "Desktop stopped preparing a sync plan")
                onSyncAborted(payload)
            }
        }
        viewModelScope.launch {
            syncHold.collectLatest { held ->
                externalHold = held
                holdChanged()
            }
        }
        viewModelScope.launch {
            AndroidSyncRuntime.state.collectLatest { state ->
                Log.d(LogTag, "AndroidSyncRuntime state changed to: $state")
                _uiState.update { it.copy(librarySync = state) }
                if (state is AndroidSyncState.Running) {
                    syncWasRunning = true
                    stopDiscovery()
                } else if (syncWasRunning) {
                    syncWasRunning = false
                    requestReconnect()
                }
            }
        }
        viewModelScope.launch {
            mqttSession.incompatibility.collectLatest { incompatibility ->
                if (incompatibility != null) Log.w(LogTag, "Desktop refused sync: $incompatibility")
                _uiState.update { it.copy(incompatibility = incompatibility) }
            }
        }
        viewModelScope.launch {
            mqttSession.isConnected.collectLatest { connected ->
                Log.d(LogTag, "MQTT isConnected: $connected")
                val wasConnected = _uiState.value.isMqttConnected
                _uiState.update { it.copy(isMqttConnected = connected) }
                if (connected) stopDiscovery() else if (wasConnected) requestReconnect()
            }
        }
        viewModelScope.launch {
            mqttSession.connectedEndpoint.collectLatest { endpoint ->
                val desktop = _uiState.value.desktop ?: return@collectLatest
                if (endpoint != null) routes?.saveVerifiedRoute(desktop.desktopId, endpoint)
            }
        }
        viewModelScope.launch {
            discovery.endpoints.collectLatest { endpoint ->
                val desktop = _uiState.value.desktop ?: return@collectLatest
                if (!canReconnect()) return@collectLatest
                Log.i(LogTag, "Discovered trusted desktop endpoint via mDNS: $endpoint")
                discoverySession = true
                discoveryEndpoint = endpoint
                val mobileId = pairing.mobileId()
                if (hasNetworkAccess()) mqttSession.connect(desktop, endpoint, mobileId, reconnect = true)
            }
        }
        viewModelScope.launch {
            discovery.unavailableEndpoints.collectLatest { endpoint ->
                if (discoverySession && endpoint == discoveryEndpoint) {
                    Log.w(LogTag, "mDNS endpoint became unavailable: $endpoint")
                    mqttSession.stopReconnecting()
                }
            }
        }
    }

    internal companion object {
        private const val LogTag = "AirmedySyncViewModel"
        const val ReconnectDebounceMillis = 750L
        /** Long enough for a DNS-SD browse and resolve; bounds radio use when the Mac is away. */
        const val DiscoveryWindowMillis = 15_000L
        const val BackgroundIdleMillis = 5 * 60_000L
    }

    fun acceptsQr(raw: String): Boolean = PairingQrParser.parse(raw).isSuccess

    fun pair(raw: String) {
        if (!hasNetworkAccess() || _uiState.value.desktop != null || _uiState.value.isPairing) return
        pairingJob = viewModelScope.launch {
            _uiState.update { it.copy(isPairing = true, failure = null) }
            val result = pairing.pair(raw)
            currentCoroutineContext().ensureActive()
            when (result) {
                is PairingResult.Paired -> _uiState.update { it.copy(desktop = result.desktop, isPairing = false) }
                is PairingResult.Failed -> _uiState.update { it.copy(isPairing = false, failure = result.failure) }
            }
        }
    }

    /**
     * Pairs from an `airmedy://pair/v2` link opened outside the scanner (copied from desktop). Unlike a
     * scan, the link can arrive before Local Network access is granted; it then waits for the grant.
     */
    fun openPairingLink(raw: String) {
        val state = _uiState.value
        when {
            !acceptsQr(raw) -> _uiState.update { it.copy(failure = PairingFailure.InvalidQr("Unsupported pairing link")) }
            state.desktop != null -> _uiState.update { it.copy(failure = PairingFailure.AlreadyPaired) }
            state.isPairing -> Unit
            !hasNetworkAccess() -> pendingPairingLink = raw
            else -> pair(raw)
        }
    }

    fun clearFailure() = _uiState.update { it.copy(failure = null) }

    fun setLocalNetworkAccess(access: LocalNetworkAccess) {
        if (_uiState.value.localNetworkAccess == access) return
        val wasGranted = hasNetworkAccess()
        _uiState.update { it.copy(localNetworkAccess = access, isPairing = false) }
        if (hasNetworkAccess()) {
            requestReconnect()
            pendingPairingLink?.let { link -> pendingPairingLink = null; pair(link) }
        } else {
            pairingJob?.cancel()
            reconciliationJob?.cancel()
            reconnectJob?.cancel()
            discoveryWindow?.cancel()
            discovery.stop()
            discoverySession = false
            discoveryEndpoint = null
            mqttSession.disconnect()
            _uiState.update { it.copy(isMqttConnected = false) }
            if (wasGranted) onLocalNetworkAccessRevoked()
        }
    }

    private fun hasNetworkAccess() = _uiState.value.localNetworkAccess == LocalNetworkAccess.Granted

    private fun canReconnect(): Boolean =
        hasNetworkAccess() && appForeground && _uiState.value.desktop != null &&
            !_uiState.value.isMqttConnected && !isForegroundSyncRunning()

    /** Foreground, network and session-loss triggers arrive in bursts; reconnect once they settle. */
    private fun requestReconnect() {
        reconnectJob?.cancel()
        reconnectJob = viewModelScope.launch {
            delay(ReconnectDebounceMillis)
            reconnect()
        }
    }

    /**
     * Tries the last route the desktop accepted (else the QR route) and, in parallel, a short mDNS
     * browse that finds the desktop after its address changed. Both stop once a session connects.
     */
    private suspend fun reconnect() {
        if (!canReconnect()) return
        val desktop = _uiState.value.desktop ?: return
        val route = routes?.lastVerifiedRoute(desktop.desktopId)
            ?: desktop.host?.let { host -> desktop.port?.let { PairingEndpoint(host, it) } }
        val mobileId = pairing.mobileId()
        if (!canReconnect() || _uiState.value.desktop?.desktopId != desktop.desktopId) return
        if (route != null) {
            discoverySession = false
            discoveryEndpoint = null
            mqttSession.connect(desktop, route, mobileId, reconnect = false)
        }
        discovery.start(desktop)
        discoveryWindow?.cancel()
        discoveryWindow = viewModelScope.launch {
            delay(DiscoveryWindowMillis)
            stopDiscovery()
        }
    }

    private fun stopDiscovery() {
        discoveryWindow?.cancel()
        discoveryWindow = null
        discovery.stop()
        if (discoverySession) mqttSession.stopReconnecting()
    }

    fun onAppForeground() {
        appForeground = true
        idleDisconnectJob?.cancel()
        idleDisconnectJob = null
        requestReconnect()
    }

    fun onAppBackground() {
        appForeground = false
        reconnectJob?.cancel()
        stopDiscovery()
        scheduleIdleDisconnect()
    }

    private fun isHeld(): Boolean = externalHold || reconciliationJob?.isActive == true

    /** A hold pauses the idle timer; once it ends in the background, the full timeout starts again. */
    private fun holdChanged() {
        if (isHeld()) {
            idleDisconnectJob?.cancel()
            idleDisconnectJob = null
        } else if (!appForeground && idleDisconnectJob == null) {
            scheduleIdleDisconnect()
        }
    }

    /** Closes a background session after [BackgroundIdleMillis], so keep-alives stop waking the radio. */
    private fun scheduleIdleDisconnect() {
        idleDisconnectJob?.cancel()
        idleDisconnectJob = null
        if (appForeground || isHeld()) return
        idleDisconnectJob = viewModelScope.launch {
            delay(BackgroundIdleMillis)
            if (appForeground || isHeld()) return@launch
            Log.i(LogTag, "Closing the idle background sync session")
            stopDiscovery()
            mqttSession.disconnect()
        }
    }

    /** The default network became available or its addresses changed. */
    fun onNetworkAvailable() = requestReconnect()

    /**
     * The network the session used is gone, so the socket is dead even if MQTT has not noticed yet.
     * Close it now; the session-loss path reconnects on the new network. A foreground transfer owns
     * the session and handles its own loss.
     */
    fun onNetworkLost() {
        if (!_uiState.value.isMqttConnected || isForegroundSyncRunning()) return
        Log.i(LogTag, "Default network lost; closing the sync session")
        mqttSession.disconnect()
    }

    /** Opening Sync Settings doubles as a manual reconnect. */
    fun onSyncScreenVisible() = requestReconnect()

    fun unpair() {
        if (_uiState.value.librarySync is AndroidSyncState.Running) return
        viewModelScope.launch { onBeforeUnpair(); pairing.unpair() }
    }

    override fun onCleared() {
        discovery.stop()
        if (_uiState.value.librarySync !is AndroidSyncState.Running) mqttSession.disconnect()
    }

    class Factory(
        private val pairing: MobilePairingUseCase,
        private val mqttSession: SyncSession,
        private val discovery: TrustedDesktopDiscovery,
        private val onSyncRequest: (String, PairingEndpoint, SyncSession) -> Unit = { _, _, _ -> },
        private val onPlaylistReconciliationRequest: suspend (String) -> Unit = {},
        private val onBeforeUnpair: suspend () -> Unit = {},
        private val lastSyncedAt: Flow<Long?> = flowOf(null),
        private val libraryAnalysis: Flow<LibraryAnalysisProgress> = flowOf(LibraryAnalysisProgress()),
        private val libraryAnalysisEnabled: Flow<Boolean> = flowOf(false),
        private val initialLocalNetworkAccess: LocalNetworkAccess = LocalNetworkAccess.Granted,
        private val onLocalNetworkAccessRevoked: () -> Unit = {},
        private val routes: DesktopRouteStore? = null,
        private val syncHold: Flow<Boolean> = flowOf(false),
        private val onSyncAborted: suspend (String) -> Unit = {},
    ) : ViewModelProvider.Factory {
        @Suppress("UNCHECKED_CAST")
        override fun <T : ViewModel> create(modelClass: Class<T>): T {
            check(modelClass.isAssignableFrom(SyncViewModel::class.java))
            return SyncViewModel(pairing, mqttSession, discovery, onSyncRequest, onPlaylistReconciliationRequest, onBeforeUnpair, lastSyncedAt = lastSyncedAt, libraryAnalysis = libraryAnalysis, libraryAnalysisEnabled = libraryAnalysisEnabled, initialLocalNetworkAccess = initialLocalNetworkAccess, onLocalNetworkAccessRevoked = onLocalNetworkAccessRevoked, routes = routes, syncHold = syncHold, onSyncAborted = onSyncAborted) as T
        }
    }
}
