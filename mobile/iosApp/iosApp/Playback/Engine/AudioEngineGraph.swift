import AVFoundation
import OSLog

enum AudioEngineError: Error {
    case unavailable
}

enum AudioEngineEvent: Sendable {
    /// The active deck rendered the last frame of a track.
    case ended
    case failure(String)
}

/// The app's single audio graph, ported from the macOS player:
///
///     deck A source ─┐
///     deck B source ─┴→ bus mixer → 10-band EQ → main mixer → output
///
/// SFBAudioEngine decoders feed each deck's ring on a decode thread and an
/// `AVAudioSourceNode` renders it. Two decks overlap for crossfades; with
/// crossfade off the active deck decodes its successor into the same ring, so
/// tracks join without a gap. Decks apply per-track normalization and the
/// equal-power ramp in their render callbacks, so the bus mixer is a plain sum.
///
/// Thread model: every mutable property below is confined to `queue`; public
/// methods hop onto it synchronously. Decks own their decode threads; render
/// callbacks only touch deck atomics. The audio session belongs to the caller.
nonisolated final class AudioEngineGraph: @unchecked Sendable {
    static let eqFrequencies: [Float] = [32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]

    private let queue = DispatchQueue(label: "me.misa198.airmedy.audio.control", qos: .userInitiated)
    private let onEvent: @Sendable (AudioEngineEvent) -> Void
    private let engine = AVAudioEngine()
    private let bus = AVAudioMixerNode()
    private let equalizer = AVAudioUnitEQ(numberOfBands: 10)
    private let decks: [AudioDeck]
    private var masterFormat: AVAudioFormat
    private var activeIndex = 0
    private var isPlaying = false
    private var pausePosition = 0.0
    private var crossfadeDuration = 0.0
    private var preloaded = false
    private var fading = false
    private var outgoingIndex: Int?
    private var outgoingRamp: CrossfadeRamp?
    private var incomingRamp: CrossfadeRamp?
    private var rampGeneration: UInt64 = 0
    private var pumpTimer: DispatchSourceTimer?
    private var configurationObserver: NSObjectProtocol?
    private var routeObserver: NSObjectProtocol?
    private var closed = false
    private let measureOutputLatency: @Sendable () -> TimeInterval
    /// Seconds audible output trails the render clock on the current route; 0 on
    /// the built-in speaker and wired outputs. See `OutputLatency`.
    private var outputLatency: TimeInterval = 0

    init(outputLatency: @escaping @Sendable () -> TimeInterval = { OutputLatency.current() },
         onEvent: @escaping @Sendable (AudioEngineEvent) -> Void) throws {
        self.onEvent = onEvent
        measureOutputLatency = outputLatency
        guard let format = Self.masterFormat(engine: engine) else { throw AudioEngineError.unavailable }
        masterFormat = format
        for (index, band) in equalizer.bands.enumerated() {
            band.filterType = .parametric
            band.frequency = Self.eqFrequencies[index]
            band.gain = 0
            band.bandwidth = 1
            band.bypass = true
        }
        equalizer.bypass = false
        engine.attach(bus)
        engine.attach(equalizer)
        let engine = self.engine
        let bus = self.bus
        decks = try (0..<2).map { try AudioDeck(engine: engine, mixer: bus, bus: AVAudioNodeBus($0), format: format) }
        try connectMasterChain()
        decks.forEach { $0.startDecoding() }
        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            queue.async { self.configurationChanged() }
        }
        // AirPlay and Bluetooth can take over without changing the hardware format.
        routeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: nil, queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            queue.async { self.refreshOutputLatency() }
        }
    }

    deinit {
        if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver) }
        if let routeObserver { NotificationCenter.default.removeObserver(routeObserver) }
    }

    private static func masterFormat(engine: AVAudioEngine) -> AVAudioFormat? {
        let rate = engine.outputNode.outputFormat(forBus: 0).sampleRate
        return AVAudioFormat(standardFormatWithSampleRate: rate > 0 ? rate : 48_000, channels: 2)
    }

    private func connectMasterChain() throws {
        try engine.connectChecked(bus, to: equalizer, format: masterFormat)
        try engine.connectChecked(equalizer, to: engine.mainMixerNode, format: masterFormat)
    }

    private var active: AudioDeck { decks[activeIndex] }
    private var idle: AudioDeck { decks[activeIndex ^ 1] }

    // MARK: Transport

    var playing: Bool { queue.sync { isPlaying } }

    func play() -> Bool {
        queue.sync {
            guard !closed, active.hasContent, startEngine() else { return false }
            active.isRunning = true
            if fading, let outgoingIndex { decks[outgoingIndex].isRunning = true }
            isPlaying = true
            return true
        }
    }

    func pause() {
        queue.sync {
            pausePosition = currentPosition()
            let rewind = isPlaying && !fading && outputLatency > 0
            decks.forEach { $0.isRunning = false }
            isPlaying = false
            // A wireless route still buffers the frames rendered after the audible
            // one; pausing drops them. Restart from what was heard so resuming
            // does not skip that audio.
            if rewind { active.seek(pausePosition) }
            idleIfSilent()
        }
    }

    func stop() {
        queue.sync {
            completeFade()
            active.reset()
            idle.reset()
            preloaded = false
            isPlaying = false
            pausePosition = 0
            idleIfSilent()
        }
    }

    func load(path: String) -> Bool {
        queue.sync {
            isPlaying = false
            pausePosition = 0
            // A hard load supersedes any fade and pre-loaded next track.
            completeFade()
            idle.reset()
            preloaded = false
            active.reset()
            idleIfSilent()
            do {
                try active.load(path: path)
                return true
            } catch {
                Log.playback.error("Load failed: \(error.localizedDescription)")
                return false
            }
        }
    }

    func enqueueNext(path: String) -> Bool {
        queue.sync {
            do {
                if crossfadeDuration <= 0 {
                    // Gapless: the active deck decodes the successor into the same ring.
                    try active.enqueue(path: path)
                    return true
                }
                // Crossfade: pre-load the idle deck, stopped until the fade starts.
                completeFade()
                idle.reset()
                preloaded = false
                try idle.load(path: path)
                preloaded = true
                return true
            } catch {
                Log.playback.error("Enqueue failed: \(error.localizedDescription)")
                return false
            }
        }
    }

    func clearEnqueued() {
        queue.sync {
            active.clearQueue()
            // While fading the idle deck is the outgoing one; there is no pre-loaded track then.
            if !fading { idle.reset() }
            preloaded = false
        }
    }

    func seek(_ seconds: Double) {
        queue.sync {
            completeFade()
            pausePosition = seconds
            active.seek(seconds)
        }
    }

    /// Position the listener hears: the render clock minus the route's output
    /// latency. Identical to `renderedPosition()` on built-in and wired outputs.
    func position() -> Double { queue.sync { currentPosition() } }

    /// Position of the last rendered frame. Crossfade timing and stall detection
    /// follow the render clock, which output buffering does not delay.
    func renderedPosition() -> Double { queue.sync { currentPosition(delay: 0) } }

    /// Length of the audible track in seconds; 0 when unknown.
    func duration() -> Double { queue.sync { active.duration() ?? 0 } }

    var isCrossfading: Bool { queue.sync { fading } }

    private func currentPosition() -> Double { currentPosition(delay: outputLatency) }

    private func currentPosition(delay: TimeInterval) -> Double {
        guard isPlaying else { return pausePosition }
        guard delay > 0 else {
            let position = active.position() ?? 0
            return position > 0 ? position : pausePosition
        }
        // A delayed position holds at a segment's start (0 after a track change),
        // which is not a reason to fall back to a stale pause position.
        return active.position(delay: delay) ?? pausePosition
    }

    private func refreshOutputLatency() {
        guard !closed else { return }
        let latency = measureOutputLatency()
        guard latency != outputLatency else { return }
        Log.playback.notice("Output latency compensation: \(latency, privacy: .public) s")
        outputLatency = latency
    }

    // MARK: Crossfade

    func setCrossfade(_ seconds: Double) {
        queue.sync { crossfadeDuration = seconds }
    }

    func beginCrossfade(duration: Double, nextGainDB: Double) -> Bool {
        queue.sync {
            completeFade()
            guard preloaded, startEngine() else { return false }
            let from = active
            let to = idle
            // Normalization is per source: the incoming deck carries its own track's gain.
            to.normalizationDB = nextGainDB
            let fadeIn = nextRamp(.fadeIn, duration: duration, sampleRate: to.format.sampleRate)
            let fadeOut = nextRamp(.fadeOut, duration: duration, sampleRate: from.format.sampleRate)
            to.render.start(fadeIn)
            from.render.start(fadeOut)
            to.isRunning = true
            // Swap at fade start so position, status and gain target the incoming deck.
            outgoingIndex = activeIndex
            outgoingRamp = fadeOut
            incomingRamp = fadeIn
            activeIndex ^= 1
            preloaded = false
            fading = true
            isPlaying = true
            pausePosition = 0
            return true
        }
    }

    func finishCrossfade() {
        queue.sync { completeFade() }
    }

    /// Crossfade-mode fallback when a natural track end raced past the fade window:
    /// start the pre-loaded deck at full level. Succeeds without action when
    /// crossfade is off, because the active deck already continued gaplessly.
    func startPreloaded(nextGainDB: Double) -> Bool {
        queue.sync {
            guard crossfadeDuration > 0 else { return true }
            completeFade()
            guard preloaded, startEngine() else { return false }
            let from = active
            let to = idle
            to.normalizationDB = nextGainDB
            to.render.start(nextRamp(.steady, duration: 0, sampleRate: to.format.sampleRate))
            to.isRunning = true
            from.reset()
            activeIndex ^= 1
            preloaded = false
            isPlaying = true
            pausePosition = 0
            return true
        }
    }

    func setNormalizationGain(_ db: Double) {
        queue.sync { active.normalizationDB = db }
    }

    private func nextRamp(_ kind: CrossfadeRamp.Kind, duration: Double, sampleRate: Double) -> CrossfadeRamp {
        rampGeneration = (rampGeneration + 1) & 0xFFFF
        return CrossfadeRamp(generation: rampGeneration, kind: kind, length: Int(max(duration, 0) * sampleRate))
    }

    /// Force-completes a running fade: outgoing deck reset, incoming at full level.
    private func completeFade() {
        guard fading else { return }
        if let outgoingIndex { decks[outgoingIndex].reset() }
        outgoingIndex = nil
        outgoingRamp = nil
        incomingRamp = nil
        active.render.start(nextRamp(.steady, duration: 0, sampleRate: active.format.sampleRate))
        fading = false
    }

    // MARK: Equalizer

    /// Applies the 10 band gains in dB. Disabled bands are bypassed individually,
    /// which leaves the signal bit-transparent.
    func setEqualizer(gains: [Double], enabled: Bool) {
        queue.sync {
            for (index, band) in equalizer.bands.enumerated() {
                band.gain = Float(gains.indices.contains(index) ? gains[index] : 0)
                band.bypass = !enabled
            }
        }
    }

    // MARK: Engine lifetime

    private func startEngine() -> Bool {
        if !engine.isRunning {
            do {
                try engine.start()
            } catch {
                Log.playback.error("Engine start failed: \(error.localizedDescription)")
                return false
            }
        }
        refreshOutputLatency()
        if pumpTimer == nil {
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + .milliseconds(20), repeating: .milliseconds(20), leeway: .milliseconds(5))
            timer.setEventHandler { [weak self] in self?.pump() }
            timer.resume()
            pumpTimer = timer
        }
        return true
    }

    /// Pauses the engine when no deck renders, so a paused player draws no power.
    private func idleIfSilent() {
        guard !decks.contains(where: \.isRunning) else { return }
        pumpTimer?.cancel()
        pumpTimer = nil
        if engine.isRunning { engine.pause() }
    }

    /// Turns deck observations into app events and fade completion. Runs on `queue`.
    private func pump() {
        var outgoingDrained = false
        for (index, deck) in decks.enumerated() {
            let events = deck.takeEvents()
            let isActive = index == activeIndex
            if isActive, let failure = events.failure {
                deck.isRunning = false
                isPlaying = false
                onEvent(.failure(failure))
            }
            if events.awaitingFormatChange {
                do {
                    try deck.startWaitingSuccessor()
                } catch {
                    Log.playback.error("Deck format change failed: \(error.localizedDescription)")
                    deck.isRunning = false
                    if isActive {
                        isPlaying = false
                        onEvent(.failure(error.localizedDescription))
                    }
                }
            } else if events.drained {
                deck.isRunning = false
                if index == outgoingIndex { outgoingDrained = true }
                if isActive && !events.ended.isEmpty {
                    isPlaying = false
                    pausePosition = 0
                }
            }
            // During a fade the outgoing deck drains; only the active deck's end is a track end.
            if isActive && !fading { events.ended.forEach { _ in onEvent(.ended) } }
        }
        // A drained outgoing deck stops rendering, so its ramp clock stops too.
        if fading, let outgoingIndex {
            let rampDone = outgoingRamp.map { decks[outgoingIndex].render.hasFinished($0) } ?? true
            let incomingDone = incomingRamp.map { active.render.hasFinished($0) } ?? false
            if rampDone || incomingDone || outgoingDrained { completeFade() }
        }
        idleIfSilent()
    }

    /// The engine stops itself when the route or hardware format changes, for
    /// example when AirPlay or Bluetooth takes over. Rebuild the master chain for
    /// the new rate and resume rendering if a deck was running.
    private func configurationChanged() {
        guard !closed else { return }
        refreshOutputLatency()
        if let format = Self.masterFormat(engine: engine), format.sampleRate != masterFormat.sampleRate {
            masterFormat = format
            do {
                try connectMasterChain()
            } catch {
                Log.playback.error("Master chain reconnect failed: \(error.localizedDescription)")
            }
        }
        if decks.contains(where: \.isRunning) { _ = startEngine() }
    }

    func close() {
        let decks = queue.sync { () -> [AudioDeck] in
            closed = true
            pumpTimer?.cancel()
            pumpTimer = nil
            return self.decks
        }
        // Joining decode threads outside the queue keeps a decode chunk from blocking it.
        decks.forEach { $0.stopDecoding() }
        queue.sync {
            decks.forEach { $0.reset() }
            engine.stop()
            if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver) }
            configurationObserver = nil
            if let routeObserver { NotificationCenter.default.removeObserver(routeObserver) }
            routeObserver = nil
        }
    }
}

extension Log {
    static let playback = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Airmedy", category: "Playback")
}
