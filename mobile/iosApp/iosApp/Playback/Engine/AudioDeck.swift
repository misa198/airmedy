import AVFoundation
import AudioToolbox
import SFBAudioEngine
import Synchronization

/// The render-thread half of a deck: pulls frames from the ring and applies the
/// per-track normalization gain and the crossfade ramp. Control code publishes
/// through atomics only; the private ramp/clock fields are touched solely by the
/// render callback, which never allocates, locks or retains.
nonisolated final class DeckRenderState: @unchecked Sendable {
    let ring: PCMRingBuffer
    private let running = Atomic<Bool>(false)
    private let gainBits = Atomic<UInt32>(Float(1).bitPattern)
    private let command = Atomic<UInt64>(CrossfadeRamp(generation: 0, kind: .steady, length: 0).packed)
    private let finished = Atomic<UInt64>(CrossfadeRamp(generation: 0, kind: .steady, length: 0).packed)
    // Render thread only.
    private var ramp = CrossfadeRamp(generation: 0, kind: .steady, length: 0)
    private var rampStart = 0
    private var clock = 0

    init(ring: PCMRingBuffer) { self.ring = ring }

    var isRunning: Bool {
        get { running.load(ordering: .acquiring) }
        set { running.store(newValue, ordering: .releasing) }
    }

    /// Linear per-track gain (normalization); may exceed 1.
    var gain: Float {
        get { Float(bitPattern: gainBits.load(ordering: .relaxed)) }
        set { gainBits.store(newValue.bitPattern, ordering: .relaxed) }
    }

    /// Starts `ramp` on the next render cycle in which the deck runs.
    func start(_ ramp: CrossfadeRamp) { command.store(ramp.packed, ordering: .releasing) }

    /// True once the render thread has played `ramp` to its end.
    func hasFinished(_ ramp: CrossfadeRamp) -> Bool { finished.load(ordering: .acquiring) == ramp.packed }

    func render(frames: Int, output: UnsafeMutableAudioBufferListPointer, isSilence: UnsafeMutablePointer<ObjCBool>) {
        guard isRunning else {
            Self.zero(output, from: 0, frames: frames)
            isSilence.pointee = true
            return
        }
        let packed = command.load(ordering: .acquiring)
        if packed != ramp.packed {
            ramp = CrossfadeRamp(packed: packed)
            rampStart = clock
        }
        let copied = ring.read(into: output, frames: frames)
        Self.zero(output, from: copied, frames: frames)
        if copied == 0 { isSilence.pointee = true }

        let gain = self.gain
        if ramp.kind == .steady {
            if gain != 1 {
                for buffer in output {
                    guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
                    for index in 0..<copied { data[index] *= gain }
                }
            }
        } else {
            let elapsed = clock - rampStart
            for index in 0..<copied {
                let frameGain = gain * ramp.gain(elapsed: elapsed + index)
                for buffer in output {
                    buffer.mData?.assumingMemoryBound(to: Float.self)[index] *= frameGain
                }
            }
        }
        clock += frames
        if ramp.isFinished(elapsed: clock - rampStart) { finished.store(ramp.packed, ordering: .releasing) }
    }

    private static func zero(_ output: UnsafeMutableAudioBufferListPointer, from start: Int, frames: Int) {
        guard start < frames else { return }
        for buffer in output {
            buffer.mData?.assumingMemoryBound(to: Float.self).advanced(by: start).update(repeating: 0, count: frames - start)
        }
    }
}

/// Snapshot of what a deck observed since the last poll.
nonisolated struct DeckEvents {
    var ended: [Int] = []
    var failure: String?
    /// Nothing left to play: every written frame rendered and no decoder pending.
    var drained = false
    /// A gapless successor with a different format waits for its own source node.
    var awaitingFormatChange = false
}

