package me.misa198.airmedy

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.test.setMain
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.CancellationException
import java.util.Base64
import me.misa198.airmedy.pairing.DesktopRouteStore
import me.misa198.airmedy.pairing.MobileIdentity
import me.misa198.airmedy.pairing.MobilePairingUseCase
import me.misa198.airmedy.pairing.PairingBindingStore
import me.misa198.airmedy.pairing.PairingClock
import me.misa198.airmedy.pairing.PairingEndpoint
import me.misa198.airmedy.pairing.PairingFailure
import me.misa198.airmedy.pairing.PairingIdGenerator
import me.misa198.airmedy.pairing.PairingIdentityProvider
import me.misa198.airmedy.pairing.PairingTransport
import me.misa198.airmedy.pairing.PairedDesktop
import me.misa198.airmedy.pairing.SyncSession
import me.misa198.airmedy.pairing.TransportResult
import me.misa198.airmedy.pairing.TrustedDesktopDiscovery
import me.misa198.airmedy.sync.AndroidSyncRuntime
import me.misa198.airmedy.sync.AndroidSyncState
import me.misa198.airmedy.sync.SyncIncompatibility
import org.junit.After
import org.junit.Before
import org.junit.Test
import org.junit.Assert.assertEquals

@OptIn(ExperimentalCoroutinesApi::class)
class SyncViewModelTest {
    @Before
    fun resetSyncRuntime() = AndroidSyncRuntime.idle()

    @After
    fun tearDown() {
        AndroidSyncRuntime.idle()
        Dispatchers.resetMain()
    }

    @Test
    fun foregroundTriesVerifiedRouteAndDiscoversUntilASessionConnects() = runTest {
        Dispatchers.setMain(StandardTestDispatcher(testScheduler))
        val desktop = PairedDesktop(DesktopId, "Studio Mac", ByteArray(32), "192.168.1.20", 1883)
        val routes = FakeRoutes(DesktopId to PairingEndpoint("192.168.1.30", 1883))
        val session = FakeSyncSession()
        val discovery = FakeDiscovery()
        SyncViewModel(useCase(FakeBindings(desktop)), session, discovery, routes = routes)
        settle()

        // The last accepted route wins over the QR route; mDNS runs alongside it.
        assertEquals(listOf(FakeSyncSession.Connect(PairingEndpoint("192.168.1.30", 1883), false)), session.connects)
        assertEquals(1, discovery.active)

        discovery.emit(PairingEndpoint("192.168.1.40", 1883))
        runCurrent()
        assertEquals(FakeSyncSession.Connect(PairingEndpoint("192.168.1.40", 1883), true), session.connects.last())

        session.setEndpoint(PairingEndpoint("192.168.1.40", 1883))
        session.setConnected(true)
        runCurrent()
        assertEquals(0, discovery.active)
        assertEquals(1, session.stopReconnectCalls)
        assertEquals(PairingEndpoint("192.168.1.40", 1883), routes.lastVerifiedRoute(DesktopId))
    }

    @Test
    fun discoveryIsBoundedAndStopsWhenTheAppIsHidden() = runTest {
        Dispatchers.setMain(StandardTestDispatcher(testScheduler))
        val discovery = FakeDiscovery()
        val viewModel = SyncViewModel(useCase(FakeBindings(PairedDesktop(DesktopId, "Studio Mac", ByteArray(32)))), FakeSyncSession(), discovery)
        settle()
        assertEquals(1, discovery.active)

        advanceTimeBy(SyncViewModel.DiscoveryWindowMillis + 1)
        runCurrent()
        assertEquals(0, discovery.active)

        viewModel.onAppForeground()
        settle()
        assertEquals(1, discovery.active)
        viewModel.onAppBackground()
        runCurrent()
        assertEquals(0, discovery.active)

        // Hidden apps ignore network changes and late discoveries.
        val starts = discovery.startedDesktopIds.size
        viewModel.onNetworkAvailable()
        settle()
        assertEquals(starts, discovery.startedDesktopIds.size)
    }

