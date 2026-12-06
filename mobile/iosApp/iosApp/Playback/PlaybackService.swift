import Foundation
import SharedLogic

enum PlayerRepeatMode: String, Codable, Sendable {
    case off, one, all

    init(_ mode: RepeatMode) {
        self = mode == .one ? .one : mode == .all ? .all : .off
    }

    var kotlin: RepeatMode {
        switch self {
        case .off: .off
        case .one: .one
        case .all: .all
        }
    }

    var next: PlayerRepeatMode {
        switch self {
        case .off: .all
        case .all: .one
        case .one: .off
        }
    }
}

/// Everything the UI renders about playback, published by `PlaybackService`.
struct PlaybackSnapshot: Equatable, Sendable {
    enum Status: Equatable, Sendable {
        case idle, playing, paused
        case preparing(startPaused: Bool)
        case failed(String)

        var isPreparing: Bool {
            if case .preparing = self { return true }
            return false
        }

        var isPaused: Bool {
            switch self {
            case .paused, .preparing(startPaused: true): true
            default: false
            }
        }
    }

    struct Queue: Equatable, Sendable {
        var trackIDs: [String] = []
        var currentIndex = -1
        var shuffle = false
        var repeatMode = PlayerRepeatMode.off

        var currentTrackID: String? {
            trackIDs.indices.contains(currentIndex) ? trackIDs[currentIndex] : nil
        }

        mutating func moveTrack(from source: Int, to destination: Int) -> Bool {
            guard source != destination, trackIDs.indices.contains(source),
                  trackIDs.indices.contains(destination) else { return false }
            let currentTrackID = currentTrackID
            let moved = trackIDs.remove(at: source)
            trackIDs.insert(moved, at: destination)
            currentIndex = currentTrackID.flatMap { trackIDs.firstIndex(of: $0) } ?? -1
            return true
        }
    }

    /// A fullscreen artwork blend triggered by an automatic audio crossfade.
    struct ArtworkTransition: Equatable, Sendable {
        let id: Int
        let from: URL?
        let to: URL?
        let duration = 3.0
        let startedElapsedMs: Int64

        var elapsed: Double {
            Double(max(0, PlaybackService.elapsedMs() - startedElapsedMs)) / 1_000
        }
    }

    var status = Status.idle
    var item: PlaybackItem?
    var position = 0.0
    var duration = 0.0
    var queue = Queue()
    var artworkTransition: ArtworkTransition?
    var listeningRevision = 0
    var moodRadioEligibleTrackIDs: Set<String> = []
    var moodRadioActive = false

    var isPlaying: Bool { status == .playing }
}

