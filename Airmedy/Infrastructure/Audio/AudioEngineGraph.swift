import AVFoundation
import CoreAudio

nonisolated enum AudioEngineEvent: Sendable {
    /// The active deck rendered the last frame of a track.
    case ended
    case failure(String)
}

/// The app's single audio graph:
///
///     deck A source ─┐
///     deck B source ─┴→ bus mixer → EQ → stereo widener → master mixer (meter tap)
///                       → main mixer (user volume) → output
///
/// Two decks overlap for crossfades; everything after the bus mixer processes the
/// mixed signal. Decks apply per-track normalization and the equal-power ramp in
/// their render callbacks, so the bus mixer is a plain sum.
///
/// Thread model: every mutable property below is confined to `queue`; public
/// methods hop onto it synchronously. Decks own their decode threads; render
/// callbacks only touch deck atomics.
nonisolated final class AudioEngineGraph: @unchecked Sendable {
    enum Mode {
        case realtime
        /// Manual offline rendering in `format`, driven by `renderOffline(frames:)` (tests).
        case offline(AVAudioFormat)
    }

    static let eqFrequencies: [Float] = [32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
    /// Per-process HAL IO cycle. Devices default to ~512 frames (≈10 ms), a
    /// low-latency budget that busy UI frames (window animations, Metal, table
    /// rebuilds) can overrun, dropping a cycle. Playback needs no low latency, so
    /// ≈43 ms cycles give the render thread headroom at the cost of control lag.
    /// Nodes size their per-cycle limit when the engine allocates, so the size
    /// is set before `prepare()`/`start()`; a node allocated for a smaller cycle
    /// fails with -10874 and renders silence.
    static let preferredIOFrames: UInt32 = 2048
    private let log: AppLog

    let meter = OutputMeter()
    let supportsStereoWidth: Bool
    private let queue = DispatchQueue(label: "com.airmedy.audio.control", qos: .userInitiated)
    private let mode: Mode
    private let onEvent: @Sendable (AudioEngineEvent) -> Void
    private let engine = AVAudioEngine()
    private let bus = AVAudioMixerNode()
    private let equalizer = AVAudioUnitEQ(numberOfBands: 10)
    private let widener: AVAudioUnitEffect?
    private let widthControl: StereoWidthControl?
    private let master = AVAudioMixerNode()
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
    private var metering = false
    private var pumpTimer: DispatchSourceTimer?
    private var configurationObserver: NSObjectProtocol?
    private var closed = false

    static func make(mode: Mode = .realtime, log: AppLog = AppLog("audio"),
                     onEvent: @escaping @Sendable (AudioEngineEvent) -> Void) async throws -> AudioEngineGraph {
        let widener = await StereoWidenerUnit.makeNode()
        return try AudioEngineGraph(mode: mode, widener: widener, log: log, onEvent: onEvent)
    }

    private init(mode: Mode, widener: (node: AVAudioUnitEffect, control: StereoWidthControl)?,
                 log: AppLog, onEvent: @escaping @Sendable (AudioEngineEvent) -> Void) throws {
        self.mode = mode
        self.log = log
        self.onEvent = onEvent
        self.widener = widener?.node
        widthControl = widener?.control
        supportsStereoWidth = widener != nil
        if case .offline(let format) = mode {
            try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4096)
        }
        guard let format = Self.masterFormat(engine: engine, mode: mode) else { throw PlaybackError.audioUnavailable }
        masterFormat = format

        for (index, band) in equalizer.bands.enumerated() {
            band.filterType = .parametric
            band.frequency = Self.eqFrequencies[index]
            band.gain = 0
            band.bandwidth = 1
            band.bypass = false
        }
        equalizer.bypass = false
        // AUv3 units default to 512 frames per cycle; cover `preferredIOFrames`.
        if let node = widener?.node {
            if #available(macOS 27.0, *) {
                node.withAUAudioUnit { $0.maximumFramesToRender = 4096 }
            } else {
                node.auAudioUnit.maximumFramesToRender = 4096
            }
        }
        engine.attach(bus)
        engine.attach(equalizer)
        if let node = widener?.node { engine.attach(node) }
        engine.attach(master)
        let engine = self.engine
        let bus = self.bus
        decks = try (0..<2).map { try AudioDeck(engine: engine, mixer: bus, bus: AVAudioNodeBus($0), format: format) }
        try connectMasterChain()
        _ = applyIOBufferSize()
        // Let start() prepare after restored volume is set; an allocated mixer
        // otherwise ramps from unity on its first render, causing a loud burst.

        if case .realtime = mode {
            decks.forEach { $0.startDecoding() }
            configurationObserver = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
            ) { [weak self] _ in
                guard let self else { return }
                queue.async { self.configurationChanged() }
            }
        }
    }

    deinit {
        if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver) }
    }

    private static func masterFormat(engine: AVAudioEngine, mode: Mode) -> AVAudioFormat? {
        switch mode {
        case .offline(let format):
            return AVAudioFormat(standardFormatWithSampleRate: format.sampleRate, channels: 2)
        case .realtime:
            let rate = engine.outputNode.outputFormat(forBus: 0).sampleRate
            return AVAudioFormat(standardFormatWithSampleRate: rate > 0 ? rate : 48_000, channels: 2)
        }
    }

    private func connectMasterChain() throws {
        try engine.connectChecked(bus, to: equalizer, format: masterFormat)
        if let widener {
            try engine.connectChecked(equalizer, to: widener, format: masterFormat)
            try engine.connectChecked(widener, to: master, format: masterFormat)
        } else {
            try engine.connectChecked(equalizer, to: master, format: masterFormat)
        }
        try engine.connectChecked(master, to: engine.mainMixerNode, format: masterFormat)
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
            decks.forEach { $0.isRunning = false }
            isPlaying = false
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
            // A hard load supersedes any fade and pre-loaded next track, and must
            // drop the current decoder too (metadata writes may replace the file).
            completeFade()
            idle.reset()
            preloaded = false
            active.reset()
            idleIfSilent()
            do {
                try active.load(path: path)
                return true
            } catch {
                log.error("Load failed", detail: error.localizedDescription)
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
                log.error("Enqueue failed", detail: error.localizedDescription)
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
            pausePosition = seconds
            active.seek(seconds)
        }
    }

    func position() -> Double { queue.sync { currentPosition() } }

    private func currentPosition() -> Double {
        guard isPlaying else { return pausePosition }
        let position = active.position() ?? 0
        return position > 0 ? position : pausePosition
    }

    func setVolume(_ volume: Float) {
        queue.sync { engine.mainMixerNode.outputVolume = volume }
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
    func startPreloaded() -> Bool {
        queue.sync {
            guard crossfadeDuration > 0 else { return true }
            completeFade()
            guard preloaded, startEngine() else { return false }
            let from = active
            let to = idle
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

    func setPreloadedGain(_ db: Double) {
        queue.sync { idle.normalizationDB = db }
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

    // MARK: Master processing

    func setEQBand(index: Int, frequency: Double, gain: Double, bandwidth: Double) {
        queue.sync {
            guard equalizer.bands.indices.contains(index) else { return }
            let band = equalizer.bands[index]
            band.frequency = Float(frequency)
            band.gain = Float(gain)
            band.bandwidth = Float(bandwidth)
        }
    }

    /// Bypasses bands individually: unit-level bypass would also drop the preamp.
    func setEQEnabled(_ enabled: Bool) {
        queue.sync { equalizer.bands.forEach { $0.bypass = !enabled } }
    }

    func setEQPreamp(_ db: Double) {
        queue.sync { equalizer.globalGain = Float(db) }
    }

    func setStereoWidth(percent: Double) {
        queue.sync { widthControl?.width = Float(percent / 100) }
    }

    func setMetering(_ enabled: Bool) {
        queue.sync {
            guard enabled != metering, !closed else { return }
            metering = enabled
            if enabled {
                let meter = meter
                do {
                    if #available(macOS 27.0, *) {
                        try master.installAudioTap(onBus: 0, bufferSize: 4096, format: nil) { buffer, _ in meter.append(buffer) }
                    } else {
                        master.installTap(onBus: 0, bufferSize: 4096, format: nil) { buffer, _ in meter.append(buffer) }
                    }
                } catch {
                    log.error("Metering tap failed", detail: error.localizedDescription)
                    metering = false
                    return
                }
            } else {
                master.removeTap(onBus: 0)
            }
            meter.setEnabled(enabled)
        }
    }

    // MARK: Engine lifetime

    private func startEngine() -> Bool {
        if !engine.isRunning {
            // A device switch resets the size; reallocate nodes for the new cycle.
            if applyIOBufferSize() { engine.stop() }
            do {
                try engine.start()
            } catch {
                log.error("Engine start failed", detail: error.localizedDescription)
                return false
            }
        }
        if case .realtime = mode, pumpTimer == nil {
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + .milliseconds(20), repeating: .milliseconds(20), leeway: .milliseconds(5))
            timer.setEventHandler { [weak self] in self?.pump() }
            timer.resume()
            pumpTimer = timer
        }
        return true
    }

    /// Requests `preferredIOFrames` from the current output device for this
    /// process only. Returns true when the size changed. Call only while stopped.
    private func applyIOBufferSize() -> Bool {
        guard case .realtime = mode else { return false }
        if #available(macOS 27.0, *) {
            return engine.outputNode.withAudioUnit { unit in
                guard let unit else { return false }
                return applyIOBufferSize(unit: unit)
            }
        }
        guard let unit = engine.outputNode.audioUnit else { return false }
        return applyIOBufferSize(unit: unit)
    }

    private func applyIOBufferSize(unit: AudioUnit) -> Bool {
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioUnitGetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                   &device, &size) == noErr, device != 0 else { return false }
        var range = AudioValueRange()
        size = UInt32(MemoryLayout<AudioValueRange>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyBufferFrameSizeRange,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &range) == noErr else { return false }
        var frames = Self.ioFrames(preferred: Self.preferredIOFrames, range: range)
        address.mSelector = kAudioDevicePropertyBufferFrameSize
        var current: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        if AudioObjectGetPropertyData(device, &address, 0, nil, &size, &current) == noErr, current == frames {
            return false
        }
        let status = AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &frames)
        guard status == noErr else {
            log.error("IO buffer size \(frames) rejected: \(status)")
            return false
        }
        return true
    }

    static func ioFrames(preferred: UInt32, range: AudioValueRange) -> UInt32 {
        guard range.mMaximum >= range.mMinimum, range.mMaximum > 0 else { return preferred }
        return UInt32(min(max(Double(preferred), range.mMinimum), range.mMaximum))
    }

    /// Pauses the device when no deck renders, saving power; offline graphs stay started.
    private func idleIfSilent() {
        guard !decks.contains(where: \.isRunning) else { return }
        pumpTimer?.cancel()
        pumpTimer = nil
        if case .realtime = mode, engine.isRunning { engine.pause() }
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
                    log.error("Deck format change failed", detail: error.localizedDescription)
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

    private func configurationChanged() {
        guard !closed, case .realtime = mode else { return }
        if let format = Self.masterFormat(engine: engine, mode: mode), format.sampleRate != masterFormat.sampleRate {
            masterFormat = format
            do {
                try connectMasterChain()
            } catch {
                log.error("Master chain reconnect failed", detail: error.localizedDescription)
            }
        }
        // The engine stops itself on a configuration change (device switch, sleep).
        if decks.contains(where: \.isRunning) { _ = startEngine() }
    }

    func close() {
        let decks = queue.sync { () -> [AudioDeck] in
            closed = true
            pumpTimer?.cancel()
            pumpTimer = nil
            if metering { master.removeTap(onBus: 0) }
            metering = false
            meter.setEnabled(false)
            return self.decks
        }
        // Joining decode threads outside the queue keeps a decode chunk from blocking it.
        decks.forEach { $0.stopDecoding() }
        queue.sync {
            decks.forEach { $0.reset() }
            engine.stop()
            if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver) }
            configurationObserver = nil
        }
    }

    // MARK: Offline rendering (tests)

    /// Decodes ahead on the caller, renders `frames` and processes deck events,
    /// making playback deterministic without an output device.
    func renderOffline(frames: AVAudioFrameCount) throws -> AVAudioPCMBuffer {
        try queue.sync {
            guard case .offline = mode else { throw PlaybackError.audioUnavailable }
            if !engine.isRunning { try engine.start() }
            decks.forEach { $0.fillToCapacity() }
            guard let buffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: frames) else {
                throw PlaybackError.audioUnavailable
            }
            let status = try engine.renderOffline(frames, to: buffer)
            guard status == .success else { throw PlaybackError.audioUnavailable }
            pump()
            return buffer
        }
    }
}