    @Test
    fun foregroundAndNetworkBurstsCoalesceIntoOneAttempt() = runTest {
        Dispatchers.setMain(StandardTestDispatcher(testScheduler))
        val session = FakeSyncSession()
        val viewModel = SyncViewModel(
            useCase(FakeBindings(PairedDesktop(DesktopId, "Studio Mac", ByteArray(32), "192.168.1.20", 1883))),
            session,
            FakeDiscovery(),
        )
        settle()
        val attempts = session.connects.size

        viewModel.onAppForeground()
        viewModel.onNetworkAvailable()
        viewModel.onNetworkAvailable()
        settle()
        assertEquals(attempts + 1, session.connects.size)
    }

    @Test
    fun lostSessionReconnectsWhileVisible() = runTest {
        Dispatchers.setMain(StandardTestDispatcher(testScheduler))
        val session = FakeSyncSession()
        val discovery = FakeDiscovery()
        SyncViewModel(
            useCase(FakeBindings(PairedDesktop(DesktopId, "Studio Mac", ByteArray(32), "192.168.1.20", 1883))),
            session,
            discovery,
        )
        settle()
        session.setConnected(true)
        runCurrent()
        val attempts = session.connects.size

        session.setConnected(false)
        settle()
        assertEquals(attempts + 1, session.connects.size)
        assertEquals(1, discovery.active)
    }

    @Test
    fun backgroundSessionClosesAfterTheIdleTimeoutAndStaysClosedUntilForeground() = runTest {
        Dispatchers.setMain(StandardTestDispatcher(testScheduler))
        val session = FakeSyncSession()
        val viewModel = connectedViewModel(session)

        viewModel.onAppBackground()
        advanceTimeBy(SyncViewModel.BackgroundIdleMillis - 1)
        runCurrent()
        assertEquals(0, session.disconnectCalls)
        advanceTimeBy(2)
        runCurrent()
        assertEquals(1, session.disconnectCalls)

        // Losing the session in the background does not start reconnecting.
        val attempts = session.connects.size
        settle()
        assertEquals(attempts, session.connects.size)

        viewModel.onAppForeground()
        settle()
        assertEquals(attempts + 1, session.connects.size)
    }

    @Test
    fun returningToTheForegroundCancelsTheIdleTimeout() = runTest {
        Dispatchers.setMain(StandardTestDispatcher(testScheduler))
        val session = FakeSyncSession()
        val viewModel = connectedViewModel(session)

        viewModel.onAppBackground()
        advanceTimeBy(SyncViewModel.BackgroundIdleMillis / 2)
        viewModel.onAppForeground()
        advanceTimeBy(SyncViewModel.BackgroundIdleMillis)
        runCurrent()
        assertEquals(0, session.disconnectCalls)
    }

    @Test
    fun planPreparationHoldsTheSessionAndItsEndRestartsTheFullTimeout() = runTest {
        Dispatchers.setMain(StandardTestDispatcher(testScheduler))
        val session = FakeSyncSession()
        val hold = MutableStateFlow(false)
        val viewModel = connectedViewModel(session, hold)

        viewModel.onAppBackground()
        advanceTimeBy(SyncViewModel.BackgroundIdleMillis - 1_000)
        hold.value = true
        advanceTimeBy(SyncViewModel.BackgroundIdleMillis * 3)
        runCurrent()
        assertEquals(0, session.disconnectCalls)

        // Preparation failed or ended: the background timeout starts over in full.
        hold.value = false
        advanceTimeBy(SyncViewModel.BackgroundIdleMillis - 1)
        runCurrent()
        assertEquals(0, session.disconnectCalls)
        advanceTimeBy(2)
        runCurrent()
        assertEquals(1, session.disconnectCalls)
    }

    @Test
    fun reconciliationHoldsTheBackgroundSession() = runTest {
        Dispatchers.setMain(StandardTestDispatcher(testScheduler))
        val session = FakeSyncSession()
        val finish = kotlinx.coroutines.CompletableDeferred<Unit>()
        val viewModel = connectedViewModel(session, onReconciliation = { finish.await() })

        viewModel.onAppBackground()
        session.emitReconciliation("request")
        advanceTimeBy(SyncViewModel.BackgroundIdleMillis * 2)
        runCurrent()
        assertEquals(0, session.disconnectCalls)

        finish.complete(Unit)
        runCurrent()
        advanceTimeBy(SyncViewModel.BackgroundIdleMillis + 1)
        runCurrent()
        assertEquals(1, session.disconnectCalls)
    }

