package me.misa198.airmedy.player

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Notification
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ServiceInfo
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.MediaDescription
import android.media.MediaMetadata
import android.media.session.MediaSession
import android.media.session.PlaybackState as AndroidMediaPlaybackState
import android.os.Build
import android.os.IBinder
import android.os.SystemClock
import android.util.Log
import java.io.File
import java.util.UUID
import android.util.LruCache
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.channels.ReceiveChannel
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import me.misa198.airmedy.MainActivity
import me.misa198.airmedy.R
import me.misa198.airmedy.sync.AndroidSyncRuntime
import me.misa198.airmedy.lastfm.AndroidLastFmRuntime
import me.misa198.airmedy.lastfm.LastFmService
import me.misa198.airmedy.lastfm.LastFmTrack
import me.misa198.airmedy.pairing.PairingPreferences
import me.misa198.airmedy.mood.MoodRadioBatchSize
import me.misa198.airmedy.mood.MoodRadioRefillThreshold
import me.misa198.airmedy.mood.selectMoodRadio

/** Owns Android transport; queue semantics are delegated to sharedLogic. */
class PlaybackService : Service() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val commandMutex = Mutex()
    private val restored = CompletableDeferred<Unit>()
    private lateinit var restoreJob: Job
    private val queue = PlaybackQueue()
    private var decoder: FfmpegDecoder? = null
    private var preloadedItem: PlaybackItem? = null
    private lateinit var sessionStore: PlaybackSessionStore
    private lateinit var playbackPreferences: PlaybackPreferences
    private lateinit var equalizerPreferences: EqualizerPreferences
    private lateinit var normalizationPreferences: NormalizationPreferences
    private lateinit var lastFm: LastFmService
    @Volatile private var listeningTracker: ListeningTracker? = null
    private lateinit var listeningInitialization: Job
    private val listeningWrites = Channel<ListeningWrite>(64)
    private lateinit var listeningWriter: Job
    private var listeningFadeOutgoing: String? = null
    private var listeningFadeStartedAt = 0L
    private var listeningFadeStartedElapsed = 0L
    private var listeningFadeMaxMs = 0L
    private var normalizationSettings = NormalizationSettings()
    private var equalizerSettings = EqualizerSettings()
    private var preferencesJob: Job? = null
    private var moodRadioJob: Job? = null
    private var moodRadioSeedId: String? = null
    private var moodRadioLastRefillAttempt: Pair<String?, Int>? = null
    private var resumeOnFocusGain = false
    private var isDucked = false
    private lateinit var audioManager: AudioManager
    private lateinit var mediaSession: MediaSession
    private lateinit var focusRequest: AudioFocusRequest
    private val noisyAudioReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (audioBecomingNoisyRequiresPause(intent.action)) dispatch(ActionPause)
        }
    }

    override fun onCreate() {
        super.onCreate()
        // Android can recreate this service (media button, restart) before MainActivity runs.
        AndroidSyncRuntime.initialize(applicationContext)
        AndroidPlaybackRuntime.initialize(applicationContext, AndroidSyncRuntime.syncStore())
        lastFm = AndroidLastFmRuntime.initialize(applicationContext, AndroidSyncRuntime.syncStore())
        listeningInitialization = scope.launch {
            try {
                val id = PairingPreferences(applicationContext).identity().id
                listeningTracker = ListeningTracker(id) { UUID.randomUUID().toString() }
            } catch (error: CancellationException) {
                throw error
            } catch (error: Exception) {
                Log.w(PlaybackLogTag, "Unable to initialize listening history", error)
            }
        }
        listeningWriter = scope.launch {
            val store = AndroidSyncRuntime.syncStore()
            drainPlaybackListeningWrites(
                writes = listeningWrites,
                recover = {
                    val now = System.currentTimeMillis()
                    store.recoverOpenPlaybackAttempts(now)
                    store.cleanupListening(now - ListeningRetentionMs)
                },
                onRecoveryFailure = { Log.w(PlaybackLogTag, "Unable to recover listening history", it) },
                record = { store.recordListening(it) },
            )
        }
        sessionStore = PlaybackSessionStore(applicationContext)
        playbackPreferences = PlaybackPreferences(applicationContext)
        equalizerPreferences = EqualizerPreferences(applicationContext)
        normalizationPreferences = NormalizationPreferences(applicationContext)
        moodRadioJob = scope.launch {
            AndroidSyncRuntime.syncStore().libraryAnalysisEnabled.collectLatest { enabled ->
                if (!enabled) commandMutex.withLock { stopMoodRadio() }
            }
        }
        preferencesJob = scope.launch {
            playbackPreferences.settings.collectLatest { settings ->
                commandMutex.withLock {
                    crossfadeSeconds.value = settings.seconds
                    blendArtworkDuringCrossfade.value = settings.blendArtworkDuringCrossfade
                    if (!settings.blendArtworkDuringCrossfade) clearArtworkCrossfade()
                    // A preference update must never change a fade already
                    // running, but it does refresh the idle source afterward.
                    if (decoder?.isCrossfading() != true) preloadNext()
                }
            }
        }
        scope.launch {
            equalizerPreferences.settings.collectLatest { settings ->
                commandMutex.withLock {
                    equalizerSettings = settings
                    decoder?.setGlobalDspConfig(equalizerDspConfig(settings))
                }
            }
        }
        scope.launch {
            normalizationPreferences.settings.collectLatest { settings ->
                commandMutex.withLock {
                    normalizationSettings = settings
                    refreshNormalizationGains()
                }
            }
        }
        audioManager = getSystemService(AudioManager::class.java)
        registerNoisyAudioReceiver()
        focusRequest = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
            .setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA).setContentType(AudioAttributes.CONTENT_TYPE_MUSIC).build())
            .setOnAudioFocusChangeListener { change ->
                when (audioFocusChangeAction(change)) {
                    AudioFocusChangeAction.Pause -> dispatch(ActionPause)
                    AudioFocusChangeAction.PauseAndResumeOnGain -> dispatch(ActionPauseForTransientFocusLoss)
                    AudioFocusChangeAction.Duck -> dispatch(ActionDuck)
                    AudioFocusChangeAction.Restore -> dispatch(ActionRestoreFocus)
                    AudioFocusChangeAction.Ignore -> Unit
                }
            }
            .build()
        mediaSession = MediaSession(this, "AirmedyPlayback").apply {
            setCallback(object : MediaSession.Callback() {
                override fun onPlay() { dispatch(ActionResume) }
                override fun onPause() { dispatch(ActionPause) }
                override fun onSkipToNext() { dispatch(ActionNext) }
                override fun onSkipToPrevious() { dispatch(ActionPrevious) }
                override fun onSkipToQueueItem(id: Long) {
                    queue.snapshot().activeTrackIds.getOrNull(id.toInt())?.let { dispatch(ActionSelect, trackIds = listOf(it)) }
                }
                override fun onSeekTo(pos: Long) { dispatch(ActionSeek, positionMs = pos) }
                override fun onStop() { dispatch(ActionStop) }
            })
            setPlaybackToLocal(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                    .build(),
            )
            isActive = false
        }
        AndroidPlaybackSession.publish(mediaSession.sessionToken)
        restoreJob = scope.launch {
            try {
                sessionStore.load()?.let { session ->
                    val saved = session.queue
                    val availableTrackIds = AndroidPlaybackRuntime.availableTrackIds(saved.originalTrackIds)
                    commandMutex.withLock {
                        if (availableTrackIds.isEmpty()) {
                            clearRestoredSession()
                            return@withLock
                        }
                        queue.restore(queueForAvailableTracks(saved, availableTrackIds))
                        restoreCurrent(session.positionMs)
                    }
                }
            } catch (error: Throwable) {
                if (error !is kotlinx.coroutines.CancellationException) {
                    Log.w(PlaybackLogTag, "Unable to restore playback session; clearing it", error)
                    commandMutex.withLock { clearRestoredSession() }
                }
            } finally {
                restored.complete(Unit)
            }
        }
        // Sync activation and Unpair replace the mirror while the service runs. Restoration
        // filters a saved session; this keeps the live queue and Now Playing in step.
        scope.launch {
            restored.await()
            AndroidSyncRuntime.syncStore().tracks
                .map { tracks -> tracks.mapTo(HashSet()) { it.id } }
                .distinctUntilChanged()
                .collect { reconcileWithLibrary() }
        }
        scope.launch {
            while (true) {
                delay(200)
                commandMutex.withLock {
                    refreshPlaybackPosition()
                    val playing = state.value as? PlaybackState.Playing
                    if (playing != null) enqueueListening(listeningTracker?.tick(
                        playing.positionMs, playing.durationMs, System.currentTimeMillis(), SystemClock.elapsedRealtime(),
                    ))
                    consumeNativeTransition()
                    if (listeningFadeOutgoing != null && decoder?.isCrossfading() != true) finishListeningCrossfade()
                    if (artworkCrossfade.value?.progressAt(SystemClock.elapsedRealtime()) == 1f) clearArtworkCrossfade()
                    if (audioOutputDisconnectRequiresRecovery(decoder?.isOutputDisconnected() == true)) {
                        recoverAfterOutputDisconnect()
                    } else if (maybeStartCrossfade()) {
                        consumeNativeTransition()
                    } else if (decoder?.isFinished() == true && state.value is PlaybackState.Playing) {
                        handleTransition(queue.next(), PlaybackEndReason.COMPLETED)
                        publishQueue()
                    }
                    if (refillMoodRadioIfNeeded()) publishQueue()
                    // A crossfade occupies both native source slots. Once its
                    // callback retires the outgoing item, populate that slot
                    // with the queue's new immediate successor.
                    if (canPreloadNext(decoder?.isCrossfading() == true)) preloadNext()
                }
            }
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (playbackActionReplacesRestoredQueue(intent?.action)) {
            // A tap is more important than reconstructing the prior session. In
            // particular, do not delay its Preparing state (and mini-player)
            // behind DataStore I/O and validation of every saved queue entry.
            restoreJob.cancel()
            restored.complete(Unit)
        }
        when (intent?.action) {
            ActionPlay, ActionShuffle -> dispatch(
                action = intent.action!!,
                trackIds = intent.getStringArrayExtra(TrackIdsExtra).orEmpty().toList(),
                startIndex = intent.getIntExtra(StartIndexExtra, 0),
            )
            ActionSeek -> dispatch(ActionSeek, positionMs = intent.getLongExtra(PositionMsExtra, 0L))
            ActionSetShuffle -> dispatch(ActionSetShuffle, enabled = intent.getBooleanExtra(EnabledExtra, false))
            ActionSetRepeat -> dispatch(
                ActionSetRepeat,
                repeat = intent.getStringExtra(RepeatModeExtra)?.let { value -> runCatching { RepeatMode.valueOf(value) }.getOrNull() },
            )
            ActionSetCrossfade -> scope.launch {
                playbackPreferences.setCrossfadeSeconds(
                    intent.getIntExtra(CrossfadeSecondsExtra, CrossfadeDisabledSeconds),
                )
            }
            ActionPlayNext, ActionAppend, ActionReorder -> dispatch(
                action = intent.action!!,
                trackIds = intent.getStringArrayExtra(TrackIdsExtra).orEmpty().toList(),
            )
            ActionStartMoodRadio -> dispatch(ActionStartMoodRadio, trackIds = listOfNotNull(intent.getStringExtra(TrackIdExtra)))
            ActionSelect -> dispatch(ActionSelect, trackIds = listOfNotNull(intent.getStringExtra(TrackIdExtra)))
            ActionRemove -> dispatch(ActionRemove, trackIds = listOfNotNull(intent.getStringExtra(TrackIdExtra)))
            null -> Unit
            else -> dispatch(intent.action!!)
        }
        return START_NOT_STICKY
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onDestroy() {
        runBlocking {
            finishListeningCrossfade()
            enqueueListening(listeningTracker?.finish(PlaybackEndReason.STOPPED, System.currentTimeMillis(), SystemClock.elapsedRealtime()))
            listeningWrites.close()
            withTimeoutOrNull(2_000) { listeningWriter.join() }
        }
        runBlocking { sessionStore.save(currentSession()) }
        decoder?.close()
        preferencesJob?.cancel()
        moodRadioJob?.cancel()
        unregisterReceiver(noisyAudioReceiver)
        AndroidPlaybackSession.clear()
        mediaSession.release()
        audioManager.abandonAudioFocusRequest(focusRequest)
        scope.cancel()
        clearArtworkCrossfade()
        state.value = PlaybackState.Idle
        super.onDestroy()
    }

    private fun dispatch(
        action: String,
        positionMs: Long = 0L,
        trackIds: List<String> = emptyList(),
        startIndex: Int = 0,
        enabled: Boolean = false,
        repeat: RepeatMode? = null,
    ) = scope.launch {
        restored.await()
        // Listening history must not hold up transport if identity storage stalls.
        withTimeoutOrNull(ListeningInitializationWaitMs) { listeningInitialization.join() }
        commandMutex.withLock {
            consumeNativeTransition()
            Log.d(PlaybackLogTag, "Handling action=$action queueSize=${queue.snapshot().activeTrackIds.size}")
            if (action in MoodRadioStoppingActions) stopMoodRadio()
            when (action) {
                ActionPlay -> handleTransition(runCatching { queue.play(PlaybackRequest(trackIds, startIndex)) }
                    .getOrElse { QueueTransition.Stop }, PlaybackEndReason.SKIPPED)
                ActionShuffle -> handleTransition(runCatching { queue.playShuffled(PlaybackRequest(trackIds, startIndex)) }
                    .getOrElse { QueueTransition.Stop }, PlaybackEndReason.SKIPPED)
                ActionPause -> {
                    resumeOnFocusGain = false
                    restoreFocusGain()
                    pauseCurrent()
                }
                ActionPauseForTransientFocusLoss -> pauseForTransientFocusLoss()
                ActionDuck -> duckForFocusLoss()
                ActionRestoreFocus -> restoreAfterFocusGain()
                ActionResume -> {
                    resumeOnFocusGain = false
                    resumeCurrent()
                }
                ActionStop -> stopPlayback()
                ActionClearQueue -> handleTransition(queue.clear())
                ActionNext -> handleTransition(queue.next(), PlaybackEndReason.SKIPPED, preservePlaybackState = true)
                ActionPrevious -> {
                    if ((decoder?.positionMs() ?: 0L) > PreviousRestartThresholdMs) seekCurrent(0L)
                    else handleTransition(queue.previous(), PlaybackEndReason.SKIPPED, preservePlaybackState = true)
                }
                ActionSeek -> seekCurrent(positionMs)
                ActionSetShuffle -> handleTransition(queue.setShuffle(enabled))
                ActionSetRepeat -> repeat?.let(queue::setRepeatMode)
                ActionPlayNext -> queue.playNext(trackIds)
                ActionAppend -> queue.append(trackIds)
                ActionStartMoodRadio -> trackIds.firstOrNull()?.let { startMoodRadio(it) }
                ActionSelect -> trackIds.firstOrNull()?.let { handleTransition(queue.select(it), PlaybackEndReason.SKIPPED) }
                ActionRemove -> trackIds.firstOrNull()?.let { handleTransition(queue.removeFromQueue(it), PlaybackEndReason.SKIPPED) }
                ActionReorder -> queue.reorderQueue(trackIds)
            }
            if (action in PreloadResyncActions) {
                // The old source must not remain part of a fade whose queued
                // successor has just changed.
                if (decoder?.isCrossfading() == true) {
                    clearArtworkCrossfade()
                    decoder?.snapCrossfade()
                }
                preloadNext()
            }
            publishQueue()
        }
    }

    /** Removes queue entries whose track or audio file left the active mirror. */
    private suspend fun reconcileWithLibrary() = commandMutex.withLock {
        consumeNativeTransition()
        val before = queue.snapshot()
        if (before.originalTrackIds.isEmpty()) return@withLock
        val available = AndroidPlaybackRuntime.availableTrackIds(before.originalTrackIds)
        val transition = queue.retainAvailable(available)
        if (queue.snapshot() == before) return@withLock
        Log.d(PlaybackLogTag, "Removed unavailable queue entries removed=${before.originalTrackIds.size - queue.snapshot().originalTrackIds.size} transition=$transition")
        if (transition == QueueTransition.Stop) {
            stopMoodRadio()
            handleTransition(transition)
        } else {
            // The preloaded successor or the incoming side of a fade may be a removed track.
            if (decoder?.isCrossfading() == true) {
                clearArtworkCrossfade()
                decoder?.snapCrossfade()
            }
            preloadNext()
        }
        publishQueue()
    }

    private suspend fun startMoodRadio(seedId: String) {
        val store = AndroidSyncRuntime.syncStore()
        if (!store.libraryAnalysisEnabled.first()) {
            Log.d(PlaybackLogTag, "Mood Radio ignored: library analysis is disabled")
            return
        }
        val tracks = store.moodRadioTracks()
        val selected = selectMoodRadio(seedId, tracks, emptySet(), MoodRadioBatchSize)
        if (selected.isEmpty()) {
            Log.d(PlaybackLogTag, "Mood Radio has no candidates seed=$seedId analyzed=${tracks.count { it.energy != null && it.danceability != null && it.brightness != null && it.tempo != null }}")
            return
        }
        moodRadioSeedId = seedId
        moodRadioLastRefillAttempt = null
        moodRadioActive.value = true
        if (queue.snapshot().currentTrackId == seedId) queue.replaceKeepingCurrent(listOf(seedId) + selected.map { it.id })
        else handleTransition(queue.play(PlaybackRequest(listOf(seedId) + selected.map { it.id })), PlaybackEndReason.SKIPPED)
        Log.d(PlaybackLogTag, "Mood Radio started seed=$seedId added=${selected.size} queueSize=${queue.snapshot().activeTrackIds.size}")
    }

    private suspend fun refillMoodRadioIfNeeded(): Boolean {
        val seedId = moodRadioSeedId ?: return false
        val snapshot = queue.snapshot()
        if (snapshot.activeTrackIds.size - snapshot.currentIndex - 1 >= MoodRadioRefillThreshold) return false
        val attempt = snapshot.currentTrackId to snapshot.activeTrackIds.size
        if (attempt == moodRadioLastRefillAttempt) return false
        moodRadioLastRefillAttempt = attempt
        val store = AndroidSyncRuntime.syncStore()
        if (!store.libraryAnalysisEnabled.first()) return false
        val selected = selectMoodRadio(seedId, store.moodRadioTracks(), snapshot.activeTrackIds.toSet(), MoodRadioBatchSize)
        if (selected.isEmpty()) return false
        queue.append(selected.map { it.id })
        Log.d(PlaybackLogTag, "Mood Radio refilled seed=$seedId added=${selected.size} queueSize=${queue.snapshot().activeTrackIds.size}")
        return true
    }

    private fun stopMoodRadio() { moodRadioSeedId = null; moodRadioLastRefillAttempt = null; moodRadioActive.value = false }

    private suspend fun handleTransition(
        transition: QueueTransition,
        previousReason: PlaybackEndReason = PlaybackEndReason.STOPPED,
        preservePlaybackState: Boolean = false,
    ) {
        when (transition) {
            is QueueTransition.Play -> {
                finishListeningCrossfade()
                enqueueListening(listeningTracker?.finish(previousReason, System.currentTimeMillis(), SystemClock.elapsedRealtime()))
                playCurrent(startPaused = preservePlaybackState && state.value is PlaybackState.Paused)
            }
            QueueTransition.StopAtCurrent -> stopAtCurrentTrack(previousReason)
            QueueTransition.Stop -> stopPlayback()
            QueueTransition.Unchanged -> Unit
        }
    }

    private suspend fun playCurrent(startPositionMs: Long = 0L, startPaused: Boolean = false, startTracking: Boolean = true) {
        finishListeningCrossfade()
        clearArtworkCrossfade()
        val trackId = queue.snapshot().currentTrackId ?: return stopPlayback()
        Log.d(PlaybackLogTag, "Preparing current queue track id=$trackId")
        val item = AndroidPlaybackRuntime.controller().resolve(trackId) ?: return fail(trackId, "Audio asset is not available")
        state.value = PlaybackState.Preparing(item, startPaused = startPaused)
        publishNowPlaying(item, AndroidMediaPlaybackState.STATE_BUFFERING, positionMs = 0L, durationMs = 0L)
        // Promote before audio APIs so a user-started session can continue after the UI leaves.
        showForeground(item)
        if (audioManager.requestAudioFocus(focusRequest) != AudioManager.AUDIOFOCUS_REQUEST_GRANTED) return fail(trackId, "Audio focus was not granted")
        restoreFocusGain()
        try {
            decoder?.close()
            // A normalization lookup can suspend. Do not leave a closed decoder
            // reachable while a queued session write may read playback state.
            decoder = null
            val preparedDecoder = FfmpegDecoder()
            try {
                preparedDecoder.setGlobalDspConfig(equalizerDspConfig(equalizerSettings))
                preparedDecoder.setFocusGain(if (isDucked) DuckedFocusGain else 1f)
                preparedDecoder.prepare(File(item.audioPath), normalizationGain(item, queue.peekNext()))
                if (startPositionMs > 0L) preparedDecoder.seekTo(clampSeekPosition(startPositionMs, preparedDecoder.durationMs()))
                if (startPaused) {
                    preparedDecoder.pause()
                    state.value = PlaybackState.Paused(item, preparedDecoder.positionMs(), preparedDecoder.durationMs())
                    publishNowPlaying(item, AndroidMediaPlaybackState.STATE_PAUSED, preparedDecoder.positionMs(), preparedDecoder.durationMs())
                } else {
                    preparedDecoder.play()
                    state.value = PlaybackState.Playing(item, preparedDecoder.positionMs(), preparedDecoder.durationMs())
                    publishNowPlaying(item, AndroidMediaPlaybackState.STATE_PLAYING, preparedDecoder.positionMs(), preparedDecoder.durationMs())
                }
                decoder = preparedDecoder
                lastFm.startPlayback(item.trackId, preparedDecoder.positionMs())
                if (!startPaused && startTracking) enqueueListening(listeningTracker?.start(item.trackId, preparedDecoder.positionMs(), System.currentTimeMillis(), SystemClock.elapsedRealtime()))
                if (!startPaused && !startTracking) listeningTracker?.resumeAfterInterruption(SystemClock.elapsedRealtime())
            } catch (error: Throwable) {
                preparedDecoder.close()
                throw error
            }
            preloadNext()
            Log.d(PlaybackLogTag, "Playback started id=$trackId durationMs=${decoder?.durationMs()}")
        } catch (error: Throwable) {
            fail(trackId, error.message ?: "Unable to decode audio")
        }
    }

    /** Restores the selected item paused, so reopening the app never starts audio by itself. */
    private suspend fun restoreCurrent(savedPositionMs: Long) {
        val trackId = queue.snapshot().currentTrackId ?: return clearRestoredSession()
        val item = AndroidPlaybackRuntime.controller().resolve(trackId)
            ?: return clearRestoredSession()
        // Publish the retained item before FFmpeg opens it, so Compose can mount the mini player.
        state.value = PlaybackState.Paused(item, savedPositionMs.coerceAtLeast(0L), durationMs = 0L)
        try {
            decoder?.close()
            decoder = FfmpegDecoder().also {
                it.setGlobalDspConfig(equalizerDspConfig(equalizerSettings))
                it.setFocusGain(if (isDucked) DuckedFocusGain else 1f)
                it.prepare(File(item.audioPath), normalizationGain(item, queue.peekNext()))
                val positionMs = clampSeekPosition(savedPositionMs, it.durationMs())
                if (positionMs > 0L) it.seekTo(positionMs)
                it.pause()
                state.value = PlaybackState.Paused(item, positionMs, it.durationMs())
                publishNowPlaying(item, AndroidMediaPlaybackState.STATE_PAUSED, positionMs, it.durationMs())
                lastFm.startPlayback(item.trackId, positionMs)
            }
            preloadNext()
            showForeground(item)
            publishQueue()
            Log.d(PlaybackLogTag, "Restored paused playback id=$trackId positionMs=${decoder?.positionMs()}")
        } catch (error: Throwable) {
            Log.w(PlaybackLogTag, "Unable to restore playback id=$trackId; clearing session", error)
            clearRestoredSession()
        }
    }

    private fun pauseCurrent() {
        finishListeningCrossfade()
        clearArtworkCrossfade()
        decoder?.pause()
        enqueueListening(listeningTracker?.pause(System.currentTimeMillis(), SystemClock.elapsedRealtime()))
        (state.value as? PlaybackState.Playing)?.let { current ->
            val positionMs = decoder?.positionMs() ?: current.positionMs
            state.value = PlaybackState.Paused(current.item, positionMs, current.durationMs)
            publishNowPlaying(current.item, AndroidMediaPlaybackState.STATE_PAUSED, positionMs, current.durationMs)
        }
        updateNotification()
    }

    private fun pauseForTransientFocusLoss() {
        resumeOnFocusGain = state.value is PlaybackState.Playing
        restoreFocusGain()
        pauseCurrent()
    }

    private fun duckForFocusLoss() {
        isDucked = true
        decoder?.setFocusGain(DuckedFocusGain)
    }

    private fun restoreFocusGain() {
        isDucked = false
        decoder?.setFocusGain(1f)
    }

    private suspend fun restoreAfterFocusGain() {
        restoreFocusGain()
        if (!resumeOnFocusGain) return
        resumeOnFocusGain = false
        resumeCurrent()
    }

    private suspend fun resumeCurrent() {
        val paused = state.value as? PlaybackState.Paused
        val currentDecoder = decoder
        if (paused != null && shouldRestartQueueOnResume(paused.positionMs, paused.durationMs, currentDecoder != null)) {
            handleTransition(queue.restart())
            return
        }
        if (paused == null || currentDecoder == null || currentDecoder.isOutputDisconnected()) {
            if (currentDecoder?.isOutputDisconnected() == true) {
                currentDecoder.close()
                decoder = null
            }
            playCurrent(paused?.positionMs ?: 0L)
            return
        }
        if (audioManager.requestAudioFocus(focusRequest) != AudioManager.AUDIOFOCUS_REQUEST_GRANTED) {
            fail(paused.item.trackId, "Audio focus was not granted")
            return
        }
        restoreFocusGain()
        currentDecoder.play()
        val positionMs = currentDecoder.positionMs()
        if (listeningTracker?.activeTrackId == paused.item.trackId) {
            listeningTracker?.resume(System.currentTimeMillis(), SystemClock.elapsedRealtime())
        } else {
            enqueueListening(listeningTracker?.start(paused.item.trackId, positionMs, System.currentTimeMillis(), SystemClock.elapsedRealtime()))
        }
        state.value = PlaybackState.Playing(paused.item, positionMs, paused.durationMs)
        publishNowPlaying(paused.item, AndroidMediaPlaybackState.STATE_PLAYING, positionMs, paused.durationMs)
        updateNotification()
        Log.d(PlaybackLogTag, "Playback resumed id=${paused.item.trackId} positionMs=$positionMs")
    }

    /**
     * A manual route change invalidates the old AAudio stream without being a
     * user pause. Recreate it on the new route and retain its rendered position.
     * A real device removal sends ACTION_AUDIO_BECOMING_NOISY, whose queued
     * pause action wins and leaves playback paused instead.
     */
    private suspend fun recoverAfterOutputDisconnect() {
        val current = state.value as? PlaybackState.Playing ?: return
        val positionMs = decoder?.positionMs() ?: current.positionMs
        listeningTracker?.suspendForInterruption(SystemClock.elapsedRealtime())
        decoder?.close()
        decoder = null
        Log.w(PlaybackLogTag, "Audio output changed; recreating stream id=${current.item.trackId} positionMs=$positionMs")
        playCurrent(positionMs, startTracking = false)
    }

    private fun seekCurrent(requestedPositionMs: Long) {
        val current = state.value
        val item: PlaybackItem
        val durationMs: Long
        val playing: Boolean
        when (current) {
            is PlaybackState.Playing -> {
                item = current.item
                durationMs = current.durationMs
                playing = true
            }
            is PlaybackState.Paused -> {
                item = current.item
                durationMs = current.durationMs
                playing = false
            }
            else -> return
        }
        val targetPositionMs = clampSeekPosition(requestedPositionMs, durationMs)
        finishListeningCrossfade()
        clearArtworkCrossfade()
        decoder?.seekTo(targetPositionMs) ?: return
        lastFm.seek(targetPositionMs)
        if (playing) {
            state.value = PlaybackState.Playing(item, targetPositionMs, durationMs)
            publishNowPlaying(item, AndroidMediaPlaybackState.STATE_PLAYING, targetPositionMs, durationMs)
        } else {
            state.value = PlaybackState.Paused(item, targetPositionMs, durationMs)
            publishNowPlaying(item, AndroidMediaPlaybackState.STATE_PAUSED, targetPositionMs, durationMs)
        }
        Log.d(PlaybackLogTag, "Seek requested id=${item.trackId} targetMs=$targetPositionMs playing=$playing")
    }

    private fun stopPlayback() {
        finishListeningCrossfade()
        enqueueListening(listeningTracker?.finish(PlaybackEndReason.STOPPED, System.currentTimeMillis(), SystemClock.elapsedRealtime()))
        clearArtworkCrossfade()
        decoder?.snapCrossfade()
        decoder?.close(); decoder = null; preloadedItem = null
        audioManager.abandonAudioFocusRequest(focusRequest)
        state.value = PlaybackState.Idle
        mediaSession.setPlaybackState(androidPlaybackState(AndroidMediaPlaybackState.STATE_STOPPED, 0L))
        mediaSession.isActive = false
        stopForeground(STOP_FOREGROUND_REMOVE)
    }

    /** Retains the final item when repeat-off playback or manual navigation exhausts the queue. */
    private fun stopAtCurrentTrack(reason: PlaybackEndReason = PlaybackEndReason.COMPLETED) {
        val current = state.value
        val item: PlaybackItem
        val durationMs: Long
        when (current) {
            is PlaybackState.Playing -> {
                item = current.item
                durationMs = current.durationMs
            }
            is PlaybackState.Paused -> {
                item = current.item
                durationMs = current.durationMs
            }
            else -> return stopPlayback()
        }
        enqueueListening(listeningTracker?.finish(reason, System.currentTimeMillis(), SystemClock.elapsedRealtime()))
        clearArtworkCrossfade()
        decoder?.snapCrossfade()
        decoder?.close(); decoder = null
        audioManager.abandonAudioFocusRequest(focusRequest)
        val positionMs = stoppedCurrentPosition(reason, durationMs)
        state.value = PlaybackState.Paused(item, positionMs, durationMs)
        publishNowPlaying(item, AndroidMediaPlaybackState.STATE_PAUSED, positionMs, durationMs)
        updateNotification()
        Log.d(PlaybackLogTag, "Playback stopped at final queue track id=${item.trackId} positionMs=$positionMs")
    }

    private fun fail(trackId: String?, reason: String) {
        Log.e(PlaybackLogTag, "Playback failed id=$trackId reason=$reason")
        finishListeningCrossfade()
        enqueueListening(listeningTracker?.finish(PlaybackEndReason.STOPPED, System.currentTimeMillis(), SystemClock.elapsedRealtime()))
        clearArtworkCrossfade()
        decoder?.close(); decoder = null; preloadedItem = null
        state.value = PlaybackState.Failed(trackId, reason)
        mediaSession.setPlaybackState(androidPlaybackState(AndroidMediaPlaybackState.STATE_ERROR, 0L))
        mediaSession.isActive = false
        stopForeground(STOP_FOREGROUND_REMOVE)
    }

    private suspend fun publishQueue() {
        val snapshot = queue.snapshot()
        queueState.value = snapshot
        val tracks = AndroidSyncRuntime.syncStore().tracks.first().associateBy { it.id }
        mediaSession.setQueue(snapshot.activeTrackIds.mapIndexedNotNull { index, trackId ->
            tracks[trackId]?.let { track ->
                MediaSession.QueueItem(
                    MediaDescription.Builder()
                        .setMediaId(track.id)
                        .setTitle(track.title)
                        .setSubtitle(track.artists)
                        .setDescription(track.album)
                        .build(),
                    index.toLong(),
                )
            }
        })
        updateNowPlayingTransportState()
        // Capture before the asynchronous DataStore write. A later command can
        // close the decoder, but cannot change this immutable session snapshot.
        val session = currentSession(snapshot)
        scope.launch { sessionStore.save(session) }
    }

    private fun currentSession(snapshot: PlaybackQueueSnapshot = queue.snapshot()): PlaybackSession {
        val positionMs = when (val current = state.value) {
            is PlaybackState.Playing -> decoder?.positionMs() ?: current.positionMs
            is PlaybackState.Paused -> decoder?.positionMs() ?: current.positionMs
            else -> 0L
        }
        return PlaybackSession(snapshot, positionMs.coerceAtLeast(0L))
    }

    private suspend fun clearRestoredSession() {
        decoder?.close(); decoder = null; preloadedItem = null
        queue.clear()
        queueState.value = queue.snapshot()
        mediaSession.setQueue(emptyList())
        state.value = PlaybackState.Idle
        mediaSession.setPlaybackState(androidPlaybackState(AndroidMediaPlaybackState.STATE_NONE, 0L))
        mediaSession.isActive = false
        stopForeground(STOP_FOREGROUND_REMOVE)
        sessionStore.clear()
    }

    /** Keep native idle slot aligned with the queue's immediate next item. */
    private suspend fun preloadNext() {
        val nextId = queue.peekNext()
        val currentDecoder = decoder ?: return
        if (nextId == preloadedItem?.trackId && currentDecoder.hasPreloaded()) return
        currentDecoder.clearPreloaded()
        preloadedItem = nextId?.let { id -> AndroidPlaybackRuntime.controller().resolve(id) }
        preloadedItem?.let { item ->
            runCatching { currentDecoder.preload(File(item.audioPath), normalizationGain(item, queue.peekNext())) }
                .onSuccess { loaded ->
                    if (!loaded) preloadedItem = null
                }
                .onFailure { error ->
                    Log.w(PlaybackLogTag, "Unable to preload next id=${item.trackId}", error)
                    preloadedItem = null
                }
        }
    }

    /** Native promotes audio first; this service transaction promotes queue/UI metadata. */
    private suspend fun consumeNativeTransition() {
        val transition = decoder?.consumeTransition() ?: return
        val incoming = preloadedItem ?: return
        val queueTransition = queue.next()
        if (queueTransition !is QueueTransition.Play || queueTransition.trackId != incoming.trackId) {
            fail(incoming.trackId, "Native transition no longer matches the playback queue")
            return
        }
        preloadedItem = null
        val currentDecoder = decoder ?: return
        val positionMs = currentDecoder.positionMs()
        val durationMs = currentDecoder.durationMs()
        if (transition == NativeTransition.CrossfadeStarted) {
            listeningFadeOutgoing = (state.value as? PlaybackState.Playing)?.item?.trackId
            listeningFadeStartedAt = System.currentTimeMillis()
            listeningFadeStartedElapsed = SystemClock.elapsedRealtime()
        } else {
            clearArtworkCrossfade()
        }
        state.value = PlaybackState.Playing(incoming, positionMs, durationMs)
        enqueueListening(listeningTracker?.finish(PlaybackEndReason.COMPLETED, System.currentTimeMillis(), SystemClock.elapsedRealtime()))
        enqueueListening(listeningTracker?.start(incoming.trackId, positionMs, System.currentTimeMillis(), SystemClock.elapsedRealtime()))
        lastFm.startPlayback(incoming.trackId, positionMs)
        publishNowPlaying(incoming, AndroidMediaPlaybackState.STATE_PLAYING, positionMs, durationMs)
        updateNotification()
        // During a crossfade both native slots are live (incoming + outgoing).
        // Loading i+2 here would reuse the outgoing slot and cut i off instead
        // of letting it fade out. The ticker reloads after the fade completes.
        if (canPreloadNext(currentDecoder.isCrossfading())) preloadNext()
        publishQueue()
        Log.d(PlaybackLogTag, "Consumed native transition=$transition id=${incoming.trackId}")
    }

    private suspend fun normalizationGain(item: PlaybackItem, nextId: String?): Float {
        val analyses = AndroidSyncRuntime.syncStore().activeAnalyses()
        if (analyses.isEmpty()) {
            if (normalizationSettings.enabled) normalizationPreferences.disable()
            return 0f
        }
        val next = nextId?.let { AndroidPlaybackRuntime.controller().resolve(it) }
        val continuousAlbum = normalizationSettings.mode == NormalizationMode.Album &&
            item.albumId.isNotEmpty() && item.albumId == next?.albumId
        val albumAnalyses = if (continuousAlbum) {
            AndroidSyncRuntime.syncStore().tracks.first().filter { it.albumId == item.albumId }.mapNotNull { analyses[it.id] }
        } else emptyList()
        return normalizationGainDb(normalizationSettings, item.analysis, albumAnalyses, continuousAlbum)
    }

    private suspend fun refreshNormalizationGains() {
        val current = when (val value = state.value) {
            is PlaybackState.Playing -> value.item
            is PlaybackState.Paused -> value.item
            is PlaybackState.Preparing -> value.item
            else -> null
        } ?: return
        val nextId = queue.peekNext()
        decoder?.setNormalizationGains(normalizationGain(current, nextId), preloadedItem?.let { normalizationGain(it, queue.peekNext()) } ?: 0f)
    }

    private fun maybeStartCrossfade(): Boolean {
        val current = state.value as? PlaybackState.Playing ?: return false
        val currentDecoder = decoder ?: return false
        val incoming = preloadedItem ?: return false
        if (currentDecoder.isCrossfading()) return false
        if (!shouldStartCrossfade(
                crossfadeSeconds = crossfadeSeconds.value,
                positionMs = currentDecoder.positionMs(),
                durationMs = current.durationMs,
                hasPreloadedNext = preloadedItem != null && currentDecoder.hasPreloaded(),
            )
        ) return false
        val effectiveDurationMs = crossfadeDurationMs(
            crossfadeSeconds = crossfadeSeconds.value,
            positionMs = currentDecoder.positionMs(),
            durationMs = current.durationMs,
        )
        currentDecoder.beginCrossfade(effectiveDurationMs)
        if (currentDecoder.isCrossfading()) {
            listeningFadeMaxMs = effectiveDurationMs
            nextArtworkCrossfadeId += 1
            artworkCrossfade.value = ArtworkCrossfadeTransition(
                id = nextArtworkCrossfadeId,
                fromArtworkPath = current.item.artworkPath,
                toArtworkPath = incoming.artworkPath,
                startedAtElapsedMs = SystemClock.elapsedRealtime(),
            )
        }
        return true
    }

    private fun clearArtworkCrossfade() {
        artworkCrossfade.value = null
    }

    private fun showForeground(item: PlaybackItem) {
        createChannel()
        startForeground(NotificationId, notification(item), ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK)
    }

    private fun updateNotification() {
        val item = when (val current = state.value) {
            is PlaybackState.Playing -> current.item
            is PlaybackState.Paused -> current.item
            else -> return
        }
        getSystemService(NotificationManager::class.java).notify(NotificationId, notification(item))
    }

    private fun registerNoisyAudioReceiver() {
        val filter = IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            registerReceiver(noisyAudioReceiver, filter, RECEIVER_NOT_EXPORTED)
        } else {
            @Suppress("DEPRECATION")
            registerReceiver(noisyAudioReceiver, filter)
        }
    }

    /** Publishes metadata and transport state to Android System Now Playing surfaces. */
    private fun publishNowPlaying(item: PlaybackItem, state: Int, positionMs: Long, durationMs: Long) {
        mediaSession.isActive = true
        val metadata = MediaMetadata.Builder()
                .putString(MediaMetadata.METADATA_KEY_MEDIA_ID, item.trackId)
                .putString(MediaMetadata.METADATA_KEY_TITLE, item.title)
                .putString(MediaMetadata.METADATA_KEY_ARTIST, item.artist)
                .putLong(MediaMetadata.METADATA_KEY_DURATION, durationMs)
        loadNowPlayingArtwork(item.artworkPath)?.let { artwork ->
            metadata.putBitmap(MediaMetadata.METADATA_KEY_ALBUM_ART, artwork)
            metadata.putBitmap(MediaMetadata.METADATA_KEY_ART, artwork)
            metadata.putBitmap(MediaMetadata.METADATA_KEY_DISPLAY_ICON, artwork)
        }
        mediaSession.setMetadata(metadata.build())
        mediaSession.setPlaybackState(androidPlaybackState(state, positionMs))
        Log.d(PlaybackLogTag, "Published Android Now Playing id=${item.trackId} state=$state")
    }

    private fun updateNowPlayingTransportState() {
        when (val current = state.value) {
            is PlaybackState.Playing -> mediaSession.setPlaybackState(
                androidPlaybackState(AndroidMediaPlaybackState.STATE_PLAYING, decoder?.positionMs() ?: current.positionMs),
            )
            is PlaybackState.Paused -> mediaSession.setPlaybackState(
                androidPlaybackState(AndroidMediaPlaybackState.STATE_PAUSED, decoder?.positionMs() ?: current.positionMs),
            )
            else -> Unit
        }
    }

    private fun refreshPlaybackPosition() {
        val current = state.value as? PlaybackState.Playing ?: return
        val positionMs = decoder?.positionMs()?.let { clampSeekPosition(it, current.durationMs) } ?: return
        if (positionMs == current.positionMs) return
        state.value = current.copy(positionMs = positionMs)
        mediaSession.setPlaybackState(androidPlaybackState(AndroidMediaPlaybackState.STATE_PLAYING, positionMs))
        lastFm.reportPlayback(current.item.toLastFmTrack(), positionMs, current.durationMs)
    }

    private fun enqueueListening(writes: List<ListeningWrite>?) {
        writes?.forEach { write ->
            if (listeningWrites.trySend(write).isFailure) Log.w(PlaybackLogTag, "Listening write queue is full")
        }
    }

    private fun finishListeningCrossfade() {
        val outgoing = listeningFadeOutgoing ?: return
        val elapsed = (SystemClock.elapsedRealtime() - listeningFadeStartedElapsed).coerceAtLeast(0).coerceAtMost(listeningFadeMaxMs)
        enqueueListening(listeningTracker?.splitCrossfadeOverlap(outgoing, listeningFadeStartedAt, elapsed))
        listeningFadeOutgoing = null
        listeningFadeStartedAt = 0
        listeningFadeStartedElapsed = 0
        listeningFadeMaxMs = 0
    }

    private fun PlaybackItem.toLastFmTrack() = LastFmTrack(
        id = trackId,
        title = title,
        artist = artist,
        album = album,
        albumArtist = albumArtist,
        trackNumber = trackNumber,
    )

    private fun androidPlaybackState(state: Int, positionMs: Long): AndroidMediaPlaybackState =
        AndroidMediaPlaybackState.Builder()
            .setActions(
                AndroidMediaPlaybackState.ACTION_PLAY or
                    AndroidMediaPlaybackState.ACTION_PAUSE or
                    AndroidMediaPlaybackState.ACTION_PLAY_PAUSE or
                    AndroidMediaPlaybackState.ACTION_SKIP_TO_NEXT or
                    AndroidMediaPlaybackState.ACTION_SKIP_TO_PREVIOUS or
                    AndroidMediaPlaybackState.ACTION_SEEK_TO or
                    AndroidMediaPlaybackState.ACTION_STOP,
            )
            .setActiveQueueItemId(activeQueueItemId(queue.snapshot()))
            .setState(state, positionMs, if (state == AndroidMediaPlaybackState.STATE_PLAYING) 1f else 0f)
            .build()

    private fun loadNowPlayingArtwork(path: String?): Bitmap? {
        if (path.isNullOrBlank()) return null
        nowPlayingArtworkCache.get(path)?.let { return it }
        val artwork = runCatching {
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeFile(path, bounds)
            var sampleSize = 1
            while (bounds.outWidth / (sampleSize * 2) >= NowPlayingArtworkSizePx &&
                bounds.outHeight / (sampleSize * 2) >= NowPlayingArtworkSizePx
            ) sampleSize *= 2
            BitmapFactory.decodeFile(path, BitmapFactory.Options().apply {
                inSampleSize = sampleSize
                inPreferredConfig = Bitmap.Config.ARGB_8888
            })
        }.getOrNull()
        if (artwork != null) nowPlayingArtworkCache.put(path, artwork)
        else Log.w(PlaybackLogTag, "Unable to decode Now Playing artwork path=$path")
        return artwork
    }

    private fun notification(item: PlaybackItem): Notification = Notification.Builder(this, ChannelId)
        .setSmallIcon(R.drawable.ic_launcher_monochrome)
        .setContentTitle(item.title)
        .setContentText(item.artist)
        .setContentIntent(nowPlayingContentIntent())
        .setVisibility(Notification.VISIBILITY_PUBLIC)
        .setOnlyAlertOnce(true)
        .setOngoing(true)
        .setStyle(Notification.MediaStyle().setMediaSession(mediaSession.sessionToken))
        .build()

    private fun nowPlayingContentIntent(): PendingIntent = PendingIntent.getActivity(
        this,
        0,
        Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP
        },
        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
    )

    private fun createChannel() {
        getSystemService(NotificationManager::class.java).createNotificationChannel(
            NotificationChannel(ChannelId, getString(R.string.playback_notification_channel), NotificationManager.IMPORTANCE_LOW),
        )
    }

    companion object {
        internal const val ActionPlay = "me.misa198.airmedy.player.PLAY"
        internal const val ActionShuffle = "me.misa198.airmedy.player.SHUFFLE"
        internal const val ActionPause = "me.misa198.airmedy.player.PAUSE"
        private const val ActionPauseForTransientFocusLoss = "me.misa198.airmedy.player.PAUSE_FOR_TRANSIENT_FOCUS_LOSS"
        private const val ActionDuck = "me.misa198.airmedy.player.DUCK"
        private const val ActionRestoreFocus = "me.misa198.airmedy.player.RESTORE_FOCUS"
        internal const val ActionResume = "me.misa198.airmedy.player.RESUME"
        internal const val ActionStop = "me.misa198.airmedy.player.STOP"
        internal const val ActionClearQueue = "me.misa198.airmedy.player.CLEAR_QUEUE"
        internal const val ActionNext = "me.misa198.airmedy.player.NEXT"
        internal const val ActionPrevious = "me.misa198.airmedy.player.PREVIOUS"
        internal const val ActionSeek = "me.misa198.airmedy.player.SEEK"
        internal const val ActionSetShuffle = "me.misa198.airmedy.player.SET_SHUFFLE"
        internal const val ActionSetRepeat = "me.misa198.airmedy.player.SET_REPEAT"
        internal const val ActionPlayNext = "me.misa198.airmedy.player.PLAY_NEXT"
        internal const val ActionAppend = "me.misa198.airmedy.player.APPEND"
        internal const val ActionSelect = "me.misa198.airmedy.player.SELECT"
        internal const val ActionRemove = "me.misa198.airmedy.player.REMOVE"
        internal const val ActionReorder = "me.misa198.airmedy.player.REORDER"
        internal const val ActionStartMoodRadio = "me.misa198.airmedy.player.START_MOOD_RADIO"
        internal const val TrackIdsExtra = "track_ids"
        internal const val TrackIdExtra = "track_id"
        internal const val StartIndexExtra = "start_index"
        internal const val PositionMsExtra = "position_ms"
        internal const val EnabledExtra = "enabled"
        internal const val RepeatModeExtra = "repeat_mode"
        private const val PreviousRestartThresholdMs = 3_000L
        private const val DuckedFocusGain = 0.2f
        private const val ChannelId = "playback"
        private const val NotificationId = 2002
        private const val NowPlayingArtworkSizePx = 512
        private const val ListeningInitializationWaitMs = 1_000L
        private const val ListeningRetentionMs = 180L * 24 * 60 * 60 * 1_000
        private val PreloadResyncActions = setOf(
            ActionSetShuffle, ActionSetRepeat, ActionPlayNext, ActionRemove, ActionReorder, ActionStartMoodRadio,
        )
        private val MoodRadioStoppingActions = setOf(
            ActionPlay, ActionShuffle, ActionStop, ActionClearQueue, ActionPlayNext, ActionAppend, ActionRemove, ActionReorder,
        )
        private val nowPlayingArtworkCache = LruCache<String, Bitmap>(20)
        internal val state = MutableStateFlow<PlaybackState>(PlaybackState.Idle)
        internal val queueState = MutableStateFlow(PlaybackQueueSnapshot())
        internal val crossfadeSeconds = MutableStateFlow(CrossfadeDisabledSeconds)
        internal val blendArtworkDuringCrossfade = MutableStateFlow(true)
        internal val artworkCrossfade = MutableStateFlow<ArtworkCrossfadeTransition?>(null)
        internal val moodRadioActive = MutableStateFlow(false)
        private var nextArtworkCrossfadeId = 0L
        internal const val ActionSetCrossfade = "me.misa198.airmedy.player.SET_CROSSFADE"
        internal const val CrossfadeSecondsExtra = "crossfade_seconds"
        internal fun intent(context: Context, action: String) = Intent(context, PlaybackService::class.java).setAction(action)
    }
}

internal suspend fun drainPlaybackListeningWrites(
    writes: ReceiveChannel<ListeningWrite>,
    recover: suspend () -> Unit,
    onRecoveryFailure: (Exception) -> Unit,
    record: suspend (ListeningWrite) -> Unit,
) {
    try {
        recover()
    } catch (error: CancellationException) {
        throw error
    } catch (error: Exception) {
        onRecoveryFailure(error)
    }
    for (write in writes) record(write)
}
