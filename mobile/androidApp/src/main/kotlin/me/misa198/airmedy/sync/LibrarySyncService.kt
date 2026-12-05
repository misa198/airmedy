package me.misa198.airmedy.sync

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Notification
import android.app.PendingIntent
import android.app.Service
import androidx.annotation.MainThread
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.wifi.WifiManager
import android.os.IBinder
import android.os.PowerManager
import android.os.storage.StorageManager
import android.util.Log
import java.io.File
import java.util.UUID
import kotlin.math.round
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.filter
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.flowOf
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.merge
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import me.misa198.airmedy.MainActivity
import me.misa198.airmedy.R
import me.misa198.airmedy.hasLocalNetworkAccess
import me.misa198.airmedy.pairing.HiveMqSyncSession
import me.misa198.airmedy.pairing.PairingEndpoint
import me.misa198.airmedy.pairing.PairingPreferences
import me.misa198.airmedy.pairing.SyncSession
import me.misa198.airmedy.sync.LibrarySyncClock
import me.misa198.airmedy.sync.LibrarySyncCapacity
import me.misa198.airmedy.sync.LibrarySyncCoordinator
import me.misa198.airmedy.sync.LibrarySyncProtocol
import me.misa198.airmedy.sync.LibrarySyncReceiptPublisher
import me.misa198.airmedy.sync.LibrarySyncResult
import me.misa198.airmedy.sync.LibrarySyncProgressReporter
import me.misa198.airmedy.sync.LibrarySyncFailure

sealed interface AndroidSyncState {
    data object Idle : AndroidSyncState
    data class Running(val planId: String? = null, val completed: Int = 0, val total: Int = 0) : AndroidSyncState
    data class Failed(val message: String, val requiredBytes: Long? = null, val availableBytes: Long? = null) : AndroidSyncState
    data class Completed(val planId: String) : AndroidSyncState
}

internal object AndroidSyncRuntime {
    private lateinit var store: AndroidLibrarySyncStore
    private lateinit var appContext: Context
    private var handoffSession: SyncSession? = null
    private val _awaitingPlanSession = MutableStateFlow<SyncSession?>(null)
    /** The UI session a waiting service watches; null ends the wait. */
    internal val awaitingPlanSession: StateFlow<SyncSession?> = _awaitingPlanSession
    // Accessed on the main thread alongside the Android service lifecycle.
    internal var waitingService: LibrarySyncService? = null
    private val _state = MutableStateFlow<AndroidSyncState>(AndroidSyncState.Idle)
    val state: StateFlow<AndroidSyncState> = _state

    fun initialize(context: Context) {
        if (::appContext.isInitialized) return
        appContext = context.applicationContext
        store = AndroidLibrarySyncStore(SyncDatabase.create(appContext), appContext.filesDir)
    }

    @MainThread
    fun start(context: Context, payload: String, endpoint: PairingEndpoint, mqttSession: SyncSession) {
        if (!context.hasLocalNetworkAccess()) {
            mqttSession.disconnect()
            failed(context.getString(R.string.sync_local_network_description))
            return
        }
        initialize(context)
        if (waitingService?.acceptPlan(payload, endpoint, mqttSession) == true) return
        handoffSession = mqttSession
        val intent = Intent(appContext, LibrarySyncService::class.java)
            .putExtra(LibrarySyncService.RequestExtra, payload)
            .putExtra(LibrarySyncService.HostExtra, endpoint.host)
            .putExtra(LibrarySyncService.PortExtra, endpoint.port)
        runCatching { appContext.startForegroundService(intent) }.onFailure { error ->
            Log.e(LogTag, "Android refused to start the library sync service", error)
            handoffSession = null
            failed(appContext.getString(R.string.sync_error_transport))
        }
    }

    /**
     * Keeps the process and CPU awake while the desktop reconciles and prepares a plan, so turning
     * the screen off does not freeze the MQTT session that will receive it. Call while the app is
     * visible (a playlist reconciliation request opens every desktop Sync); otherwise Android
     * refuses the start and sync falls back to needing the screen on.
     */
    fun awaitPlan(context: Context, mqttSession: SyncSession) {
        if (!context.hasLocalNetworkAccess() || state.value is AndroidSyncState.Running) return
        initialize(context)
        _awaitingPlanSession.value = mqttSession
        val intent = Intent(appContext, LibrarySyncService::class.java).setAction(LibrarySyncService.ActionAwaitPlan)
        runCatching { appContext.startForegroundService(intent) }.onFailure { error ->
            _awaitingPlanSession.value = null
            Log.w(LogTag, "Cannot keep sync alive while the desktop prepares; the screen must stay on", error)
        }
    }