    @Test
    fun forwardsAbortNoticesOnlyWithLocalNetworkAccess() = runTest {
        Dispatchers.setMain(StandardTestDispatcher(testScheduler))
        val session = FakeSyncSession()
        val aborts = mutableListOf<String>()
        val viewModel = SyncViewModel(
            useCase(FakeBindings(PairedDesktop(DesktopId, "Studio Mac", ByteArray(32)))), session, FakeDiscovery(),
            onSyncAborted = { aborts += it },
        )
        settle()
        session.emitAbort("abort")
        runCurrent()
        assertEquals(listOf("abort"), aborts)

        viewModel.setLocalNetworkAccess(LocalNetworkAccess.Required)
        session.emitAbort("ignored")
        runCurrent()
        assertEquals(listOf("abort"), aborts)
    }

    @Test
    fun losingTheDefaultNetworkClosesTheSessionAndReconnects() = runTest {
        Dispatchers.setMain(StandardTestDispatcher(testScheduler))
        val session = FakeSyncSession()
        val discovery = FakeDiscovery()
        val viewModel = SyncViewModel(
            useCase(FakeBindings(PairedDesktop(DesktopId, "Studio Mac", ByteArray(32), "192.168.1.20", 1883))),
            session, discovery,
        )
        settle()
        // Nothing to close while offline.
        viewModel.onNetworkLost()
        assertEquals(0, session.disconnectCalls)

        session.setConnected(true)
        runCurrent()
        val attempts = session.connects.size
        viewModel.onNetworkLost()
        runCurrent()
        assertEquals(1, session.disconnectCalls)
        settle()
        assertEquals(attempts + 1, session.connects.size)
        assertEquals(1, discovery.active)
    }

    @Test
    fun networkLossLeavesAForegroundTransferSessionAlone() = runTest {
        Dispatchers.setMain(StandardTestDispatcher(testScheduler))
        val session = FakeSyncSession(connected = true)
        val viewModel = SyncViewModel(
            useCase(FakeBindings(PairedDesktop(DesktopId, "Studio Mac", ByteArray(32)))), session, FakeDiscovery(),
            isForegroundSyncRunning = { true },
        )
        settle()
        viewModel.onNetworkLost()
        assertEquals(0, session.disconnectCalls)
    }

    private fun kotlinx.coroutines.test.TestScope.connectedViewModel(
        session: FakeSyncSession,
        hold: Flow<Boolean> = MutableStateFlow(false),
        onReconciliation: suspend (String) -> Unit = {},
    ): SyncViewModel {
        val viewModel = SyncViewModel(
            useCase(FakeBindings(PairedDesktop(DesktopId, "Studio Mac", ByteArray(32), "192.168.1.20", 1883))),
            session, FakeDiscovery(),
            onPlaylistReconciliationRequest = onReconciliation,
            syncHold = hold,
        )
        settle()
        session.setEndpoint(PairingEndpoint("192.168.1.20", 1883))
        session.setConnected(true)
        runCurrent()
        return viewModel
    }

    @Test
    fun doesNotDiscoverWithoutATrustedDesktopOrWhenAlreadyConnected() = runTest {
        Dispatchers.setMain(StandardTestDispatcher(testScheduler))
        val noDesktopDiscovery = FakeDiscovery()
        val noDesktop = SyncViewModel(useCase(FakeBindings(null)), FakeSyncSession(), noDesktopDiscovery)
        advanceUntilIdle()
        noDesktop.onAppForeground()
        noDesktop.onSyncScreenVisible()
        advanceUntilIdle()
        assertEquals(emptyList<String>(), noDesktopDiscovery.startedDesktopIds)

        val connectedSession = FakeSyncSession(connected = true)
        val connectedDiscovery = FakeDiscovery()
        val connected = SyncViewModel(
            useCase(FakeBindings(PairedDesktop(DesktopId, "Studio Mac", ByteArray(32)))),
            connectedSession,
            connectedDiscovery,
        )
        advanceUntilIdle()
        connected.onSyncScreenVisible()
        advanceUntilIdle()
        assertEquals(emptyList<String>(), connectedDiscovery.startedDesktopIds)
    }