/// One playback deck: decoders feeding a ring on a background thread, and an
/// `AVAudioSourceNode` rendering that ring into the shared bus mixer.
///
/// Thread model: node/format management runs only on the graph's control queue;
/// decoder state (`source`) is shared with the decode thread under a mutex and the
/// holder of that mutex is the ring's single producer; the render callback is the
/// ring's single consumer.
nonisolated final class AudioDeck: @unchecked Sendable {
    static let chunkFrames: AVAudioFrameCount = 4096
    static let ringFrames = 1 << 17
    static let maxChannels = 8
    private static let prefillFrames = 4 * Int(chunkFrames)

    struct Entry {
        let token: Int
        let decoder: any PCMDecoding
        let format: AVAudioFormat
        let input: AVAudioPCMBuffer
        let converter: AVAudioConverter?
        let output: AVAudioPCMBuffer?

        var sampleRate: Double { format.sampleRate }
        func matches(_ other: AVAudioFormat) -> Bool {
            format.sampleRate == other.sampleRate && format.channelCount == other.channelCount
        }
    }

    private struct Source {
        var format: AVAudioFormat
        /// Decoder currently writing into the ring.
        var current: Entry?
        /// Gapless successors, decoded into the same ring when formats match.
        var queue: [Entry] = []
        /// A successor whose format needs a new source node once the ring drains.
        var waiting: Entry?
        /// Every entry still referenced by the timeline, for seeking the audible track.
        var entries: [Int: Entry] = [:]
        var timeline = DeckTimeline()
        var pendingEnded: [Int] = []
        var failure: String?
        var nextToken = 1
    }

    enum FillResult { case progress, full, idle }

    let render: DeckRenderState
    private let source: Mutex<Source>
    private unowned let engine: AVAudioEngine
    private unowned let mixer: AVAudioMixerNode
    private let bus: AVAudioNodeBus
    // Control queue only.
    private(set) var node: AVAudioSourceNode
    private(set) var format: AVAudioFormat
    private var decodeThread: Thread?
    private let wake = DispatchSemaphore(value: 0)
    private let exited = DispatchSemaphore(value: 0)
    private let cancelled = Atomic<Bool>(false)

    init(engine: AVAudioEngine, mixer: AVAudioMixerNode, bus: AVAudioNodeBus, format: AVAudioFormat) throws {
        self.engine = engine
        self.mixer = mixer
        self.bus = bus
        self.format = format
        render = DeckRenderState(ring: PCMRingBuffer(capacity: Self.ringFrames, maxChannels: Self.maxChannels))
        source = Mutex(Source(format: format))
        node = Self.makeNode(format: format, render: render)
        engine.attach(node)
        try engine.connectChecked(node, to: mixer, fromBus: 0, toBus: bus, format: format)
    }

    // MARK: Decode thread

    func startDecoding() {
        guard decodeThread == nil else { return }
        let thread = Thread { [self] in
            while !cancelled.load(ordering: .acquiring) {
                while !cancelled.load(ordering: .acquiring), fill() == .progress {}
                _ = wake.wait(timeout: .now() + .milliseconds(10))
            }
            exited.signal()
        }
        thread.name = "com.airmedy.audio.decode.\(bus)"
        thread.qualityOfService = .userInteractive
        decodeThread = thread
        thread.start()
    }

    func stopDecoding() {
        guard decodeThread != nil else { return }
        cancelled.store(true, ordering: .releasing)
        wake.signal()
        exited.wait()
        decodeThread = nil
    }

    /// Decodes one chunk into the ring when there is room. Called by the decode
    /// thread, and synchronously for prefill and offline rendering.
    func fill() -> FillResult {
        let ring = render.ring
        return source.withLock { state in
            guard let entry = state.current else { return .idle }
            guard ring.freeFrames >= Int(Self.chunkFrames) else { return .full }
            do {
                try entry.decoder.decode(into: entry.input, length: Self.chunkFrames)
            } catch {
                state.failure = error.localizedDescription
                state.timeline.finish(at: ring.writeIndex, failed: true)
                state.current = nil
                return .idle
            }
            let frames = Int(entry.input.frameLength)
            guard frames > 0 else {
                state.timeline.finish(at: ring.writeIndex)
                state.current = nil
                Self.advance(&state, ring: ring)
                return .progress
            }
            var pcm = entry.input
            if let converter = entry.converter, let output = entry.output {
                do {
                    try converter.convert(to: output, from: entry.input)
                    pcm = output
                } catch {
                    state.failure = error.localizedDescription
                    state.timeline.finish(at: ring.writeIndex, failed: true)
                    state.current = nil
                    return .idle
                }
            }
            guard let channels = pcm.floatChannelData else { return .idle }
            ring.write(UnsafePointer(channels), channelCount: Int(pcm.format.channelCount), frames: Int(pcm.frameLength))
            return .progress
        }
    }

    private static func advance(_ state: inout Source, ring: PCMRingBuffer) {
        guard !state.queue.isEmpty else { return }
        let next = state.queue.removeFirst()
        guard next.matches(state.format) else {
            state.waiting = next
            return
        }
        state.current = next
        state.timeline.begin(token: next.token, at: ring.writeIndex, offset: 0, sampleRate: next.sampleRate)
    }

    private func prefill() {
        var filled = 0
        while filled < Self.prefillFrames, fill() == .progress { filled += Int(Self.chunkFrames) }
        wake.signal()
    }

    /// Fills the ring completely (offline rendering, tests).
    func fillToCapacity() {
        while fill() == .progress {}
    }

    // MARK: Control (graph queue)

    var isRunning: Bool {
        get { render.isRunning }
        set { render.isRunning = newValue }
    }

    var normalizationDB: Double = 0 {
        didSet { render.gain = Float(pow(10, normalizationDB / 20)) }
    }

    /// Replaces everything on the deck with `path`, rebuilding the source node when
    /// the new track's format differs. The deck stays stopped until started.
    func load(path: String) throws {
        let entry = try makeEntry(path: path)
        reset()
        if !entry.matches(format) { try install(format: entry.format) }
        let ring = render.ring
        source.withLock { state in
            state.current = entry
            state.entries[entry.token] = entry
            state.timeline.begin(token: entry.token, at: ring.writeIndex, offset: 0, sampleRate: entry.sampleRate)
        }
        prefill()
    }

    /// Queues `path` to follow the current track on this deck without a gap.
    func enqueue(path: String) throws {
        let entry = try makeEntry(path: path)
        let ring = render.ring
        source.withLock { state in
            state.entries[entry.token] = entry
            state.queue.append(entry)
            // The current decoder may already have reached its end.
            if state.current == nil, state.waiting == nil, !state.timeline.isEmpty {
                Self.advance(&state, ring: ring)
            }
        }
        wake.signal()
    }

    /// Drops queued successors, including any already decoded ahead into the ring.
    func clearQueue() {
        let ring = render.ring
        source.withLock { state in
            let dropped = state.queue + [state.waiting].compactMap { $0 }
            state.queue.removeAll()
            state.waiting = nil
            dropped.forEach { Self.close($0, in: &state) }
            let read = ring.readIndex
            guard let audible = state.timeline.trackFrame(at: read) else { return }
            let decodingAhead = state.current.map { $0.token != audible.token } ?? false
            guard decodingAhead || state.timeline.segments.contains(where: { $0.start > read }) else { return }
            // Lookahead from a cleared successor is in the ring: restart the audible
            // track at its current frame and discard the rest.
            let lookahead = state.entries.keys.filter { $0 != audible.token }
            _ = Self.restart(&state, ring: ring, token: audible.token, frame: audible.frame)
            for token in lookahead { if let entry = state.entries[token] { Self.close(entry, in: &state) } }
        }
        prefill()
    }

    /// Seeks the audible track. Successors already decoded ahead return to the
    /// front of the queue from their start.
    @discardableResult
    func seek(_ seconds: Double) -> Bool {
        let ring = render.ring
        let ok = source.withLock { state -> Bool in
            let read = ring.readIndex
            guard let audible = state.timeline.segment(at: read),
                  let entry = state.entries[audible.token], entry.decoder.supportsSeeking else { return false }
            var frame = max(Int(seconds * entry.sampleRate), 0)
            let length = Int(entry.decoder.length)
            if length > 0 { frame = min(frame, length - 1) }
            var requeue = state.timeline.segments.filter { $0.start > read && $0.token != audible.token }.map(\.token)
            if let current = state.current, current.token != audible.token, !requeue.contains(current.token) {
                requeue.append(current.token)
            }
            let ahead = requeue.compactMap { state.entries[$0] }.filter { (try? $0.decoder.seek(to: 0)) != nil }
            guard Self.restart(&state, ring: ring, token: audible.token, frame: frame) else { return false }
            state.queue.insert(contentsOf: ahead, at: 0)
            return true
        }
        if ok { prefill() }
        return ok
    }

    /// Restarts decoding of `token` at `frame`, discarding everything buffered.
    private static func restart(_ state: inout Source, ring: PCMRingBuffer, token: Int, frame: Int) -> Bool {
        guard let entry = state.entries[token], (try? entry.decoder.seek(to: AVAudioFramePosition(frame))) != nil else {
            return false
        }
        // End notices already due must survive the timeline reset.
        state.pendingEnded += state.timeline.takeEnded(at: ring.readIndex)
        ring.discardAll()
        state.timeline.removeAll()
        state.timeline.begin(token: token, at: ring.writeIndex, offset: frame, sampleRate: entry.sampleRate)
        state.current = entry
        return true
    }

    /// Stops the deck and drops every decoder and buffered frame.
    func reset() {
        isRunning = false
        render.start(CrossfadeRamp(generation: 0, kind: .steady, length: 0))
        let ring = render.ring
        source.withLock { state in
            for entry in state.entries.values { try? entry.decoder.close() }
            state.entries.removeAll()
            state.current = nil
            state.queue.removeAll()
            state.waiting = nil
            state.timeline.removeAll()
            state.pendingEnded.removeAll()
            state.failure = nil
            ring.discardAll()
        }
    }

    var hasContent: Bool {
        let read = render.ring.readIndex
        return source.withLock { state in
            state.current != nil || state.waiting != nil || !state.queue.isEmpty
                || (!state.timeline.isEmpty && !state.timeline.isDrained(at: read))
        }
    }

    /// Position of the rendered track, trailing the render clock by `delay` seconds
    /// of output buffering (see `DeckTimeline.position(at:delay:)`).
    func position(delay: TimeInterval = 0) -> Double? {
        let read = render.ring.readIndex
        return source.withLock { state in
            let frames = delay > 0 ? Int((delay * state.format.sampleRate).rounded()) : 0
            return state.timeline.position(at: read, delay: frames)
        }
    }

    /// Length in seconds of the track audible now, or nil while nothing is loaded
    /// or the decoder cannot report its length.
    func duration() -> Double? {
        let read = render.ring.readIndex
        return source.withLock { state in
            guard let audible = state.timeline.segment(at: read) ?? state.timeline.segments.first,
                  let entry = state.entries[audible.token], entry.decoder.length > 0 else { return nil }
            return Double(entry.decoder.length) / entry.sampleRate
        }
    }

    func takeEvents() -> DeckEvents {
        let read = render.ring.readIndex
        return source.withLock { state in
            var events = DeckEvents()
            events.ended = state.pendingEnded + state.timeline.takeEnded(at: read)
            state.pendingEnded.removeAll()
            events.failure = state.failure
            state.failure = nil
            let timelineDrained = state.timeline.isDrained(at: read)
            events.awaitingFormatChange = state.waiting != nil && state.current == nil && timelineDrained
            events.drained = state.current == nil && state.queue.isEmpty && state.waiting == nil && timelineDrained
            let live = Set(state.timeline.segments.map(\.token) + [state.current?.token].compactMap { $0 }
                + state.queue.map(\.token) + [state.waiting?.token].compactMap { $0 })
            for token in state.entries.keys where !live.contains(token) {
                if let entry = state.entries[token] { Self.close(entry, in: &state) }
            }
            return events
        }
    }

    /// Moves a waiting successor of a different format onto a new source node.
    func startWaitingSuccessor() throws {
        guard let next = source.withLock({ $0.waiting }) else { return }
        try install(format: next.format)
        let ring = render.ring
        source.withLock { state in
            state.waiting = nil
            state.current = next
            state.timeline.removeAll()
            state.timeline.begin(token: next.token, at: ring.writeIndex, offset: 0, sampleRate: next.sampleRate)
        }
        prefill()
    }

    /// Replaces the source node so the deck renders `format`. Valid while the engine
    /// runs because the node connects to a mixer input.
    private func install(format: AVAudioFormat) throws {
        engine.disconnectNodeOutput(node)
        engine.detach(node)
        node = Self.makeNode(format: format, render: render)
        engine.attach(node)
        try engine.connectChecked(node, to: mixer, fromBus: 0, toBus: bus, format: format)
        self.format = format
        source.withLock { $0.format = format }
    }

    private static func makeNode(format: AVAudioFormat, render: DeckRenderState) -> AVAudioSourceNode {
        unowned(unsafe) let state = render
        return AVAudioSourceNode(format: format) { isSilence, _, frameCount, output in
            state.render(frames: Int(frameCount), output: UnsafeMutableAudioBufferListPointer(output), isSilence: isSilence)
            return noErr
        }
    }

    private static func close(_ entry: Entry, in state: inout Source) {
        try? entry.decoder.close()
        state.entries.removeValue(forKey: entry.token)
    }

    private func makeEntry(path: String) throws -> Entry {
        let url = URL(fileURLWithPath: path)
        let decoder: any PCMDecoding
        // Synced assets are stored by content hash without an extension, so the
        // decoder is chosen by sniffing the content. DSD decoders produce DSD;
        // DSDPCMDecoder wraps them for PCM, which every iOS route accepts.
        if let pcm = try? AudioDecoder(url: url, detectContentType: true) {
            decoder = pcm
        } else {
            decoder = try DSDPCMDecoder(decoder: DSDDecoder(url: url, detectContentType: true))
        }
        if !decoder.isOpen { try decoder.open() }
        let processing = decoder.processingFormat
        guard processing.channelCount > 0, Int(processing.channelCount) <= Self.maxChannels, processing.sampleRate > 0,
              let format = Self.renderFormat(for: processing),
              let input = AVAudioPCMBuffer(pcmFormat: processing, frameCapacity: Self.chunkFrames) else {
            try? decoder.close()
            throw AudioEngineError.unavailable
        }
        var converter: AVAudioConverter?
        var output: AVAudioPCMBuffer?
        if !Self.isRenderReady(processing) {
            guard let made = AVAudioConverter(from: processing, to: format),
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: Self.chunkFrames) else {
                try? decoder.close()
                throw AudioEngineError.unavailable
            }
            converter = made
            output = buffer
        }
        let token = source.withLock { state in
            state.nextToken += 1
            return state.nextToken
        }
        return Entry(token: token, decoder: decoder, format: format, input: input, converter: converter, output: output)
    }

    private static func isRenderReady(_ format: AVAudioFormat) -> Bool {
        format.commonFormat == .pcmFormatFloat32 && !format.isInterleaved
    }

    /// Deinterleaved Float32 at the decoder's rate and channel layout.
    private static func renderFormat(for processing: AVAudioFormat) -> AVAudioFormat? {
        if isRenderReady(processing) { return processing }
        if let layout = processing.channelLayout, processing.channelCount > 2 {
            return AVAudioFormat(standardFormatWithSampleRate: processing.sampleRate, channelLayout: layout)
        }
        return AVAudioFormat(standardFormatWithSampleRate: processing.sampleRate, channels: processing.channelCount)
    }
}

nonisolated extension AVAudioEngine {
    /// Uses the throwing connection API where available (iOS 27+) and the
    /// legacy connection API on earlier systems.
    func connectChecked(_ source: AVAudioNode, to destination: AVAudioNode,
                        fromBus: AVAudioNodeBus = 0, toBus: AVAudioNodeBus = 0,
                        format: AVAudioFormat?) throws {
        if #available(iOS 27.0, *) {
            try connectNode(source, to: destination, fromBus: fromBus, toBus: toBus, format: format)
        } else {
            connect(source, to: destination, fromBus: fromBus, toBus: toBus, format: format)
        }
    }
}
