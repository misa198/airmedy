import Foundation

struct LyricsLineSeek {
    let id = UUID()
    var acknowledgement: (sampledAt: ContinuousClock.Instant, focus: LyricsTimeline.Row?)?

    func canFollow(_ focus: LyricsTimeline.Row?, sampledAt: ContinuousClock.Instant) -> Bool {
        guard let acknowledgement else { return false }
        return sampledAt >= acknowledgement.sampledAt && focus != acknowledgement.focus
    }
}

/// Keeps the lyrics presentation clock from stepping back when a fresh position sample lands
/// slightly behind the extrapolated time, which would flip focus across a line boundary.
final class LyricsPresentationClock {
    /// Larger backward moves are real seeks and apply immediately.
    static let backwardTolerance = 250.0

    private var latest: Double?

    func milliseconds(for sampled: Double) -> Double {
        if let latest, sampled < latest, latest - sampled <= Self.backwardTolerance { return latest }
        latest = sampled
        return sampled
    }
}

enum LyricsFollowState {
    case following, browsing, resuming

    func animatesScroll(from previous: LyricsTimeline.Row?, to current: LyricsTimeline.Row,
                       visibleRows: Set<LyricsTimeline.Row>) -> Bool {
        self == .resuming || (previous != current && visibleRows.contains(previous ?? current))
    }
}