    @Test
    fun savedQrRouteConnectsOnceWithoutBackgroundRetries() = runTest {
        Dispatchers.setMain(StandardTestDispatcher(testScheduler))
        val session = FakeSyncSession()
        val viewModel = SyncViewModel(
            useCase(FakeBindings(PairedDesktop(DesktopId, "Studio Mac", ByteArray(32), "192.168.1.20", 1883))),
            session,
            FakeDiscovery(),
        )
        advanceUntilIdle()

        assertEquals(false, session.connects.single().reconnect)
        viewModel.onAppBackground()
    }

    @Test
    fun doesNotReplaceTheForegroundSyncServiceMqttSessionWhenAppOpens() = runTest {
        Dispatchers.setMain(StandardTestDispatcher(testScheduler))
        val session = FakeSyncSession()
        SyncViewModel(
            useCase(FakeBindings(PairedDesktop(DesktopId, "Studio Mac", ByteArray(32), "192.168.1.20", 1883))),
            session,
            FakeDiscovery(),
            isForegroundSyncRunning = { true },
        )
        advanceUntilIdle()

        assertEquals(emptyList<FakeSyncSession.Connect>(), session.connects)
    }

    @Test
    fun handsTheReceivingMqttSessionToTheSyncServiceStarter() = runTest {
        Dispatchers.setMain(StandardTestDispatcher(testScheduler))
        val session = FakeSyncSession()
        val endpoint = PairingEndpoint("192.168.1.20", 1883)
        var received: Triple<String, PairingEndpoint, SyncSession>? = null
        SyncViewModel(
            useCase(FakeBindings(PairedDesktop(DesktopId, "Studio Mac", ByteArray(32)))),
            session,
            FakeDiscovery(),
            onSyncRequest = { payload, route, mqtt -> received = Triple(payload, route, mqtt) },
        )
        advanceUntilIdle()
        session.setEndpoint(endpoint)
        session.emitRequest("request")
        advanceUntilIdle()

        assertEquals(Triple("request", endpoint, session), received)
    }

    @Test
    fun doesNotUnpairWhileLibrarySyncIsRunning() = runTest {
        Dispatchers.setMain(StandardTestDispatcher(testScheduler))
        val desktop = PairedDesktop(DesktopId, "Studio Mac", ByteArray(32))
        val bindings = FakeBindings(desktop)
        var beforeUnpairCalls = 0
        val viewModel = SyncViewModel(
            useCase(bindings),
            FakeSyncSession(),
            FakeDiscovery(),
            onBeforeUnpair = { beforeUnpairCalls++ },
        )
        advanceUntilIdle()
        AndroidSyncRuntime.running()
        advanceUntilIdle()

        viewModel.unpair()
        advanceUntilIdle()

        assertEquals(0, beforeUnpairCalls)
        assertEquals(desktop, bindings.current())
    }

    @Test
    fun unpairCleansUpBeforeRemovingTheBinding() = runTest {
        Dispatchers.setMain(StandardTestDispatcher(testScheduler))
        val events = mutableListOf<String>()
        val bindings = FakeBindings(PairedDesktop(DesktopId, "Studio Mac", ByteArray(32)), events)
        val viewModel = SyncViewModel(
            useCase(bindings),
            FakeSyncSession(),
            FakeDiscovery(),
            onBeforeUnpair = { events += "cleanup" },
        )
        advanceUntilIdle()

        viewModel.unpair()
        advanceUntilIdle()

        assertEquals(listOf("cleanup", "clear"), events)
        assertEquals(null, bindings.current())
    }

    @Test
    fun exposesInsufficientStorageByteCounts() = runTest {
        Dispatchers.setMain(StandardTestDispatcher(testScheduler))
        val viewModel = SyncViewModel(useCase(FakeBindings(null)), FakeSyncSession(), FakeDiscovery())
        advanceUntilIdle()

        AndroidSyncRuntime.failed("storage", requiredBytes = 12, availableBytes = 0)
        advanceUntilIdle()

        assertEquals(AndroidSyncState.Failed("storage", 12, 0), viewModel.uiState.value.librarySync)
    }

