import AVFoundation
import Accelerate
import Synchronization

/// Reads the graph's master meter and turns the newest window into band levels.
/// The graph is held under the same lock as every read, so `detach()` before
/// the graph closes guarantees no read touches a closed graph.
nonisolated final class SFBOutputSpectrum: PlaybackSpectrum {
    private struct State: ~Copyable {
        var graph: AudioEngineGraph?
        var metering = false
        var analyzer = SpectrumAnalyzer()
        var samples = [Float](repeating: 0, count: SpectrumAnalyzer.size)
    }

    private let state = Mutex(State())

    func attach(_ graph: AudioEngineGraph) {
        state.withLock { state in
            state.graph = graph
            if state.metering { graph.setMetering(true) }
        }
    }

    func detach() {
        state.withLock { state in
            if let graph = state.graph, state.metering { graph.setMetering(false) }
            state.graph = nil
        }
    }

    func setMetering(_ enabled: Bool) {
        state.withLock { state in
            guard state.metering != enabled else { return }
            state.metering = enabled
            state.graph?.setMetering(enabled)
        }
    }

    func levels(count: Int) -> [Float]? {
        state.withLock { state in
            guard state.metering, let graph = state.graph else { return nil }
            var rate = 0.0
            let copied = state.samples.withUnsafeMutableBufferPointer { graph.meter.copyRecent(into: $0, sampleRate: &rate) }
            guard copied == SpectrumAnalyzer.size else { return nil }
            return state.analyzer.bands(state.samples, sampleRate: rate, count: count)
        }
    }
}

/// Mono mix of the master output, fed by an engine tap. AVAudioEngine delivers
/// taps in 100–400 ms chunks, so readers advance through the latest chunk by
/// elapsed wall time to follow what is currently reaching the output.
nonisolated final class OutputMeter: Sendable {
    static let capacity = 1 << 16

    private struct State {
        var enabled = false
        var ring = [Float](repeating: 0, count: OutputMeter.capacity)
        var written: UInt64 = 0
        var chunkStart: UInt64 = 0
        var chunkFrames = 0
        var chunkTime: UInt64 = 0
        var rate = 0.0
    }

    private let state = Mutex(State())

    func setEnabled(_ enabled: Bool) {
        state.withLock { state in
            state.enabled = enabled
            state.written = 0
            state.chunkStart = 0
            state.chunkFrames = 0
            state.chunkTime = 0
        }
    }

    @available(macOS 27.0, *)
    func append(_ buffer: AVReadOnlyAudioPCMBuffer) {
        guard buffer.format.commonFormat == .pcmFormatFloat32 else { return }
        let frames = buffer.frameLength
        let count = Int(buffer.format.channelCount)
        let stride = buffer.stride
        write(frames: frames, channels: count, rate: buffer.format.sampleRate) { ring, start, skip, scale in
            for channel in 0..<count {
                guard case .float(let samples) = buffer.channelData(channel) else { continue }
                for frame in skip..<frames {
                    ring[Self.slot(start, frame - skip)] += samples[frame * stride] * scale
                }
            }
        }
    }

    /// Pre-macOS 27 tap buffers.
    func append(_ buffer: AVAudioPCMBuffer) {
        guard buffer.format.commonFormat == .pcmFormatFloat32, let data = buffer.floatChannelData else { return }
        let frames = Int(buffer.frameLength)
        let count = Int(buffer.format.channelCount)
        let stride = buffer.stride
        write(frames: frames, channels: count, rate: buffer.format.sampleRate) { ring, start, skip, scale in
            for channel in 0..<count {
                let samples = data[channel]
                for frame in skip..<frames {
                    ring[Self.slot(start, frame - skip)] += samples[frame * stride] * scale
                }
            }
        }
    }

    /// Clears the next `frames` ring slots, lets `mix` add the scaled channels,
    /// and publishes the chunk. Only the newest `capacity` frames are kept.
    private func write(frames: Int, channels: Int, rate: Double,
                       mix: (_ ring: inout [Float], _ start: UInt64, _ skip: Int, _ scale: Float) -> Void) {
        guard frames > 0, channels > 0 else { return }
        let scale = 1 / Float(channels)
        let skip = max(frames - Self.capacity, 0)
        state.withLock { state in
            guard state.enabled else { return }
            let start = state.written
            for frame in 0..<(frames - skip) {
                state.ring[Self.slot(start, frame)] = 0
            }
            mix(&state.ring, start, skip, scale)
            state.chunkStart = start
            state.written = start + UInt64(frames - skip)
            state.chunkFrames = frames - skip
            state.chunkTime = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
            state.rate = rate
        }
    }

    private static func slot(_ start: UInt64, _ offset: Int) -> Int {
        Int((start + UInt64(offset)) % UInt64(capacity))
    }

    /// Copies the `out.count` frames currently reaching the output. Returns 0 when
    /// metering is off, too little audio has arrived, or output went quiet (paused,
    /// stopped or drained), so stale samples never animate the visualizer.
    func copyRecent(into out: UnsafeMutableBufferPointer<Float>, sampleRate: inout Double) -> Int {
        let count = out.count
        guard count > 0, count <= Self.capacity / 2 else { return 0 }
        return state.withLock { state in
            guard state.enabled, state.rate > 0, state.chunkTime > 0 else { return 0 }
            let elapsed = Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - state.chunkTime) / 1e9
            let chunkSeconds = Double(state.chunkFrames) / state.rate
            guard elapsed <= chunkSeconds + 0.15 else { return 0 }
            var end = state.chunkStart + UInt64(min(Double(state.chunkFrames), elapsed * state.rate))
            if end < UInt64(count) { end = min(state.written, UInt64(count)) }
            guard end >= UInt64(count) else { return 0 }
            for index in 0..<count {
                out[index] = state.ring[Int((end - UInt64(count) + UInt64(index)) % UInt64(Self.capacity))]
            }
            sampleRate = state.rate
            return count
        }
    }
}