/// The app-scoped owner of iOS playback: the shared `PlaybackQueue`, the
/// AVAudioEngine/SFBAudioEngine graph, the audio session, remote commands,
/// listening history and the resumable session.
///
/// It follows the Android `PlaybackService` and macOS `PlaybackService` contracts:
/// queue rules come from `SharedLogic`, the successor is pre-loaded for gapless
/// playback or crossfade, Previous restarts after three seconds, repeat-off
/// playback stops on the last track, and a restored session is always paused.
/// Commands are serialized by the actor; native callbacks re-enter through it.
actor PlaybackService {
    static let previousRestartThreshold = 3.0
    static let tickInterval: Duration = .milliseconds(250)
    static let listeningRetentionMs: Int64 = 180 * 24 * 60 * 60 * 1_000

    private let library: any PlaybackLibrary
    private let sessionStore: PlaybackSessionStore
    private let deviceID: @Sendable () -> String?
    private let controls: NowPlayingControls
    private let lastFm: IOSLastFmService?
    private var lastFmPlayback: LastFmPlayback?
    private let queue = PlaybackQueue(random: KotlinRandom.Default.shared)
    private var audioSession: PlaybackAudioSession?
    private var graph: AudioEngineGraph?
    private var settings = PlaybackSettings()
    private var tracker: ListeningTracker?
    private var state = PlaybackSnapshot()
    private var moodRadioTracks: [MoodRadioTrack] = []
    private var moodRadioEligibleTrackIDs: Set<String> = []
    private var moodRadioSeedID: String?
    private var moodRadioLastRefill: (currentID: String, count: Int)?
    private var listeningRevision = 0
    private var subscribers: [UUID: AsyncStream<PlaybackSnapshot>.Continuation] = [:]
    private var started = false
    /// The engine holds the current track; false after Stop or a repeat-off end.
    private var loaded = false
    /// The queue item the engine has pre-loaded as the successor.
    private var preloadedID: String?
    private var fade: (outgoingID: String, startedAt: Int64, startedElapsed: Int64, maxMs: Int64)?
    private var nextTransitionID = 0
    private var ticker: Task<Void, Never>?
    private var ticks = 0
    private var resumeAfterInterruption = false
    private var stall = PlaybackStallMonitor()
    /// Render-clock position from the last tick. Ahead of `state.position` by the
    /// output latency of a wireless route, equal to it otherwise.
    private var renderedPosition = 0.0
    private var lastHardLoad = 0.0
    private var onNormalizationUnavailable: (@Sendable () -> Void)?

    init(library: any PlaybackLibrary, sessionStore: PlaybackSessionStore = PlaybackSessionStore(),
         controls: NowPlayingControls, lastFm: IOSLastFmService? = nil, deviceID: @escaping @Sendable () -> String?) {
        self.library = library
        self.sessionStore = sessionStore
        self.controls = controls
        self.lastFm = lastFm
        self.deviceID = deviceID
    }

    // MARK: Observation

    func updates() -> AsyncStream<PlaybackSnapshot> {
        let id = UUID()
        return AsyncStream { continuation in
            subscribers[id] = continuation
            continuation.yield(state)
            continuation.onTermination = { [weak self] _ in Task { await self?.removeSubscriber(id) } }
        }
    }

    private func removeSubscriber(_ id: UUID) { subscribers.removeValue(forKey: id) }

    private func publish() {
        state.listeningRevision = listeningRevision
        state.moodRadioEligibleTrackIDs = moodRadioEligibleTrackIDs
        state.moodRadioActive = moodRadioSeedID != nil
        for continuation in subscribers.values { continuation.yield(state) }
    }

    func queueEntries(_ trackIDs: [String]) -> [String: QueueEntry] {
        do {
            return try library.queueEntries(trackIDs)
        } catch {
            Log.playback.error("Queue metadata failed: \(String(describing: error))")
            return [:]
        }
    }

    // MARK: Lifecycle

    /// Recovers listening history, registers remote commands and restores the
    /// previous session paused. Playback never starts by itself.
    func start(settings: PlaybackSettings, onNormalizationUnavailable: @escaping @Sendable () -> Void) async {
        guard !started else { return }
        started = true
        self.settings = settings
        self.onNormalizationUnavailable = onNormalizationUnavailable
        reloadMoodRadioTracks()
        publish()
        let now = Self.wallMs()
        do {
            try library.recoverListening(now: now, before: now - Self.listeningRetentionMs)
        } catch {
            Log.playback.error("Unable to recover listening history: \(String(describing: error))")
        }
        if let id = deviceID() {
            tracker = ListeningTracker(sourceDeviceId: id) { UUID().uuidString.lowercased() }
        } else {
            Log.playback.notice("Listening history is unavailable without a device identity")
        }
        audioSession = PlaybackAudioSession { [weak self] event in
            Task { await self?.handle(event) }
        }
        await controls.setup { [weak self] command in
            Task { await self?.handle(command) }
        }
        await restoreSession()
    }

    /// Saves the queue and position, e.g. when the app moves to the background.
    func persist() {
        let snapshot = queue.snapshot()
        guard !snapshot.activeTrackIds.isEmpty else {
            sessionStore.clear()
            return
        }
        sessionStore.save(PlaybackSessionStore.Session(snapshot: snapshot, positionMs: Int64(currentPosition() * 1000)))
    }

    func apply(_ settings: PlaybackSettings) {
        let previous = self.settings
        self.settings = settings
        guard let graph else { return }
        if previous.equalizerEnabled != settings.equalizerEnabled || previous.equalizerGains != settings.equalizerGains {
            graph.setEqualizer(gains: settings.equalizerGains, enabled: settings.equalizerEnabled)
        }
        if previous.crossfadeSeconds != settings.crossfadeSeconds {
            // A running fade keeps its duration; only the next transition changes.
            graph.setCrossfade(Double(settings.crossfadeSeconds))
            if !graph.isCrossfading {
                // Gapless and crossfade pre-load on different decks.
                graph.clearEnqueued()
                preloadedID = nil
                preloadNext()
            }
        }
        if !settings.blendArtworkDuringCrossfade, state.artworkTransition != nil {
            state.artworkTransition = nil
            publish()
        }
        let normalizationChanged = previous.normalizationEnabled != settings.normalizationEnabled
            || previous.normalizationMode != settings.normalizationMode
            || previous.normalizationTargetLufs != settings.normalizationTargetLufs
            || previous.normalizationPreventClip != settings.normalizationPreventClip
        if normalizationChanged, let item = state.item, loaded {
            graph.setNormalizationGain(gain(for: item, nextID: queue.peekNext()))
        }
    }

    // MARK: Queue commands

    func play(_ trackIDs: [String], startIndex: Int = 0, shuffled: Bool = false) async {
        guard !trackIDs.isEmpty, trackIDs.indices.contains(startIndex) else { return }
        stopMoodRadio()
        let request = PlaybackRequest(trackIds: trackIDs, startIndex: Int32(startIndex))
        await handle(shuffled ? queue.playShuffled(request: request) : queue.play(request: request), ending: .skipped)
        publishQueue()
    }

    func playNext(_ trackIDs: [String]) {
        guard !trackIDs.isEmpty else { return }
        stopMoodRadio()
        _ = queue.playNext(trackIds: trackIDs)
        resyncPreload()
        publishQueue()
    }

    func append(_ trackIDs: [String]) {
        guard !trackIDs.isEmpty else { return }
        stopMoodRadio()
        _ = queue.append(trackIds: trackIDs)
        if state.status == .idle, !loaded, queue.snapshot().currentTrackId == nil {
            // Appending to an empty queue only selects; Play starts it.
            _ = queue.select(trackId: trackIDs[0])
        }
        resyncPreload()
        publishQueue()
    }

    func select(_ trackID: String) async {
        await handle(queue.select(trackId: trackID), ending: .skipped)
        resyncPreload()
        publishQueue()
    }

    func remove(_ trackID: String) async {
        stopMoodRadio()
        await handle(queue.removeFromQueue(trackId: trackID), ending: .skipped)
        resyncPreload()
        publishQueue()
    }

    func reorder(_ trackIDs: [String], replacing expectedOrder: [String]) {
        if queue.snapshot().activeTrackIds == expectedOrder {
            stopMoodRadio()
            _ = queue.reorderQueue(trackIds: trackIDs)
            resyncPreload()
        }
        publishQueue()
    }

    func clearQueue() async {
        stopMoodRadio()
        await handle(queue.clear(), ending: .stopped)
        publishQueue()
    }

    func setShuffle(_ enabled: Bool) {
        _ = queue.setShuffle(enabled: enabled)
        resyncPreload()
        publishQueue()
    }

    func setRepeatMode(_ mode: PlayerRepeatMode) {
        queue.setRepeatMode(mode: mode.kotlin)
        resyncPreload()
        publishQueue()
    }

    // MARK: Mood Radio

    func startMoodRadio(seedID: String) async {
        guard moodRadioEligibleTrackIDs.contains(seedID) else { return }
        let selected = IosMoodRadio.shared.selectTrackIds(seedId: seedID, tracks: moodRadioTracks, excludedIds: [])
        guard !selected.isEmpty else { return }
        moodRadioSeedID = seedID
        moodRadioLastRefill = nil
        let trackIDs = [seedID] + selected
        if queue.snapshot().currentTrackId == seedID {
            _ = queue.replaceKeepingCurrent(trackIds: trackIDs)
            resyncPreload()
        } else {
            let request = PlaybackRequest(trackIds: trackIDs, startIndex: 0)
            await handle(queue.play(request: request), ending: .skipped)
        }
        publishQueue()
    }

    private func reloadMoodRadioTracks() {
        do {
            moodRadioTracks = try library.moodRadioTracks()
        } catch {
            Log.playback.error("Unable to load Mood Radio analysis: \(String(describing: error))")
            moodRadioTracks = []
        }
        moodRadioEligibleTrackIDs = Set(moodRadioTracks.map(\.id))
        moodRadioLastRefill = nil
        if let seedID = moodRadioSeedID, !moodRadioEligibleTrackIDs.contains(seedID) { stopMoodRadio() }
    }

    private func refillMoodRadioIfNeeded() {
        guard let seedID = moodRadioSeedID else { return }
        let snapshot = queue.snapshot()
        let trackIDs = snapshot.activeTrackIds
        guard let currentID = snapshot.currentTrackId,
              trackIDs.count - Int(snapshot.currentIndex) - 1 < Int(MoodRadioKt.MoodRadioRefillThreshold),
              moodRadioLastRefill?.currentID != currentID || moodRadioLastRefill?.count != trackIDs.count else { return }
        moodRadioLastRefill = (currentID, trackIDs.count)
        let selected = IosMoodRadio.shared.selectTrackIds(seedId: seedID, tracks: moodRadioTracks, excludedIds: Set(trackIDs))
        guard !selected.isEmpty else { return }
        _ = queue.append(trackIds: selected)
        preloadNext()
    }

    private func stopMoodRadio() {
        moodRadioSeedID = nil
        moodRadioLastRefill = nil
    }

    // MARK: Transport commands

    func togglePlayPause() async {
        if state.status == .playing { pause() } else { await resume() }
    }

    func pause() {
        resumeAfterInterruption = false
        pauseCurrent()
    }

    func resume() async {
        resumeAfterInterruption = false
        guard queue.snapshot().currentTrackId != nil else {
            // A finished, non-repeating queue retains its items; Play starts it again.
            if !queue.snapshot().activeTrackIds.isEmpty { await handle(queue.restart(), ending: .stopped) }
            return
        }
        if state.status == .playing, stall.isStalled(at: Self.elapsedMs()) {
            // e.g. Play from Control Center after iOS stopped audio output in the background.
            return await recoverStalledPlayback(resume: true)
        }
        guard state.status != .playing, !state.status.isPreparing else { return }
        guard loaded, let graph, let item = state.item, item.trackID == queue.snapshot().currentTrackId else {
            let completed = state.duration > 0 && state.position >= state.duration
            if completed {
                await handle(queue.restart(), ending: .stopped)
            } else {
                await playCurrent(startPosition: state.position)
            }
            publishQueue()
            return
        }
        guard audioSession?.activate() == true, graph.play() else {
            // The engine may have been invalidated by the system; reload at the same position.
            loaded = false
            let attempt = lastFmPlayback
            await playCurrent(startPosition: state.position, lastFmAttempt: attempt)
            return
        }
        state.status = .playing
        let position = graph.position()
        if lastFmPlayback == nil { lastFmPlayback = LastFmPlayback(positionMs: Int64(position * 1000)) }
        if tracker?.activeTrackId == item.trackID {
            tracker?.resume(wallMs: Self.wallMs(), elapsedMs: Self.elapsedMs())
        } else {
            record(tracker?.start(trackId: item.trackID, positionMs: Int64(position * 1000), wallMs: Self.wallMs(),
                                  elapsedMs: Self.elapsedMs()))
        }
        state.position = position
        startTicker()
        publish()
        await updateNowPlaying()
        persist()
    }

    @discardableResult
    func next() async -> String? {
        await handle(queue.next(), ending: .skipped, preserveState: true)
        publishQueue()
        return state.item?.trackID
    }

    @discardableResult
    func previous() async -> String? {
        if currentPosition() > Self.previousRestartThreshold, loaded || state.status == .paused {
            if loaded {
                seek(to: 0)
            } else {
                await playCurrent(startPaused: true)
            }
        } else {
            await handle(queue.previous(), ending: .skipped, preserveState: true)
            publishQueue()
        }
        return state.item?.trackID
    }

    /// `trackID` names the track the caller saw; a seek arriving after a
    /// transition is dropped instead of being applied to the next track.
    func seek(to seconds: Double, trackID: String? = nil) {
        guard seconds.isFinite, let item = state.item, loaded, let graph else { return }
        if let trackID, trackID != item.trackID { return }
        finishFadeTracking()
        clearArtworkTransition()
        let target = state.duration > 0 ? min(max(seconds, 0), state.duration) : max(seconds, 0)
        graph.seek(target)
        lastFmPlayback?.seek(positionMs: Int64(target * 1000))
        state.position = target
        publish()
        Task { await updateNowPlaying() }
        persist()
    }

    /// The library snapshot changed (a sync finished or the user unpaired).
    /// Tracks no longer available leave the queue; losing the current one stops playback.
    func libraryChanged() async {
        reloadMoodRadioTracks()
        publish()
        let snapshot = queue.snapshot()
        guard !snapshot.activeTrackIds.isEmpty else { return }
        let available: Set<String>
        do {
            available = try library.availableTrackIDs(snapshot.activeTrackIds)
        } catch {
            Log.playback.error("Unable to validate the queue: \(String(describing: error))")
            return
        }
        guard available.count != snapshot.activeTrackIds.count else {
            if moodRadioSeedID != nil { publishQueue() }
            return
        }
        if let current = snapshot.currentTrackId, !available.contains(current) {
            Log.playback.notice("The playing track left the library; stopping playback")
            stopPlayback()
            _ = queue.clear()
            sessionStore.clear()
            publishQueue()
            return
        }
        queue.restore(snapshot: Self.filtered(snapshot, available: available))
        preloadedID = preloadedID.flatMap { available.contains($0) ? $0 : nil }
        resyncPreload()
        publishQueue()
    }

    // MARK: Transitions

    private func handle(_ transition: any QueueTransition, ending reason: PlaybackEndReason,
                        preserveState: Bool = false) async {
        switch transition {
        case is QueueTransitionPlay:
            finishFadeTracking()
            record(tracker?.finish(reason: reason, wallMs: Self.wallMs(), elapsedMs: Self.elapsedMs()))
            await playCurrent(startPaused: preserveState && state.status == .paused)
        case is QueueTransitionStopAtCurrent:
            stopAtCurrent(reason: reason)
        case is QueueTransitionStop:
            stopPlayback()
        default:
            break
        }
    }

    /// Hard-loads the queue's current item, discarding any fade or pre-load.
    private func playCurrent(startPosition: Double = 0, startPaused: Bool = false, startTracking: Bool = true,
                             lastFmAttempt: LastFmPlayback? = nil) async {
        finishFadeTracking()
        clearArtworkTransition()
        guard let trackID = queue.snapshot().currentTrackId else { return stopPlayback() }
        let item: PlaybackItem
        do {
            guard let resolved = try library.playbackItem(trackID: trackID) else {
                return fail(trackID, String(localized: "player_error_unavailable"))
            }
            item = resolved
        } catch {
            return fail(trackID, error.localizedDescription)
        }
        stopTicker()
        state.item = item
        state.status = .preparing(startPaused: startPaused)
        state.position = startPosition
        state.duration = item.durationHint
        publish()
        if !startPaused, audioSession?.activate() != true {
            return fail(trackID, String(localized: "player_error_audio_session"))
        }
        guard let graph = makeGraph() else { return fail(trackID, String(localized: "player_error_audio_session")) }
        preloadedID = nil
        lastHardLoad = ProcessInfo.processInfo.systemUptime
        guard graph.load(path: item.audioURL.path) else {
            loaded = false
            return fail(trackID, String(localized: "player_error_decode"))
        }
        loaded = true
        graph.setNormalizationGain(gain(for: item, nextID: queue.peekNext()))
        let duration = graph.duration()
        if duration > 0 { state.duration = duration }
        if startPosition > 0 {
            let target = state.duration > 0 ? min(startPosition, state.duration) : startPosition
            graph.seek(target)
            state.position = target
        }
        if startTracking { lastFmPlayback = nil }
        if startPaused {
            state.status = .paused
        } else {
            guard graph.play() else { return fail(trackID, String(localized: "player_error_decode")) }
            state.status = .playing
            let positionMs = Int64(state.position * 1000)
            if startTracking {
                lastFmPlayback = lastFmAttempt ?? LastFmPlayback(positionMs: positionMs)
                record(tracker?.start(trackId: trackID, positionMs: positionMs, wallMs: Self.wallMs(), elapsedMs: Self.elapsedMs()))
            } else {
                tracker?.resumeAfterInterruption(elapsedMs: Self.elapsedMs())
            }
            startTicker()
        }
        preloadNext()
        publish()
        await updateNowPlaying()
        persist()
    }

    /// `listenedUntil` is the monotonic time audio was last heard, when it stopped earlier than now.
    private func pauseCurrent(listenedUntil: Int64? = nil) {
        guard state.status == .playing || state.status.isPreparing else { return }
        finishFadeTracking()
        clearArtworkTransition()
        stopTicker()
        graph?.pause()
        let now = Self.elapsedMs()
        let heard = min(listenedUntil ?? now, now)
        record(tracker?.pause(wallMs: Self.wallMs() - (now - heard), elapsedMs: heard))
        state.position = currentPosition()
        state.status = .paused
        publish()
        Task { await updateNowPlaying() }
        persist()
    }

    private func stopPlayback() {
        stopMoodRadio()
        finishFadeTracking()
        record(tracker?.finish(reason: .stopped, wallMs: Self.wallMs(), elapsedMs: Self.elapsedMs()))
        clearArtworkTransition()
        stopTicker()
        graph?.stop()
        loaded = false
        preloadedID = nil
        state.status = .idle
        state.item = nil
        state.position = 0
        state.duration = 0
        audioSession?.deactivate()
        publish()
        Task { await controls.clear() }
    }

    /// Repeat-off playback or manual navigation exhausted the queue: keep the
    /// last item selected and paused. A natural end leaves it at its end, so
    /// Play then restarts the queue; a manual stop rewinds it.
    private func stopAtCurrent(reason: PlaybackEndReason) {
        guard state.item != nil else { return stopPlayback() }
        finishFadeTracking()
        record(tracker?.finish(reason: reason, wallMs: Self.wallMs(), elapsedMs: Self.elapsedMs()))
        clearArtworkTransition()
        stopTicker()
        graph?.stop()
        loaded = false
        preloadedID = nil
        state.position = reason == .completed ? state.duration : 0
        state.status = .paused
        publish()
        Task { await updateNowPlaying() }
        persist()
    }

    private func fail(_ trackID: String?, _ reason: String) {
        Log.playback.error("Playback failed for \(trackID ?? "-", privacy: .public): \(reason, privacy: .public)")
        finishFadeTracking()
        record(tracker?.finish(reason: .stopped, wallMs: Self.wallMs(), elapsedMs: Self.elapsedMs()))
        clearArtworkTransition()
        stopTicker()
        graph?.stop()
        loaded = false
        preloadedID = nil
        state.status = .failed(reason)
        state.position = 0
        publish()
        Task { await updateNowPlaying() }
    }

    // MARK: Pre-load, gapless hand-off and crossfade

    /// Queue edits that change the successor must also change the pre-loaded one.
    /// A running fade snaps first so its outgoing deck can host the new successor.
    private func resyncPreload() {
        guard loaded, let graph else { return }
        if graph.isCrossfading {
            graph.finishCrossfade()
            finishFadeTracking()
            clearArtworkTransition()
        }
        preloadNext()
    }

    /// Keeps the engine's successor aligned with the queue's immediate next item.
    private func preloadNext() {
        guard loaded, let graph, !graph.isCrossfading else { return }
        let nextID = queue.peekNext()
        if nextID == preloadedID, nextID != nil { return }
        graph.clearEnqueued()
        preloadedID = nil
        guard let nextID else { return }
        do {
            guard let next = try library.playbackItem(trackID: nextID) else { return }
            if graph.enqueueNext(path: next.audioURL.path) { preloadedID = nextID }
        } catch {
            Log.playback.error("Unable to pre-load \(nextID, privacy: .public): \(String(describing: error))")
        }
    }

    /// The active deck rendered a track's last frame. With crossfade off its
    /// successor is already audible; otherwise the pre-loaded deck starts now.
    private func trackEnded() async {
        guard state.status == .playing, let graph, !graph.isCrossfading else { return }
        // A stale end from the deck a hard load just replaced.
        guard ProcessInfo.processInfo.systemUptime - lastHardLoad > 0.3 else { return }
        let transition = queue.next()
        guard let play = transition as? QueueTransitionPlay else {
            if transition is QueueTransitionStopAtCurrent { stopAtCurrent(reason: .completed) } else { stopPlayback() }
            publishQueue()
            return
        }
        let id = play.trackId
        var handedOff = id == preloadedID
        preloadedID = nil
        let next = handedOff ? (try? library.playbackItem(trackID: id)) ?? nil : nil
        if handedOff, let next {
            handedOff = graph.startPreloaded(nextGainDB: gain(for: next, nextID: queue.peekNext()))
        }
        guard handedOff, let next else {
            await handle(QueueTransitionPlay(trackId: id), ending: .completed)
            publishQueue()
            return
        }
        clearArtworkTransition()
        record(tracker?.finish(reason: .completed, wallMs: Self.wallMs(), elapsedMs: Self.elapsedMs()))
        record(tracker?.start(trackId: id, positionMs: 0, wallMs: Self.wallMs(), elapsedMs: Self.elapsedMs()))
        lastFmPlayback = LastFmPlayback(positionMs: 0)
        state.item = next
        state.position = graph.position()
        state.duration = graph.duration() > 0 ? graph.duration() : next.durationHint
        graph.setNormalizationGain(gain(for: next, nextID: queue.peekNext()))
        preloadNext()
        publishQueue()
        await updateNowPlaying()
    }

    /// Starts an automatic crossfade once the remaining time fits the fade.
    private func maybeCrossfade() async {
        guard settings.crossfadeSeconds > 0, state.status == .playing, let graph, !graph.isCrossfading,
              let current = state.item, let nextID = queue.peekNext(), nextID == preloadedID,
              state.duration >= 2 else { return }
        let remaining = state.duration - renderedPosition
        let fadeLength = min(Double(settings.crossfadeSeconds), state.duration / 2)
        guard remaining > 0.4, remaining <= fadeLength else { return }
        guard let next = (try? library.playbackItem(trackID: nextID)) ?? nil else { return }
        let duration = min(fadeLength, remaining)
        let pending = PlaybackQueue(random: KotlinRandom.Default.shared)
        pending.restore(snapshot: queue.snapshot())
        _ = pending.next()
        guard graph.beginCrossfade(duration: duration, nextGainDB: gain(for: next, nextID: pending.peekNext())) else {
            // The incoming deck could not start; the natural end hard-loads it instead.
            preloadedID = nil
            return
        }
        _ = queue.next()
        preloadedID = nil
        let startedElapsedMs = Self.elapsedMs()
        fade = (current.trackID, Self.wallMs(), startedElapsedMs, Int64(duration * 1000))
        record(tracker?.finish(reason: .completed, wallMs: Self.wallMs(), elapsedMs: Self.elapsedMs()))
        record(tracker?.start(trackId: next.trackID, positionMs: 0, wallMs: Self.wallMs(), elapsedMs: Self.elapsedMs()))
        if settings.blendArtworkDuringCrossfade {
            nextTransitionID += 1
            state.artworkTransition = .init(id: nextTransitionID, from: current.artworkURL, to: next.artworkURL,
                                            startedElapsedMs: startedElapsedMs)
        }
        lastFmPlayback = LastFmPlayback(positionMs: 0)
        state.item = next
        state.position = 0
        state.duration = graph.duration() > 0 ? graph.duration() : next.durationHint
        publishQueue()
        await updateNowPlaying()
    }

    /// Splits the overlap of a finished or interrupted fade between both tracks.
    private func finishFadeTracking() {
        guard let fade else { return }
        let elapsed = min(max(Self.elapsedMs() - fade.startedElapsed, 0), fade.maxMs)
        record(tracker?.splitCrossfadeOverlap(outgoingTrackId: fade.outgoingID, startedAtMs: fade.startedAt, overlapMs: elapsed))
        self.fade = nil
    }

    private func clearArtworkTransition() {
        guard state.artworkTransition != nil else { return }
        state.artworkTransition = nil
    }

    private func gain(for item: PlaybackItem, nextID: String?) -> Double {
        guard settings.normalizationEnabled else { return 0 }
        guard (try? library.hasLoudnessAnalysis()) == true else {
            onNormalizationUnavailable?()
            return 0
        }
        let normalization = NormalizationSettings(
            enabled: true, mode: settings.normalizationMode == .album ? .album : .track,
            targetLufs: Float(settings.normalizationTargetLufs), preventClip: settings.normalizationPreventClip)
        let next = nextID.flatMap { (try? library.playbackItem(trackID: $0)) ?? nil }
        let continuousAlbum = settings.normalizationMode == .album && !item.albumID.isEmpty && item.albumID == next?.albumID
        let album = continuousAlbum ? ((try? library.albumLoudness(albumID: item.albumID)) ?? []) : []
        let analysis = item.loudness.map { TrackAnalysis(loudnessLufs: $0.lufs, truePeak: $0.truePeak) }
        return Double(VolumeNormalizationKt.normalizationGainDb(
            settings: normalization, analysis: analysis,
            albumAnalyses: album.map { TrackAnalysis(loudnessLufs: $0.lufs, truePeak: $0.truePeak) },
            continuousAlbum: continuousAlbum))
    }

    // MARK: Ticker

    private func startTicker() {
        stall.begin(at: Self.elapsedMs())
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.tickInterval)
                guard !Task.isCancelled else { break }
                await self?.tick()
            }
        }
    }

    private func stopTicker() {
        ticker?.cancel()
        ticker = nil
    }

    private func tick() async {
        guard state.status == .playing, let graph else { return }
        // Stall detection and crossfade timing follow the render clock; the
        // published position is what the listener hears on the current route.
        renderedPosition = graph.renderedPosition()
        let position = graph.position()
        switch stall.observe(position: renderedPosition, at: Self.elapsedMs()) {
        case .none: break
        case .restart: return await recoverStalledPlayback(resume: true)
        case .reloadPaused: return await recoverStalledPlayback(resume: false)
        }
        let duration = graph.duration()
        state.position = duration > 0 ? min(position, duration) : position
        if duration > 0 { state.duration = duration }
        let positionMs = Int64(state.position * 1000)
        let durationMs = Int64(state.duration * 1000)
        if state.item != nil {
            record(tracker?.tick(positionMs: positionMs, durationMs: durationMs,
                                 wallMs: Self.wallMs(), elapsedMs: Self.elapsedMs()))
        }
        if fade != nil, !graph.isCrossfading {
            // The outgoing deck retired; it can now host the new successor.
            finishFadeTracking()
            preloadNext()
        }
        if let transition = state.artworkTransition, transition.elapsed >= transition.duration {
            clearArtworkTransition()
        }
        if let lastFm, let lastFmPlayback, let item = state.item {
            await lastFm.reportPlayback(item.lastFmTrack, attempt: lastFmPlayback,
                                        positionMs: positionMs, durationMs: durationMs)
            guard !Task.isCancelled else { return }
        }
        await maybeCrossfade()
        ticks += 1
        // Persist the position now and then, so a terminated app resumes close to it.
        if ticks % 40 == 0 { persist() }
        publish()
    }

    private func currentPosition() -> Double {
        guard loaded, let graph else { return state.position }
        return graph.position()
    }

    // MARK: Native events

    /// The engine reports playing but its position stopped, for example when iOS
    /// stopped audio I/O in the background or a restart after a configuration
    /// change failed. Rebuild the graph at the same position; `resume` plays it
    /// again, otherwise it stays paused for the user to resume.
    private func recoverStalledPlayback(resume shouldResume: Bool) async {
        guard state.status == .playing, state.item != nil else { return }
        Log.playback.notice("Playback stalled; rebuilding the audio engine (resume: \(shouldResume, privacy: .public))")
        // The silence since the last rendered frame is not listening time.
        pauseCurrent(listenedUntil: stall.lastProgressAt)
        let position = state.position
        discardEngine()
        await playCurrent(startPosition: position, startPaused: true, startTracking: false)
        if shouldResume, loaded { await resume() }
    }

    /// Drops every engine, node and decoder; the next load builds a new graph.
    private func discardEngine() {
        stopTicker()
        graph?.close()
        graph = nil
        loaded = false
        preloadedID = nil
        fade = nil
    }

    private func makeGraph() -> AudioEngineGraph? {
        if let graph { return graph }
        do {
            let made = try AudioEngineGraph { [weak self] event in
                Task { await self?.handle(event) }
            }
            made.setCrossfade(Double(settings.crossfadeSeconds))
            made.setEqualizer(gains: settings.equalizerGains, enabled: settings.equalizerEnabled)
            graph = made
            return made
        } catch {
            Log.playback.error("Unable to create the audio engine: \(String(describing: error))")
            return nil
        }
    }

    private func handle(_ event: AudioEngineEvent) async {
        switch event {
        case .ended:
            await trackEnded()
        case .failure(let message):
            fail(state.item?.trackID, message)
        }
    }

    private func handle(_ event: AudioSessionEvent) async {
        switch event {
        case .interruptionBegan:
            guard state.status == .playing else { return }
            pauseCurrent()
            resumeAfterInterruption = true
        case .interruptionEnded(let shouldResume):
            let resume = resumeAfterInterruption && shouldResume
            resumeAfterInterruption = false
            if resume { await self.resume() }
        case .outputLost:
            pause()
        case .mediaServicesReset:
            // Every engine and node is invalid; rebuild and reload at the same position.
            let wasPlaying = state.status == .playing
            let position = currentPosition()
            if wasPlaying { tracker?.suspendForInterruption(elapsedMs: Self.elapsedMs()) }
            discardEngine()
            guard state.item != nil else { return }
            await playCurrent(startPosition: position, startPaused: !wasPlaying, startTracking: false)
        }
    }

    private func handle(_ command: RemoteCommand) async {
        switch command {
        case .play: await resume()
        case .pause: pause()
        case .togglePlayPause: await togglePlayPause()
        case .next: await next()
        case .previous: await previous()
        case .seek(let seconds): seek(to: seconds)
        }
    }

    // MARK: Session restoration

    private func restoreSession() async {
        guard let session = sessionStore.load() else { return }
        let saved = session.snapshot
        let available: Set<String>
        do {
            available = try library.availableTrackIDs(saved.originalTrackIds)
        } catch {
            Log.playback.error("Unable to validate the saved session; clearing it: \(String(describing: error))")
            sessionStore.clear()
            return
        }
        guard !available.isEmpty else {
            sessionStore.clear()
            return
        }
        queue.restore(snapshot: Self.filtered(saved, available: available))
        guard queue.snapshot().currentTrackId != nil else {
            _ = queue.clear()
            sessionStore.clear()
            return
        }
        await playCurrent(startPosition: Double(max(session.positionMs, 0)) / 1000, startPaused: true)
        if !loaded {
            // A stale session must not break every later launch.
            _ = queue.clear()
            state = PlaybackSnapshot()
            sessionStore.clear()
        }
        publishQueue()
    }

    private static func filtered(_ snapshot: PlaybackQueueSnapshot, available: Set<String>) -> PlaybackQueueSnapshot {
        let active = snapshot.activeTrackIds.filter(available.contains)
        let current = snapshot.currentTrackId.flatMap { available.contains($0) ? active.firstIndex(of: $0) : nil }
        return PlaybackQueueSnapshot(
            originalTrackIds: snapshot.originalTrackIds.filter(available.contains),
            activeTrackIds: active,
            currentIndex: Int32(current ?? (active.isEmpty ? -1 : 0)),
            shuffle: snapshot.shuffle,
            repeatMode: snapshot.repeatMode)
    }

    // MARK: Publishing

    private func publishQueue() {
        refillMoodRadioIfNeeded()
        let snapshot = queue.snapshot()
        state.queue = PlaybackSnapshot.Queue(trackIDs: snapshot.activeTrackIds, currentIndex: Int(snapshot.currentIndex),
                                             shuffle: snapshot.shuffle, repeatMode: PlayerRepeatMode(snapshot.repeatMode))
        if snapshot.activeTrackIds.isEmpty, state.status != .idle, !loaded {
            state = PlaybackSnapshot()
            Task { await controls.clear() }
        }
        publish()
        persist()
    }

    private func updateNowPlaying() async {
        guard let item = state.item else {
            await controls.clear()
            return
        }
        let info = NowPlayingInfo(
            trackID: item.trackID, title: item.title, artist: item.artist, album: item.album, artworkURL: item.artworkURL,
            duration: state.duration, position: currentPosition(), playing: state.status == .playing,
            queueIndex: max(state.queue.currentIndex, 0), queueCount: state.queue.trackIDs.count)
        await controls.update(info)
    }

    private func record(_ writes: [any ListeningWrite]?) {
        guard let writes else { return }
        for write in writes {
            do {
                try library.recordListening(write)
                if write is ListeningWriteSession || write is ListeningWriteQualifiedPlay || write is ListeningWriteAttemptFinished {
                    listeningRevision += 1
                }
            } catch {
                Log.playback.error("Unable to record listening: \(String(describing: error))")
            }
        }
    }

    private static func wallMs() -> Int64 { Int64((Date().timeIntervalSince1970 * 1000).rounded()) }

    /// Monotonic milliseconds that keep counting while the device sleeps.
    fileprivate static func elapsedMs() -> Int64 { Int64(clock_gettime_nsec_np(CLOCK_MONOTONIC) / 1_000_000) }
}