    @Test
    fun missingPermissionBlocksStartupDiscoveryAndIncomingSyncUntilGranted() = runTest {
        Dispatchers.setMain(StandardTestDispatcher(testScheduler))
        val desktop = PairedDesktop(DesktopId, "Studio Mac", ByteArray(32), "192.168.1.20", 1883)
        val bindings = FakeBindings(desktop)
        val session = FakeSyncSession()
        val discovery = FakeDiscovery()
        var syncRequests = 0
        var reconciliationRequests = 0
        val viewModel = SyncViewModel(
            useCase(bindings), session, discovery,
            onSyncRequest = { _, _, _ -> syncRequests++ },
            onPlaylistReconciliationRequest = { reconciliationRequests++ },
            initialLocalNetworkAccess = LocalNetworkAccess.Required,
        )
        advanceUntilIdle()
        viewModel.onSyncScreenVisible()
        session.setEndpoint(PairingEndpoint("192.168.1.20", 1883))
        discovery.emit(PairingEndpoint("192.168.1.21", 1883))
        session.emitRequest("request")
        session.emitReconciliation("request")
        advanceUntilIdle()

        assertEquals(emptyList<FakeSyncSession.Connect>(), session.connects)
        assertEquals(0, discovery.active)
        assertEquals(0, syncRequests)
        assertEquals(0, reconciliationRequests)
        assertEquals(desktop, bindings.current())

        viewModel.setLocalNetworkAccess(LocalNetworkAccess.Granted)
        advanceUntilIdle()
        assertEquals(PairingEndpoint("192.168.1.20", 1883), session.connects.single().endpoint)
        assertEquals(listOf(DesktopId), discovery.startedDesktopIds)
        session.emitRequest("request")
        session.emitReconciliation("request")
        advanceUntilIdle()
        assertEquals(1, syncRequests)
        assertEquals(1, reconciliationRequests)

        viewModel.setLocalNetworkAccess(LocalNetworkAccess.Granted)
        advanceUntilIdle()
        assertEquals(1, session.connects.size)
    }

    @Test
    fun revokingPermissionStopsNetworkWorkAndRetainsThePairing() = runTest {
        Dispatchers.setMain(StandardTestDispatcher(testScheduler))
        val desktop = PairedDesktop(DesktopId, "Studio Mac", ByteArray(32), "192.168.1.20", 1883)
        val bindings = FakeBindings(desktop)
        val session = FakeSyncSession()
        val discovery = FakeDiscovery()
        var revokedCalls = 0
        var reconciliationCancelled = false
        val viewModel = SyncViewModel(
            useCase(bindings), session, discovery,
            onPlaylistReconciliationRequest = {
                try { awaitCancellation() } finally { reconciliationCancelled = true }
            },
            onLocalNetworkAccessRevoked = { revokedCalls++ },
        )
        advanceUntilIdle()
        viewModel.onSyncScreenVisible()
        session.emitReconciliation("request")
        advanceUntilIdle()
        val priorDisconnects = session.disconnectCalls
        val priorConnects = session.connects.size

        viewModel.setLocalNetworkAccess(LocalNetworkAccess.Settings)
        advanceUntilIdle()
        assertEquals(priorDisconnects + 1, session.disconnectCalls)
        assertEquals(0, discovery.active)
        assertEquals(1, revokedCalls)
        assertEquals(true, reconciliationCancelled)
        assertEquals(false, viewModel.uiState.value.isMqttConnected)
        assertEquals(desktop, bindings.current())

        AndroidSyncRuntime.running()
        advanceUntilIdle()
        AndroidSyncRuntime.idle()
        discovery.emit(PairingEndpoint("192.168.1.22", 1883))
        advanceUntilIdle()
        assertEquals(priorConnects, session.connects.size)
    }

