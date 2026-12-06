/// Maps a deck's absolute ring frame index to tracks. Each segment is a run of
/// one track's frames written contiguously into the ring; a seek starts a new
/// segment for the same track and drops the stale ones. The render clock
/// (`PCMRingBuffer.readIndex`) then answers position and track-end questions
/// without the render thread doing any bookkeeping.
nonisolated struct DeckTimeline {
    struct Segment: Equatable {
        let token: Int
        /// Ring index of the segment's first frame.
        let start: Int
        /// Track frame at `start`.
        let offset: Int
        let sampleRate: Double
        /// Ring index one past the last frame, once the decoder reached its end.
        var end: Int?
        /// The decoder failed instead of ending; its end is not a track end.
        var failed = false
        var reported = false
    }

    private(set) var segments: [Segment] = []

    var isEmpty: Bool { segments.isEmpty }
    var lastToken: Int? { segments.last?.token }

    /// Starts a run of `token` at ring index `start`, beginning at track frame `offset`.
    /// A gapless successor follows a `finish(at:)`; a seek or restart calls
    /// `removeAll()` first so the discarded run never reports a track end.
    mutating func begin(token: Int, at start: Int, offset: Int, sampleRate: Double) {
        segments.removeAll { $0.start >= start }
        segments.append(Segment(token: token, start: start, offset: offset, sampleRate: sampleRate))
    }

    /// The latest segment's decoder reached its end (or failed) at ring index `end`.
    mutating func finish(at end: Int, failed: Bool = false) {
        guard let last = segments.indices.last, segments[last].end == nil else { return }
        segments[last].end = end
        segments[last].failed = failed
    }

    /// Drops segments written but not yet heard (gapless lookahead, seek), keeping
    /// those that contain or precede `read`.
    mutating func discardAfter(_ read: Int) {
        segments.removeAll { $0.start > read }
    }

    /// The segment audible at `read` (the last one starting at or before it).
    func segment(at read: Int) -> Segment? {
        segments.last { $0.start <= read }
    }

    /// Playback position in seconds of the track rendered at `read`.
    ///
    /// `delay` is the number of frames the output buffers after rendering. The
    /// position trails the render clock by that much but never moves before the
    /// segment's first frame, so after a seek, restart or track change it holds
    /// at the segment's start until those frames are heard.
    func position(at read: Int, delay: Int = 0) -> Double? {
        guard let segment = segment(at: read), segment.sampleRate > 0 else { return nil }
        let heard = min(read - max(delay, 0), segment.end ?? read) - segment.start
        return Double(segment.offset + max(heard, 0)) / segment.sampleRate
    }

    /// Track frame audible at `read`.
    func trackFrame(at read: Int) -> (token: Int, frame: Int)? {
        guard let segment = segment(at: read) else { return nil }
        return (segment.token, segment.offset + max(min(read, segment.end ?? read) - segment.start, 0))
    }

    /// Tokens whose last frame has been rendered, each reported exactly once.
    /// Failed segments are consumed silently: the failure is reported separately.
    mutating func takeEnded(at read: Int) -> [Int] {
        var ended: [Int] = []
        for index in segments.indices where !segments[index].reported {
            guard let end = segments[index].end, read >= end else { continue }
            segments[index].reported = true
            if !segments[index].failed { ended.append(segments[index].token) }
        }
        // Keep the latest segment so position stays defined until the next one starts.
        if segments.count > 1 { segments.removeFirst(segments.dropLast().prefix { $0.reported }.count) }
        return ended
    }

    /// Every written frame has been rendered and no segment remains open.
    func isDrained(at read: Int) -> Bool {
        segments.allSatisfy { $0.end.map { read >= $0 } ?? false }
    }

    mutating func removeAll() { segments.removeAll() }
}