    /** Ends a wait that no plan can follow, such as a failed reconciliation. */
    fun stopAwaitingPlan() { _awaitingPlanSession.value = null }

    fun running(planId: String? = null, completed: Int = 0, total: Int = 0) { _state.value = AndroidSyncState.Running(planId, completed, total) }
    fun failed(message: String, requiredBytes: Long? = null, availableBytes: Long? = null) {
        _state.value = AndroidSyncState.Failed(message, requiredBytes, availableBytes)
    }
    fun completed(planId: String) { _state.value = AndroidSyncState.Completed(planId) }
    fun idle() { _state.value = AndroidSyncState.Idle }
    /** Reconciliation must never borrow the MQTT session while foreground sync owns it. */
    suspend fun awaitNoForegroundSync() { state.first { it !is AndroidSyncState.Running } }
    suspend fun clearAll() { if (::appContext.isInitialized) store.clearAll() }
    fun tracks(): Flow<List<LibraryTrack>> = if (::appContext.isInitialized) store.tracks else flowOf(emptyList())
    internal fun syncStore(): AndroidLibrarySyncStore = store
    internal fun takeMqttSession(): SyncSession? = handoffSession.also { handoffSession = null }
    private const val LogTag = "AirmedySyncRuntime"
}

internal enum class SyncServiceWork { AwaitPlan, Sync }

/**
 * Decides which start owns [LibrarySyncService]. Android stops a started service only for its latest
 * start ID, so a wait that arrives during a transfer joins it instead of cancelling it, and work
 * that a newer start superseded never stops the service.
 */
internal class SyncServiceOwnership {
    private var generation = 0L
    private var latestStartId = 0
    private var active: SyncServiceWork? = null

    /** Returns the generation of new work, or null when a wait joins a running transfer. */
    fun begin(work: SyncServiceWork, startId: Int): Long? {
        latestStartId = startId
        if (work == SyncServiceWork.AwaitPlan && active == SyncServiceWork.Sync) return null
        active = work
        return ++generation
    }

    fun acceptPlan(): Long? {
        if (active != SyncServiceWork.AwaitPlan) return null
        return begin(SyncServiceWork.Sync, latestStartId)
    }

    /** Returns the start ID to stop with, or null when newer work owns the service. */
    fun finish(generation: Long): Int? {
        if (generation != this.generation || active == null) return null
        active = null
        return latestStartId
    }

    /** Invalidates all running work; returns what was active. */
    fun abandon(): SyncServiceWork? = active.also { generation++; active = null }
}