    @Test
    fun pairingNeedsPermissionAndRevocationCancelsAnActivePairing() = runTest {
        Dispatchers.setMain(StandardTestDispatcher(testScheduler))
        var exchanges = 0
        var cancelled = false
        val viewModel = SyncViewModel(
            useCase(FakeBindings(null)) {
                exchanges++
                try { awaitCancellation() } catch (_: CancellationException) {
                    // A transport may translate cancellation into a failure; it must not reach the UI.
                    cancelled = true
                    TransportResult.Failure("cancelled")
                }
            },
            FakeSyncSession(), FakeDiscovery(),
            initialLocalNetworkAccess = LocalNetworkAccess.Required,
        )
        val key = Base64.getUrlEncoder().withoutPadding().encodeToString(ByteArray(32))
        val qr = "airmedy://pair/v2?host=192.168.1.20&port=1883&desktop_id=$DesktopId&public_key=$key"
        advanceUntilIdle()
        assertEquals(true, viewModel.acceptsQr(qr))
        viewModel.pair(qr)
        advanceUntilIdle()
        assertEquals(0, exchanges)
        assertEquals(false, viewModel.uiState.value.isPairing)

        viewModel.setLocalNetworkAccess(LocalNetworkAccess.Granted)
        viewModel.pair(qr)
        advanceUntilIdle()
        assertEquals(1, exchanges)
        assertEquals(true, viewModel.uiState.value.isPairing)

        viewModel.setLocalNetworkAccess(LocalNetworkAccess.Required)
        advanceUntilIdle()
        assertEquals(true, cancelled)
        assertEquals(false, viewModel.uiState.value.isPairing)
        assertEquals(null, viewModel.uiState.value.desktop)
        assertEquals(null, viewModel.uiState.value.failure)
    }

    @Test
    fun pairingLinkWaitsForPermissionAndReportsInvalidOrAlreadyPairedLinks() = runTest {
        Dispatchers.setMain(StandardTestDispatcher(testScheduler))
        var exchanges = 0
        val viewModel = SyncViewModel(
            useCase(FakeBindings(null)) { exchanges++; awaitCancellation() },
            FakeSyncSession(), FakeDiscovery(),
            initialLocalNetworkAccess = LocalNetworkAccess.Required,
        )
        val key = Base64.getUrlEncoder().withoutPadding().encodeToString(ByteArray(32))
        val link = "airmedy://pair/v2?host=192.168.1.20&port=1883&desktop_id=$DesktopId&public_key=$key"
        advanceUntilIdle()

        viewModel.openPairingLink("airmedy://pair/v2?host=example.com")
        assertEquals(true, viewModel.uiState.value.failure is PairingFailure.InvalidQr)

        viewModel.openPairingLink(link)
        advanceUntilIdle()
        assertEquals(0, exchanges)

        viewModel.setLocalNetworkAccess(LocalNetworkAccess.Granted)
        advanceUntilIdle()
        assertEquals(1, exchanges)
        assertEquals(true, viewModel.uiState.value.isPairing)
        assertEquals(null, viewModel.uiState.value.failure)
    }

    @Test
    fun refusedSessionExposesWhichSideMustUpdateAndKeepsThePairing() = runTest {
        Dispatchers.setMain(StandardTestDispatcher(testScheduler))
        val bindings = FakeBindings(PairedDesktop(DesktopId, "Studio Mac", ByteArray(32), "192.168.1.20", 1883))
        val session = FakeSyncSession()
        val viewModel = SyncViewModel(useCase(bindings), session, FakeDiscovery())
        advanceUntilIdle()

        session.refusal.value = SyncIncompatibility.DesktopOutdated
        advanceUntilIdle()
        assertEquals(SyncIncompatibility.DesktopOutdated, viewModel.uiState.value.incompatibility)
        assertEquals(DesktopId, viewModel.uiState.value.desktop?.desktopId)
        assertEquals(DesktopId, bindings.current()?.desktopId)

        session.refusal.value = null
        advanceUntilIdle()
        assertEquals(null, viewModel.uiState.value.incompatibility)
    }

    @Test
    fun pairingLinkReportsAnExistingDesktop() = runTest {
        Dispatchers.setMain(StandardTestDispatcher(testScheduler))
        val viewModel = SyncViewModel(useCase(FakeBindings(PairedDesktop(DesktopId, "Studio Mac", ByteArray(32)))), FakeSyncSession(), FakeDiscovery())
        val key = Base64.getUrlEncoder().withoutPadding().encodeToString(ByteArray(32))
        advanceUntilIdle()

        viewModel.openPairingLink("airmedy://pair/v2?host=192.168.1.20&port=1883&desktop_id=$DesktopId&public_key=$key")

        assertEquals(PairingFailure.AlreadyPaired, viewModel.uiState.value.failure)
    }

    private fun useCase(bindings: FakeBindings, exchange: suspend () -> TransportResult = { TransportResult.Timeout }) = MobilePairingUseCase(
        identityProvider = FakeIdentity,
        bindingStore = bindings,
        transport = object : PairingTransport {
            override suspend fun exchange(endpoint: me.misa198.airmedy.pairing.DesktopDiscovery, responseTopic: String, requestTopic: String, requestPayload: String) = exchange()
        },
        clock = object : PairingClock { override fun nowMillis() = 0L },
        ids = object : PairingIdGenerator { override fun newId() = DesktopId },
    )

