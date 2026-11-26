import Foundation

/// Why a playback attempt ended (desktop `domain.PlaybackEndReason`).
nonisolated enum PlaybackEndReason: String, Sendable, Equatable {
    case completed, skipped, stopped
}

/// A continuous span of audible listening for one track. Pause and one-minute
/// checkpoints split sessions; `qualifiedPlay` marks the span that crossed the play threshold.
nonisolated struct ListeningSession: Sendable, Equatable {
    var id: String
    var trackID: String
    var startedAt: Date
    var endedAt: Date
    var listenedSeconds: Int
    var qualifiedPlay: Bool
}

/// One logical selection of a track. Unlike sessions it survives pause/resume and
/// feeds completion/skip rates.
nonisolated struct PlaybackAttempt: Sendable, Equatable {
    var id: String
    var trackID: String
    var startedAt: Date
    var startPositionSeconds: Double
    var endedAt: Date?
    var listenedSeconds = 0
    var endReason: PlaybackEndReason?
}

/// Side effects produced by `ListeningTracker` for persistence and scrobbling.
nonisolated enum ListeningEffect: Sendable, Equatable {
    case session(ListeningSession)
    case attemptStarted(PlaybackAttempt)
    case attemptFinished(PlaybackAttempt)
    /// The track crossed the play threshold: increment its library play count.
    case playCounted(trackID: String)
    /// Desktop now-playing threshold (3 s of confirmed playback).
    case nowPlaying(trackID: String)
    /// Desktop scrobble threshold; `startedAt` is the playback start adjusted for seeks.
    case scrobble(trackID: String, startedAt: Date)
}