/// Hann-windowed 2048-point FFT (≈23 Hz bins at 48 kHz) reduced to log-spaced
/// bands between 40 Hz and 16 kHz for a music visualizer:
/// - each band is its loudest bin, so bands jump independently and wide treble
///   bands react to transients (hi-hats, cymbals) while a sine reads its amplitude;
/// - a tilt around 1 kHz: a gentle -1.5 dB/octave below keeps bass and low mids
///   at their natural weight, while +4.5 dB/octave above lifts quiet treble so the
///   outer bars can reach full height on hi-hats and cymbals;
/// - -50...-10 dB maps to 0...1, so typical program material uses the full height.
nonisolated struct SpectrumAnalyzer {
    static let size = 2048
    static let floor: Float = -50
    static let ceiling: Float = -10
    static let bassTilt = 1.5
    static let trebleTilt = 4.5
    private static let lowest = 40.0
    private static let highest = 16_000.0

    private let fft = vDSP.FFT(log2n: 11, radix: .radix2, ofType: DSPSplitComplex.self)
    private let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: size, isHalfWindow: false)
    private var real = [Float](repeating: 0, count: size / 2)
    private var imaginary = [Float](repeating: 0, count: size / 2)
    private var magnitudes = [Float](repeating: 0, count: size / 2)

    mutating func bands(_ samples: [Float], sampleRate: Double, count: Int) -> [Float] {
        let silent = [Float](repeating: 0, count: max(count, 0))
        guard let fft, count > 0, samples.count >= Self.size, sampleRate > 0 else { return silent }
        let windowed = vDSP.multiply(samples.suffix(Self.size), window)
        real.withUnsafeMutableBufferPointer { real in
            imaginary.withUnsafeMutableBufferPointer { imaginary in
                var split = DSPSplitComplex(realp: real.baseAddress!, imagp: imaginary.baseAddress!)
                windowed.withUnsafeBufferPointer { input in
                    input.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: Self.size / 2) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(Self.size / 2))
                    }
                }
                let input = split
                fft.forward(input: input, output: &split)
                // Bin 0 packs DC and Nyquist; neither belongs to a band.
                split.imagp[0] = 0
                vDSP.absolute(split, result: &magnitudes)
            }
        }
        // Packed real FFT scales by 2 and Hann has 0.5 coherent gain, so a sine of
        // amplitude A peaks at A·N/2.
        let scale = 2 / Float(Self.size)
        let resolution = sampleRate / Double(Self.size)
        let top = min(Self.highest, sampleRate / 2)
        let ratio = top / Self.lowest
        let span = Self.ceiling - Self.floor
        return (0..<count).map { band in
            let low = Self.lowest * pow(ratio, Double(band) / Double(count))
            let high = Self.lowest * pow(ratio, Double(band + 1) / Double(count))
            // Half-open bin ranges keep a bin from counting in two bands.
            let first = max(1, Int((low / resolution).rounded(.up)))
            let last = min(magnitudes.count - 1, max(first, Int((high / resolution).rounded(.up)) - 1))
            guard first <= last else { return 0 }
            let peak = magnitudes[first...last].max() ?? 0
            let octaves = log2((low * high).squareRoot() / 1_000)
            let tilt = Float(octaves * (octaves < 0 ? Self.bassTilt : Self.trebleTilt))
            let decibels = 20 * log10(max(peak * scale, .leastNonzeroMagnitude)) + tilt
            return min(1, max(0, (decibels - Self.floor) / span))
        }
    }
}