    private class FakeBindings(initial: PairedDesktop?, private val events: MutableList<String>? = null) : PairingBindingStore {
        private val state = MutableStateFlow(initial)
        override val pairedDesktop: Flow<PairedDesktop?> = state
        override suspend fun current(): PairedDesktop? = state.value
        override suspend fun save(desktop: PairedDesktop) { state.value = desktop }
        override suspend fun clear() { events?.add("clear"); state.value = null }
    }

    private fun kotlinx.coroutines.test.TestScope.settle() {
        advanceTimeBy(SyncViewModel.ReconnectDebounceMillis + 1)
        runCurrent()
    }

    private class FakeRoutes(vararg initial: Pair<String, PairingEndpoint>) : DesktopRouteStore {
        private val routes = mutableMapOf(*initial)
        override suspend fun lastVerifiedRoute(desktopId: String) = routes[desktopId]
        override suspend fun saveVerifiedRoute(desktopId: String, endpoint: PairingEndpoint) { routes[desktopId] = endpoint }
    }

    private class FakeDiscovery : TrustedDesktopDiscovery {
        private val found = MutableSharedFlow<PairingEndpoint>()
        override val endpoints: Flow<PairingEndpoint> = found
        override val unavailableEndpoints: Flow<PairingEndpoint> = MutableSharedFlow()
        val startedDesktopIds = mutableListOf<String>()
        var active = 0
        override fun start(desktop: PairedDesktop) { startedDesktopIds += desktop.desktopId; active = 1 }
        override fun stop() { active = 0 }
        suspend fun emit(endpoint: PairingEndpoint) { found.emit(endpoint) }
    }

    private class FakeSyncSession(connected: Boolean = false) : SyncSession {
        private val state = MutableStateFlow(connected)
        override val isConnected: StateFlow<Boolean> = state.asStateFlow()
        private val endpoint = MutableStateFlow<PairingEndpoint?>(null)
        override val connectedEndpoint: StateFlow<PairingEndpoint?> = endpoint.asStateFlow()
        val refusal = MutableStateFlow<SyncIncompatibility?>(null)
        override val incompatibility: StateFlow<SyncIncompatibility?> = refusal.asStateFlow()
        private val requests = MutableSharedFlow<String>()
        override val syncRequests: Flow<String> = requests
        private val reconciliationRequests = MutableSharedFlow<String>()
        override val playlistReconciliationRequests: Flow<String> = reconciliationRequests
        private val aborts = MutableSharedFlow<String>()
        override val syncAborts: Flow<String> = aborts
        suspend fun emitAbort(value: String) { aborts.emit(value) }
        data class Connect(val endpoint: PairingEndpoint, val reconnect: Boolean)
        val connects = mutableListOf<Connect>()
        var stopReconnectCalls = 0
        var disconnectCalls = 0
        override fun connect(desktop: PairedDesktop, endpoint: PairingEndpoint, mobileId: String, reconnect: Boolean) { connects += Connect(endpoint, reconnect) }
        override fun stopReconnecting() { stopReconnectCalls++ }
        override suspend fun publish(topic: String, payload: String) = Unit
        override fun disconnect() { disconnectCalls++; state.value = false; endpoint.value = null }
        fun setConnected(connected: Boolean) { state.value = connected }
        fun setEndpoint(value: PairingEndpoint?) { endpoint.value = value }
        suspend fun emitRequest(value: String) { requests.emit(value) }
        suspend fun emitReconciliation(value: String) { reconciliationRequests.emit(value) }
    }

    private object FakeIdentity : PairingIdentityProvider {
        override suspend fun identity() = MobileIdentity("aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa", "Phone", "Android", ByteArray(32))
        override suspend fun randomBytes(size: Int) = ByteArray(size)
        override suspend fun sign(input: ByteArray) = ByteArray(64)
        override suspend fun verify(publicKey: ByteArray, input: ByteArray, signature: ByteArray) = true
    }

    private companion object {
        const val DesktopId = "01234567-89ab-cdef-0123-456789abcdef"
    }
}
