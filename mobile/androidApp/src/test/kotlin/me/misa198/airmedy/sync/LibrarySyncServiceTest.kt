package me.misa198.airmedy.sync

import java.io.File
import java.util.UUID
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import me.misa198.airmedy.pairing.PairingEndpoint
import me.misa198.airmedy.pairing.PairedDesktop
import me.misa198.airmedy.pairing.SyncSession
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Test
import kotlinx.coroutines.async
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.yield

class LibrarySyncServiceTest {
    @Test
    fun capacityUsesTheVolumeContainingFilesDir() = runTest {
        val filesDir = File("app-files")
        val volume = UUID.randomUUID()
        var requestedPath: File? = null

        val available = AndroidLibrarySyncCapacity(
            filesDir,
            uuidForPath = { requestedPath = it; volume },
            allocatableBytes = { assertEquals(volume, it); 42L },
        ).availableBytes()

        assertEquals(filesDir, requestedPath)
        assertEquals(42L, available)
    }

    @Test
    fun progressNotificationUsesTheRoundedPercentage() {
        assertEquals(
            SyncNotificationProgress(max = 100, current = 17, indeterminate = false),
            syncNotificationProgress(percent = syncProgressPercent(1, 6), indeterminate = false),
        )
    }

    @Test
    fun progressPercentageRoundsHalfwayValuesToEvenLikeMacOS() {
        assertEquals(12, syncProgressPercent(1, 8))
        assertEquals(38, syncProgressPercent(3, 8))
        assertEquals(0, syncProgressPercent(0, 0))
        assertEquals(100, syncProgressPercent(Int.MAX_VALUE, Int.MAX_VALUE))
    }

    @Test
    fun connectingNotificationUsesAnIndeterminateProgressBar() {
        assertEquals(
            SyncNotificationProgress(max = 0, current = 0, indeterminate = true),
            syncNotificationProgress(percent = null, indeterminate = true),
        )
    }

    @Test
    fun planRequestSupersedesTheWaitAndOwnsTheServiceStop() {
        val ownership = SyncServiceOwnership()
        val wait = ownership.begin(SyncServiceWork.AwaitPlan, startId = 1)!!
        val sync = ownership.begin(SyncServiceWork.Sync, startId = 2)!!

        assertEquals(null, ownership.finish(wait))
        assertEquals(2, ownership.finish(sync))
    }

    @Test
    fun aWaitingServiceCanAcceptThePlanWithoutAnotherAndroidStart() {
        val ownership = SyncServiceOwnership()
        val wait = ownership.begin(SyncServiceWork.AwaitPlan, startId = 1)!!
        val sync = ownership.acceptPlan()!!

        assertEquals(null, ownership.finish(wait))
        assertEquals(null, ownership.acceptPlan())
        assertEquals(1, ownership.finish(sync))
    }

    @Test
    fun waitArrivingDuringATransferJoinsItInsteadOfCancellingIt() {
        val ownership = SyncServiceOwnership()
        val sync = ownership.begin(SyncServiceWork.Sync, startId = 1)!!

        assertEquals(null, ownership.begin(SyncServiceWork.AwaitPlan, startId = 2))
        // The transfer stops with the newest start ID, or Android would keep the service running.
        assertEquals(2, ownership.finish(sync))
    }

    @Test
    fun waitThatEndsOnItsOwnStopsTheService() {
        val ownership = SyncServiceOwnership()
        val wait = ownership.begin(SyncServiceWork.AwaitPlan, startId = 3)!!

        assertEquals(3, ownership.finish(wait))
        assertEquals(null, ownership.acceptPlan())
        assertEquals(null, ownership.finish(wait))
    }

    @Test
    fun startAfterAFinishedWaitBeginsNewWorkAndFinishedStartIdIsNotReused() {
        val ownership = SyncServiceOwnership()
        val first = ownership.begin(SyncServiceWork.AwaitPlan, startId = 1)!!
        val stopId = ownership.finish(first)
        val sync = ownership.begin(SyncServiceWork.Sync, startId = 2)!!

        // stopSelfResult(1) is refused by Android once start 2 exists; start 2 then owns the stop.
        assertEquals(1, stopId)
        assertEquals(2, ownership.finish(sync))
    }

    @Test
    fun foregroundTimeoutInvalidatesRunningWork() {
        val ownership = SyncServiceOwnership()
        val sync = ownership.begin(SyncServiceWork.Sync, startId = 1)!!

        assertEquals(SyncServiceWork.Sync, ownership.abandon())
        assertEquals(null, ownership.finish(sync))
        assertEquals(null, ownership.abandon())
    }

    @Test
    fun downloadParallelismUsesHalfTheCpuCountBoundedToTwoThroughFour() {
        assertEquals(2, syncDownloadParallelism(1))
        assertEquals(2, syncDownloadParallelism(4))
        assertEquals(4, syncDownloadParallelism(16))
    }

    @Test
    fun clearsPlaybackOnlyWhenTheCurrentTrackWasRemovedBySync() {
        assertEquals(true, clearPlaybackForRemovedTrack("removed", setOf("kept")))
        assertEquals(false, clearPlaybackForRemovedTrack("kept", setOf("kept")))
        assertEquals(false, clearPlaybackForRemovedTrack(null, emptySet()))
    }

    @Test
    fun retainsTheUiMqttSessionAfterSyncServiceStops() {
        val session = FakeSyncSession()

        releaseMqttSession(session, wasHandedOff = true)

        assertEquals(0, session.disconnectCalls)
    }

    @Test
    fun disconnectsAnMqttSessionCreatedByTheService() {
        val session = FakeSyncSession()

        releaseMqttSession(session, wasHandedOff = false)

        assertEquals(1, session.disconnectCalls)
    }

    @Test fun reconciliationWaitsUntilForegroundSyncReleasesMqttOwnership() = runTest {
        AndroidSyncRuntime.running()
        val waiter = async { AndroidSyncRuntime.awaitNoForegroundSync() }
        yield()
        assertFalse(waiter.isCompleted)
        AndroidSyncRuntime.idle()
        waiter.await()
    }

    private class FakeSyncSession : SyncSession {
        override val isConnected: StateFlow<Boolean> = MutableStateFlow(false)
        override val connectedEndpoint: StateFlow<PairingEndpoint?> = MutableStateFlow(null)
        override val incompatibility: StateFlow<SyncIncompatibility?> = MutableStateFlow(null)
        override val syncRequests: Flow<String> = MutableSharedFlow()
        override val playlistReconciliationRequests: Flow<String> = MutableSharedFlow()
        override val syncAborts: Flow<String> = MutableSharedFlow()
        var disconnectCalls = 0

        override fun connect(desktop: PairedDesktop, endpoint: PairingEndpoint, mobileId: String, reconnect: Boolean) = Unit
        override fun stopReconnecting() = Unit
        override suspend fun publish(topic: String, payload: String) = Unit
        override fun disconnect() { disconnectCalls++ }
    }
}