/// The resumable queue and position. It never leaves the device.
struct PlaybackSessionStore: @unchecked Sendable {
    struct Session: Codable {
        var originalTrackIDs: [String]
        var activeTrackIDs: [String]
        var currentIndex: Int
        var shuffle: Bool
        var repeatMode: PlayerRepeatMode
        var positionMs: Int64

        init(snapshot: PlaybackQueueSnapshot, positionMs: Int64) {
            originalTrackIDs = snapshot.originalTrackIds
            activeTrackIDs = snapshot.activeTrackIds
            currentIndex = Int(snapshot.currentIndex)
            shuffle = snapshot.shuffle
            repeatMode = PlayerRepeatMode(snapshot.repeatMode)
            self.positionMs = positionMs
        }

        var snapshot: PlaybackQueueSnapshot {
            PlaybackQueueSnapshot(originalTrackIds: originalTrackIDs, activeTrackIds: activeTrackIDs,
                                  currentIndex: Int32(currentIndex), shuffle: shuffle, repeatMode: repeatMode.kotlin)
        }
    }

    static let key = "playback.session"
    // UserDefaults is thread-safe; it is not annotated Sendable in this SDK.
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func load() -> Session? {
        guard let data = defaults.data(forKey: Self.key) else { return nil }
        do {
            return try JSONDecoder().decode(Session.self, from: data)
        } catch {
            Log.playback.error("Discarding an unreadable playback session: \(String(describing: error))")
            clear()
            return nil
        }
    }

    func save(_ session: Session) {
        guard let data = try? JSONEncoder().encode(session) else { return }
        defaults.set(data, forKey: Self.key)
    }

    func clear() {
        defaults.removeObject(forKey: Self.key)
    }
}
