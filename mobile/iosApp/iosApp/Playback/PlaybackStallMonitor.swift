/// Detects playback that reports playing while the engine no longer renders.
///
/// iOS can stop audio I/O behind the engine's back during long background
/// playback, and a restart after a configuration change can fail there. The
/// rendered position then stops while the service still reports playing, so
/// transport, seek and Control Center commands appear to do nothing.
///
/// Times are monotonic milliseconds. The first observation after `begin` is a
/// baseline, so a reload that renders nothing is not mistaken for progress.
struct PlaybackStallMonitor: Equatable {
    enum Action: Equatable {
        case none
        /// Rebuild the engine and keep playing.
        case restart
        /// Rebuild the engine paused: a restart already failed, or the process
        /// was suspended in silence and playing again would surprise the user.
        case reloadPaused
    }

    /// The position must stay still this long before playback counts as stalled.
    static let stallMs: Int64 = 2_000
    /// A gap between ticks this long means the process was suspended.
    static let suspendedMs: Int64 = 5_000

    /// When the rendered position last advanced, or playback last started.
    private(set) var lastProgressAt: Int64 = 0
    private var lastTickAt: Int64 = 0
    private var lastPosition: Double?
    private var suspended = false
    private var restartedWithoutProgress = false

    /// Playback started or resumed. A pending restart is kept until audio renders again.
    mutating func begin(at now: Int64) {
        lastProgressAt = now
        lastTickAt = now
        lastPosition = nil
        suspended = false
    }

    func isStalled(at now: Int64) -> Bool {
        now - lastProgressAt >= Self.stallMs
    }

    mutating func observe(position: Double, at now: Int64) -> Action {
        if now - lastTickAt >= Self.suspendedMs { suspended = true }
        lastTickAt = now
        guard let lastPosition else {
            self.lastPosition = position
            return isStalled(at: now) && suspended ? .reloadPaused : .none
        }
        guard position == lastPosition else {
            self.lastPosition = position
            lastProgressAt = now
            suspended = false
            restartedWithoutProgress = false
            return .none
        }
        guard isStalled(at: now) else { return .none }
        if suspended || restartedWithoutProgress { return .reloadPaused }
        restartedWithoutProgress = true
        return .restart
    }
}
