import SwiftUI

/// Copied from macOS `LyricsFollowState.swift`.
enum LyricsFollowState {
    case following, browsing, resuming

    func animatesScroll(from previous: TimedLyrics.Row?, to current: TimedLyrics.Row,
                        visibleRows: Set<TimedLyrics.Row>) -> Bool {
        self == .resuming || (previous != current && visibleRows.contains(previous ?? current))
    }
}

/// A tapped line keeps the list on it until playback leaves the line it was on, or one second
/// passes (Android `LyricsLineSeek`). iOS seeks without an acknowledgement callback.
struct LyricsLineSeek {
    static let hold: Duration = .seconds(1)

    let fromFocus: TimedLyrics.Row?
    let started: ContinuousClock.Instant

    func canFollow(_ focus: TimedLyrics.Row?, at now: ContinuousClock.Instant) -> Bool {
        focus != fromFocus || now - started >= Self.hold
    }
}

/// Keeps the lyrics clock from stepping back when a fresh position sample lands slightly behind
/// the extrapolated time, which would flip focus across a line boundary (macOS).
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

/// Keep lazy rows mounted while spring offsets carry them across the visible edges (macOS).
struct LyricsViewport {
    let height: CGFloat
    /// Distance from the top to the active row; phones keep it just below the top edge fade.
    let preferredFollowOffset: CGFloat

    var overscan: CGFloat { height }
    var scrollHeight: CGFloat { height + 2 * overscan }
    var followOffset: CGFloat { min(preferredFollowOffset, height / 2) }
    var topInset: CGFloat { overscan + followOffset }
    var bottomInset: CGFloat { overscan + height - followOffset }

    func followAnchor(rowHeight: CGFloat) -> UnitPoint {
        UnitPoint(x: 0, y: topInset / max(1, scrollHeight - rowHeight))
    }
}

/// Row distance styling from macOS `FullscreenLyricAppearance`.
struct LyricsRowAppearance: Equatable {
    static let activeScale = 1.06

    static func scaleInset(for width: CGFloat) -> CGFloat {
        width - width / activeScale
    }

    let opacity: Double
    let blur: Double
    let scale: Double

    init(row: TimedLyrics.Row, focus: TimedLyrics.Row?, highlighted: Bool, browsing: Bool, enhanced: Bool) {
        func position(_ row: TimedLyrics.Row) -> Int {
            switch row {
            case .group(let index): index * 2
            case .interlude(let nextGroupIndex): nextGroupIndex * 2 - 1
            }
        }
        // Interludes sit between groups and count as a neighboring row on either side.
        let distance = (abs(position(row) - position(focus ?? .group(-1))) + 1) / 2
        self.init(distance: distance, highlighted: highlighted, browsing: browsing, enhanced: enhanced)
    }

    init(distance: Int, highlighted: Bool, browsing: Bool, enhanced: Bool) {
        let distance = abs(distance)
        opacity = highlighted || browsing ? 1 : [1, 0.25, 0.15, 0.1][min(distance, 3)]
        let distanceBlur = min(6, Double(min(distance, 3)) + Double(max(0, distance - 3)) * 0.5)
        blur = highlighted || browsing ? 0 : distanceBlur
        scale = highlighted && !browsing && !enhanced ? Self.activeScale : 1
    }
}

struct LyricsRowEffects<Content: View>: View, Animatable {
    var opacity: Double
    var blur: Double
    var scale: Double
    let scaleInset: CGFloat
    var trailing = false
    @ViewBuilder let content: (Double) -> Content

    var animatableData: AnimatablePair<Double, AnimatablePair<Double, Double>> {
        get { .init(opacity, .init(blur, scale)) }
        set {
            opacity = newValue.first
            blur = newValue.second.first
            scale = newValue.second.second
        }
    }

    var body: some View {
        content(opacity)
            .scaleEffect(scale, anchor: trailing ? .trailing : .leading)
            .padding(trailing ? .leading : .trailing, scaleInset)
            .compositingGroup()
            .blur(radius: blur)
            .opacity(opacity)
    }
}