class LibrarySyncService : Service() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private val syncMutex = Mutex()
    private val ownership = SyncServiceOwnership()
    private var syncJob: Job? = null
    @Volatile private var session: SyncSession? = null
    private var wakeLock: PowerManager.WakeLock? = null
    private var wifiLock: WifiManager.WifiLock? = null
    @Volatile private var foregroundNotification: Notification? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (!hasLocalNetworkAccess()) {
            AndroidSyncRuntime.takeMqttSession()?.disconnect()
            AndroidSyncRuntime.stopAwaitingPlan()
            AndroidSyncRuntime.failed(getString(R.string.sync_local_network_description))
            stopSelf(startId)
            return START_NOT_STICKY
        }
        if (intent?.action == ActionAwaitPlan) {
            awaitPlan(startId)
            return START_NOT_STICKY
        }
        val payload = intent?.getStringExtra(RequestExtra) ?: return START_NOT_STICKY
        val host = intent.getStringExtra(HostExtra) ?: return START_NOT_STICKY
        val port = intent.getIntExtra(PortExtra, 0)
        if (port !in 1..65535) return START_NOT_STICKY
        Log.i(LogTag, "Starting foreground library sync service (host=$host, port=$port)")
        AndroidSyncRuntime.initialize(applicationContext)
        showForeground(getString(R.string.sync_notification_connecting))
        val generation = checkNotNull(ownership.begin(SyncServiceWork.Sync, startId))
        startTransfer(payload, PairingEndpoint(host, port), AndroidSyncRuntime.takeMqttSession(), generation)
        return START_NOT_STICKY
    }

    @MainThread
    internal fun acceptPlan(payload: String, endpoint: PairingEndpoint, mqttSession: SyncSession): Boolean {
        if (AndroidSyncRuntime.awaitingPlanSession.value !== mqttSession) return false
        val generation = ownership.acceptPlan() ?: return false
        // The service is already foreground. Deliver the plan without another Android service start.
        updateProgressNotification(getString(R.string.sync_notification_connecting))
        startTransfer(payload, endpoint, mqttSession, generation)
        return true
    }

    private fun startTransfer(payload: String, endpoint: PairingEndpoint, mqttSession: SyncSession?, generation: Long) {
        AndroidSyncRuntime.running()
        AndroidSyncRuntime.waitingService = null
        AndroidSyncRuntime.stopAwaitingPlan()
        holdWakeLock(SyncWakeLockTimeoutMs)
        holdWifiLock()
        val previous = syncJob
        previous?.cancel()
        syncJob = scope.launch {
            try {
                previous?.join()
                syncMutex.withLock { withContext(Dispatchers.IO) { runSync(payload, endpoint, mqttSession) } }
            } catch (error: Exception) {
                currentCoroutineContext().ensureActive()
                if (error is kotlinx.coroutines.CancellationException) throw error
                Log.e(LogTag, "Library sync crashed", error)
                AndroidSyncRuntime.failed(error.message ?: getString(R.string.sync_error_transport))
                notifyTerminal(getString(R.string.sync_notification_failed))
            } finally {
                finish(generation)
            }
        }
    }

    /**
     * Holds the foreground state and a CPU wake lock while the desktop prepares a plan. The wait
     * ends when the plan arrives (superseding it), the session drops, reconciliation fails, or
     * [AwaitPlanTimeoutMs] elapses; the desktop cancels preparation itself once the session drops.
     */
    private fun awaitPlan(startId: Int) {
        val generation = ownership.begin(SyncServiceWork.AwaitPlan, startId)
        if (generation == null) {
            // A transfer already owns the service; repost its notification to satisfy this start.
            foregroundNotification?.let { startForeground(NotificationId, it, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC) }
            return
        }
        // Every startForegroundService start must reach startForeground, even one that stops at once.
        showForeground(getString(R.string.sync_notification_waiting))
        val session = AndroidSyncRuntime.awaitingPlanSession.value
        if (session == null || !session.isConnected.value) {
            finish(generation)
            return
        }
        Log.i(LogTag, "Keeping sync alive while the desktop prepares a plan")
        holdWakeLock(AwaitPlanTimeoutMs)
        AndroidSyncRuntime.waitingService = this
        val previous = syncJob
        previous?.cancel()
        syncJob = scope.launch {
            try {
                previous?.join()
                val ended = withTimeoutOrNull(AwaitPlanTimeoutMs) {
                    merge(
                        AndroidSyncRuntime.awaitingPlanSession.filter { it !== session }.map { "wait ended" },
                        session.isConnected.filter { !it }.map { "session disconnected" },
                    ).first()
                } ?: "timed out"
                Log.i(LogTag, "Stopped waiting for a desktop plan: $ended")
            } finally {
                finish(generation)
            }
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onTimeout(startId: Int, fgsType: Int) {
        Log.e(LogTag, "Background data sync timed out")
        if (ownership.abandon() == SyncServiceWork.Sync) {
            AndroidSyncRuntime.failed(getString(R.string.sync_error_background_timeout))
        }
        AndroidSyncRuntime.stopAwaitingPlan()
        syncJob?.cancel()
        AndroidSyncRuntime.waitingService = null
        releaseWakeLock()
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    override fun onDestroy() {
        Log.i(LogTag, "LibrarySyncService destroyed")
        ownership.abandon()
        scope.cancel()
        session?.disconnect()
        AndroidSyncRuntime.waitingService = null
        AndroidSyncRuntime.stopAwaitingPlan()
        releaseWakeLock()
        super.onDestroy()
    }

    private suspend fun runSync(payload: String, endpoint: PairingEndpoint, handedOffSession: SyncSession?) {
        val preferences = PairingPreferences(applicationContext)
        val desktop = preferences.current() ?: run {
            Log.e(LogTag, "No paired desktop found in preferences")
            AndroidSyncRuntime.failed(getString(R.string.sync_error_transport))
            return
        }
        val mobileId = preferences.identity().id
        Log.i(LogTag, "Running library sync for desktop=${desktop.desktopId} mobile=$mobileId endpoint=${endpoint.host}:${endpoint.port}")
        // A request normally arrives on the UI's already-connected session. Keep
        // that session alive after the foreground transfer stops so the desktop
        // can announce a later plan while the app remains open. A service-created
        // fallback has no UI owner and must still be cleaned up.
        val mqtt = (handedOffSession ?: HiveMqSyncSession()).also { session = it }
        try {
            if (!mqtt.isConnected.value) {
                Log.d(LogTag, "Connecting MQTT session for sync...")
                mqtt.connect(desktop, endpoint, mobileId, reconnect = true)
            }
            check(withTimeoutOrNull(15_000) { mqtt.isConnected.first { it } } == true) {
                getString(R.string.sync_error_transport)
            }
            Log.i(LogTag, "MQTT session ready. Starting coordinator.handle...")
            val coordinator = LibrarySyncCoordinator(
                identityProvider = preferences,
                clock = object : LibrarySyncClock { override fun nowMillis(): Long = System.currentTimeMillis() },
                puller = AndroidLibrarySyncPuller(preferences, applicationContext.filesDir),
                store = AndroidSyncRuntime.syncStore(),
                capacity = AndroidLibrarySyncCapacity(applicationContext),
                receipts = LibrarySyncReceiptPublisher { receipt -> mqtt.publish(LibrarySyncProtocol.receiptTopic(desktop.desktopId, mobileId), receipt) },
                progress = LibrarySyncProgressReporter { completed, total ->
                    Log.d(LogTag, "Sync progress: $completed/$total assets")
                    AndroidSyncRuntime.running(completed = completed, total = total)
                    val percent = syncProgressPercent(completed, total)
                    updateProgressNotification(getString(R.string.sync_notification_progress, percent), percent)
                },
                assetParallelism = SyncDownloadParallelism,
            )
            when (val result = coordinator.handle(payload, desktop)) {
                is LibrarySyncResult.Completed -> {
                    Log.i(LogTag, "Library sync completed successfully! Plan ID=${result.planId}")
                    preferences.markSyncCompleted(System.currentTimeMillis())
                    AndroidSyncRuntime.completed(result.planId)
                    notifyTerminal(getString(R.string.sync_notification_complete))
                }
                is LibrarySyncResult.Failed -> {
                    val message = "Library sync failed: ${result.failure}"
                    Log.e(LogTag, message)
                    val storage = result.failure as? LibrarySyncFailure.InsufficientStorage
                    AndroidSyncRuntime.failed(message, storage?.requiredBytes, storage?.availableBytes)
                    notifyTerminal(getString(R.string.sync_notification_failed))
                }
            }
        } finally {
            Log.d(LogTag, "Cleaning up sync MQTT session & stopping service")
            releaseMqttSession(mqtt, wasHandedOff = handedOffSession != null)
            session = null
        }
    }

    private fun showForeground(text: String) {
        createChannel()
        val notification = notification(text, indeterminate = true, progressPercent = null, ongoing = true)
        foregroundNotification = notification
        startForeground(NotificationId, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
    }

    private fun updateProgressNotification(text: String, percent: Int? = null) {
        val notification = notification(text, indeterminate = percent == null, progressPercent = percent, ongoing = true)
        foregroundNotification = notification
        getSystemService(NotificationManager::class.java).notify(NotificationId, notification)
    }

    private fun notifyTerminal(text: String) {
        createChannel()
        (getSystemService(NotificationManager::class.java)).notify(NotificationId, notification(text, indeterminate = false, progressPercent = null, ongoing = false))
    }

    private fun notification(text: String, indeterminate: Boolean, progressPercent: Int?, ongoing: Boolean): Notification {
        val progress = syncNotificationProgress(progressPercent, indeterminate)
        return Notification.Builder(this, ChannelId)
        .setSmallIcon(R.mipmap.ic_launcher)
        .setContentTitle(getString(R.string.sync_notification_title))
        .setContentText(text)
        .setOnlyAlertOnce(true)
        .setOngoing(ongoing)
        .setProgress(progress.max, progress.current, progress.indeterminate)
        .setContentIntent(PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT))
        .build()
    }

    private fun createChannel() {
        (getSystemService(NotificationManager::class.java)).createNotificationChannel(NotificationChannel(ChannelId, getString(R.string.sync_notification_channel), NotificationManager.IMPORTANCE_LOW))
    }

    /** Stops the service when [generation] is still its current work. */
    private fun finish(generation: Long) {
        val startId = ownership.finish(generation) ?: return
        AndroidSyncRuntime.waitingService = null
        AndroidSyncRuntime.stopAwaitingPlan()
        releaseWakeLock()
        stopService(startId)
    }

    private fun stopService(startId: Int) {
        if (stopSelfResult(startId)) stopForeground(STOP_FOREGROUND_REMOVE)
    }

    /** Keeps the CPU running with the screen off so MQTT keep-alives and transfers continue. */
    private fun holdWakeLock(timeoutMs: Long) {
        val lock = wakeLock ?: getSystemService(PowerManager::class.java)
            .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, WakeLockTag)
            .apply { setReferenceCounted(false) }
            .also { wakeLock = it }
        lock.acquire(timeoutMs)
    }

    /**
     * Keeps the Wi-Fi radio out of power save during a transfer; with the screen off, power save
     * otherwise throttles the LAN pulls. Released with the wake lock.
     */
    @Suppress("DEPRECATION") // HIGH_PERF is the mode that applies with the screen off.
    private fun holdWifiLock() {
        val lock = wifiLock ?: applicationContext.getSystemService(WifiManager::class.java)
            ?.createWifiLock(WifiManager.WIFI_MODE_FULL_HIGH_PERF, WifiLockTag)
            ?.apply { setReferenceCounted(false) }
            ?.also { wifiLock = it }
        lock?.takeUnless { it.isHeld }?.acquire()
    }

    private fun releaseWakeLock() {
        wakeLock?.takeIf { it.isHeld }?.release()
        wifiLock?.takeIf { it.isHeld }?.release()
    }

    companion object {
        const val RequestExtra = "library_sync_request"
        const val HostExtra = "library_sync_host"
        const val PortExtra = "library_sync_port"
        const val ActionAwaitPlan = "me.misa198.airmedy.sync.AWAIT_PLAN"
        private const val AwaitPlanTimeoutMs = 10 * 60 * 1000L
        /** Upper bound only; the lock is released when the transfer ends. */
        private const val SyncWakeLockTimeoutMs = 6 * 60 * 60 * 1000L
        private const val WakeLockTag = "Airmedy:LibrarySync"
        private const val WifiLockTag = "Airmedy:LibrarySyncWifi"
        private const val ChannelId = "library-sync"
        private const val NotificationId = 2101
        private const val LogTag = "AirmedyLibrarySync"

        fun cancel(context: Context) {
            context.stopService(Intent(context, LibrarySyncService::class.java))
            AndroidSyncRuntime.idle()
        }
    }
}

internal class AndroidLibrarySyncCapacity(
    private val filesDir: File,
    private val uuidForPath: (File) -> UUID,
    private val allocatableBytes: (UUID) -> Long,
) : LibrarySyncCapacity {
    constructor(context: Context) : this(
        context.filesDir,
        context.getSystemService(StorageManager::class.java)::getUuidForPath,
        context.getSystemService(StorageManager::class.java)::getAllocatableBytes,
    )

    override suspend fun availableBytes(): Long = allocatableBytes(uuidForPath(filesDir))
}

internal fun releaseMqttSession(session: SyncSession, wasHandedOff: Boolean) {
    if (!wasHandedOff) session.disconnect()
}

internal data class SyncNotificationProgress(
    val max: Int,
    val current: Int,
    val indeterminate: Boolean,
)

internal fun syncProgressPercent(completed: Int, total: Int): Int =
    if (total <= 0) 0 else round(completed * 100.0 / total).toInt().coerceIn(0, 100)

internal fun syncNotificationProgress(percent: Int?, indeterminate: Boolean): SyncNotificationProgress = when {
    indeterminate -> SyncNotificationProgress(max = 0, current = 0, indeterminate = true)
    percent != null -> SyncNotificationProgress(max = 100, current = percent.coerceIn(0, 100), indeterminate = false)
    else -> SyncNotificationProgress(max = 0, current = 0, indeterminate = false)
}

/** Pulls wait on the LAN and storage, not the CPU; the desktop accepts up to 32 connections. */
internal const val SyncDownloadParallelism = 6