/// Listening clock and play thresholds of desktop `PlayerService` (`checkThreshold`,
/// `*Listening`, `*PlaybackAttempt`, `finalizeCrossfadeListening`). A pure value: the
/// player supplies transport boundaries and the current time and forwards the effects.
nonisolated struct ListeningTracker: Sendable {
    static let minimumSessionSeconds = 10
    static let checkpointInterval: TimeInterval = 60
    static let nowPlayingPosition = 3.0
    static let scrobbleCapPosition = 240.0
    static let minimumScrobbleDuration = 30

    private struct Session {
        var trackID: String
        var start: Date
        var activeAt: Date?
        var seconds = 0
        var qualified = false
    }

    private struct Attempt {
        var value: PlaybackAttempt
        var activeAt: Date?
    }

    private struct Threshold {
        var trackID: String
        var duration: Int
        var start: Date
        var nowPlayingReported = false
        var counted = false
        var confirmed = false
    }

    private struct Fade {
        var outgoingID: String
        var start: Date
        var maxSeconds: Double
    }

    private var session: Session?
    private var attempt: Attempt?
    private var threshold: Threshold?
    private var fade: Fade?
    private let makeID: @Sendable () -> String

    init(makeID: @escaping @Sendable () -> String = { UUID().uuidString.lowercased() }) {
        self.makeID = makeID
    }

    /// A track became audible from `position` (hard load or gapless hand-off).
    /// Call `ended` for the previous track first.
    mutating func started(trackID: String, duration: Int, position: Double, now: Date) -> [ListeningEffect] {
        session = Session(trackID: trackID, start: now, activeAt: now)
        let value = PlaybackAttempt(id: makeID(), trackID: trackID, startedAt: now, startPositionSeconds: position)
        attempt = Attempt(value: value, activeAt: now)
        threshold = Threshold(trackID: trackID, duration: duration, start: now.addingTimeInterval(-position))
        return [.attemptStarted(value)]
    }

    /// A track was loaded without playing (restored session, navigation while paused).
    mutating func selected(trackID: String, duration: Int, position: Double, now: Date) {
        threshold = Threshold(trackID: trackID, duration: duration, start: now.addingTimeInterval(-position))
    }

    /// Persists the current session and finishes the attempt (desktop `flushListening`
    /// followed by `finishPlaybackAttempt`). A no-op when nothing is playing.
    mutating func ended(_ reason: PlaybackEndReason, now: Date) -> [ListeningEffect] {
        var effects = flush(now: now)
        pauseAttempt(now: now)
        if var value = attempt?.value {
            value.endedAt = now
            value.endReason = reason
            effects.append(.attemptFinished(value))
        }
        attempt = nil
        return effects
    }

    /// Pause stops both clocks and persists the session so analytics stays current.
    mutating func paused(now: Date) -> [ListeningEffect] {
        pauseAttempt(now: now)
        return flush(now: now)
    }

    /// Resuming continues the attempt and starts a fresh session (the paused one was flushed).
    mutating func resumed(trackID: String, duration: Int, position: Double, now: Date) -> [ListeningEffect] {
        var effects: [ListeningEffect] = []
        if session == nil {
            session = Session(trackID: trackID, start: now, activeAt: now)
        } else if session?.activeAt == nil {
            session?.activeAt = now
        }
        if attempt?.value.trackID == trackID {
            if attempt?.activeAt == nil { attempt?.activeAt = now }
        } else {
            let value = PlaybackAttempt(id: makeID(), trackID: trackID, startedAt: now, startPositionSeconds: position)
            attempt = Attempt(value: value, activeAt: now)
            effects.append(.attemptStarted(value))
        }
        if threshold?.trackID != trackID {
            threshold = Threshold(trackID: trackID, duration: duration, start: now.addingTimeInterval(-position))
        }
        return effects
    }

    /// A seek moves the threshold start so the stale-position guard accepts the new position.
    mutating func seeked(to position: Double, now: Date) {
        threshold?.start = now.addingTimeInterval(-position)
        threshold?.confirmed = true
    }

    /// Crossfade hand-off: the outgoing track completes, the incoming one owns the whole
    /// overlap until `crossfadeFinished` moves half of it back.
    mutating func crossfadeStarted(outgoingID: String, incomingID: String, duration: Int,
                                   fadeSeconds: Double, now: Date) -> [ListeningEffect] {
        var effects = ended(.completed, now: now)
        effects += started(trackID: incomingID, duration: duration, position: 0, now: now)
        fade = Fade(outgoingID: outgoingID, start: now, maxSeconds: fadeSeconds)
        return effects
    }

    /// Splits the actual overlap equally between the outgoing and incoming tracks.
    mutating func crossfadeFinished(now: Date) -> [ListeningEffect] {
        guard let fade else { return [] }
        self.fade = nil
        var share = Int(min(now.timeIntervalSince(fade.start), fade.maxSeconds) / 2)
        guard share >= 1 else { return [] }
        if let activeAt = session?.activeAt {
            session?.seconds += Int(now.timeIntervalSince(activeAt))
            session?.activeAt = now
        }
        share = min(share, session?.seconds ?? 0)
        session?.seconds -= share
        guard share > 0 else { return [] }
        return [.session(ListeningSession(id: makeID(), trackID: fade.outgoingID, startedAt: fade.start, endedAt: now,
                                          listenedSeconds: share, qualifiedPlay: false))]
    }

    /// Position tick while a track is current (desktop 500 ms ticker:
    /// `checkThreshold` then `checkpointListening`).
    mutating func tick(trackID: String, position: Double, playing: Bool, now: Date) -> [ListeningEffect] {
        threshold(trackID: trackID, position: position, playing: playing, now: now) + checkpoint(now: now)
    }

    private mutating func threshold(trackID: String, position: Double, playing: Bool, now: Date) -> [ListeningEffect] {
        guard var value = threshold, value.trackID == trackID else { return [] }
        defer { threshold = value }
        // A position far beyond the wall time since start is a stale engine report.
        if !value.counted, position > now.timeIntervalSince(value.start) + 5 { return [] }
        if position < 2 { value.confirmed = true }
        // Restart of the same track (Repeat One, seek to start).
        if position < 1, value.counted {
            value.counted = false
            value.confirmed = true
            value.start = now
        }
        guard playing, value.confirmed else { return [] }
        var effects: [ListeningEffect] = []
        if !value.nowPlayingReported, position >= Self.nowPlayingPosition {
            value.nowPlayingReported = true
            effects.append(.nowPlaying(trackID: trackID))
        }
        guard !value.counted, value.duration >= Self.minimumScrobbleDuration,
              position >= Double(value.duration) / 2 || position >= Self.scrobbleCapPosition else { return effects }
        value.counted = true
        value.confirmed = false
        if session?.trackID == trackID { session?.qualified = true }
        effects.append(.playCounted(trackID: trackID))
        effects.append(.scrobble(trackID: trackID, startedAt: value.start))
        return effects
    }

    /// Persists long uninterrupted sessions every minute so a crash loses little.
    private mutating func checkpoint(now: Date) -> [ListeningEffect] {
        guard let current = session, let activeAt = current.activeAt,
              now.timeIntervalSince(current.start) >= Self.checkpointInterval else { return [] }
        let seconds = current.seconds + Int(now.timeIntervalSince(activeAt))
        session = Session(trackID: current.trackID, start: now, activeAt: now)
        return record(trackID: current.trackID, start: current.start, end: now, seconds: seconds, qualified: current.qualified)
    }

    private mutating func flush(now: Date) -> [ListeningEffect] {
        guard let current = session else { return [] }
        session = nil
        var seconds = current.seconds
        if let activeAt = current.activeAt { seconds += Int(now.timeIntervalSince(activeAt)) }
        return record(trackID: current.trackID, start: current.start, end: now, seconds: seconds, qualified: current.qualified)
    }

    private mutating func pauseAttempt(now: Date) {
        guard let activeAt = attempt?.activeAt else { return }
        attempt?.value.listenedSeconds += Int(now.timeIntervalSince(activeAt))
        attempt?.activeAt = nil
    }

    private func record(trackID: String, start: Date, end: Date, seconds: Int, qualified: Bool) -> [ListeningEffect] {
        guard seconds >= Self.minimumSessionSeconds else { return [] }
        return [.session(ListeningSession(id: makeID(), trackID: trackID, startedAt: start, endedAt: end,
                                          listenedSeconds: seconds, qualifiedPlay: qualified))]
    }
}

nonisolated enum ListeningDays {
    /// Local calendar day key, `yyyy-MM-dd`.
    static func key(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// Distributes listened seconds across local days in proportion to wall time
    /// (desktop `splitListeningByLocalDate`); the last day receives the remainder.
    static func split(start: Date, end: Date, seconds: Int, calendar: Calendar) -> [String: Int] {
        guard end > start else { return [key(start, calendar: calendar): seconds] }
        let wall = end.timeIntervalSince(start)
        var result: [String: Int] = [:]
        var remaining = seconds
        var cursor = start
        while cursor < end {
            let midnight = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: cursor)) ?? end
            let next = min(midnight, end)
            var part = Int(next.timeIntervalSince(cursor) / wall * Double(seconds))
            if next == end { part = remaining }
            if part > 0 {
                result[key(cursor, calendar: calendar), default: 0] += part
                remaining -= part
            }
            cursor = next
        }
        if result.isEmpty { result[key(start, calendar: calendar)] = seconds }
        return result
    }
}
