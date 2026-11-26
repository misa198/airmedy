import AudioToolbox
import Synchronization

/// Lock-free single-producer/single-consumer ring of deinterleaved Float32 frames
/// between a deck's decoder (producer) and its render callback (consumer).
///
/// Indices are absolute frame counts that only grow, so they double as timeline
/// positions and never need resetting while the render thread may be running.
/// The producer role may move between threads only under the deck's source lock;
/// the consumer is the render callback. Storage is allocated once, so the
/// consumer never allocates, locks or retains.
nonisolated final class PCMRingBuffer: @unchecked Sendable {
    let capacity: Int
    let maxChannels: Int
    private let mask: Int
    private let storage: UnsafeMutablePointer<Float>
    private let written = Atomic<Int>(0)
    private let consumed = Atomic<Int>(0)
    /// Frames before this index are stale (seek, reset) and are skipped by the consumer.
    private let discarded = Atomic<Int>(0)

    /// `capacity` is rounded up to a power of two.
    init(capacity: Int, maxChannels: Int) {
        var size = 1
        while size < max(capacity, 1) { size <<= 1 }
        self.capacity = size
        self.maxChannels = max(maxChannels, 1)
        mask = size - 1
        storage = .allocate(capacity: size * self.maxChannels)
        storage.initialize(repeating: 0, count: size * self.maxChannels)
    }

    deinit { storage.deallocate() }

    // MARK: Producer

    var writeIndex: Int { written.load(ordering: .relaxed) }

    var freeFrames: Int {
        let start = max(consumed.load(ordering: .acquiring), discarded.load(ordering: .relaxed))
        return capacity - (written.load(ordering: .relaxed) - start)
    }

    /// Copies up to `frames` frames from deinterleaved channel pointers; returns frames written.
    @discardableResult
    func write(_ channels: UnsafePointer<UnsafeMutablePointer<Float>>, channelCount: Int, frames: Int) -> Int {
        let count = min(frames, freeFrames)
        guard count > 0 else { return 0 }
        let start = written.load(ordering: .relaxed)
        let used = min(channelCount, maxChannels)
        for channel in 0..<maxChannels {
            let base = storage + channel * capacity
            var copied = 0
            while copied < count {
                let offset = (start + copied) & mask
                let run = min(count - copied, capacity - offset)
                if channel < used {
                    (base + offset).update(from: channels[channel] + copied, count: run)
                } else {
                    (base + offset).update(repeating: 0, count: run)
                }
                copied += run
            }
        }
        written.store(start + count, ordering: .releasing)
        return count
    }

    /// Marks everything written so far as stale; the consumer skips it on its next read.
    func discardAll() {
        discarded.store(written.load(ordering: .relaxed), ordering: .releasing)
    }

    // MARK: Consumer

    /// Frames the consumer has taken (or skipped); the deck's playback clock.
    var readIndex: Int { max(consumed.load(ordering: .acquiring), discarded.load(ordering: .acquiring)) }

    /// Fills up to `frames` frames of `output` (one buffer per channel) and returns
    /// frames copied. The caller zeroes the remainder. Real-time safe.
    func read(into output: UnsafeMutableAudioBufferListPointer, frames: Int) -> Int {
        var start = consumed.load(ordering: .relaxed)
        let skip = discarded.load(ordering: .acquiring)
        if start < skip { start = skip }
        let available = written.load(ordering: .acquiring) - start
        let count = min(frames, max(available, 0))
        if count > 0 {
            for (channel, buffer) in output.enumerated() {
                guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
                let base = storage + min(channel, maxChannels - 1) * capacity
                var copied = 0
                while copied < count {
                    let offset = (start + copied) & mask
                    let run = min(count - copied, capacity - offset)
                    (data + copied).update(from: base + offset, count: run)
                    copied += run
                }
            }
        }
        consumed.store(start + count, ordering: .releasing)
        return count
    }
}
