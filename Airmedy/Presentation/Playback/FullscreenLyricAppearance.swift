import SwiftUI

/// Keep lazy rows mounted while spring offsets carry them across the visible edges.
struct FullscreenLyricsViewport {
    let height: CGFloat
    var overscan: CGFloat { height }
    var scrollHeight: CGFloat { height + 2 * overscan }
    var followOffset: CGFloat { min(120, height / 2) }
    var topInset: CGFloat { overscan + followOffset }
    var bottomInset: CGFloat { overscan + height - followOffset }
    var followAnchor: UnitPoint { followAnchor(rowHeight: 0) }

    func followAnchor(rowHeight: CGFloat) -> UnitPoint {
        UnitPoint(x: 0, y: topInset / max(1, scrollHeight - rowHeight))
    }
}

struct FullscreenLyricAppearance: Equatable {
    static let activeScale = 1.06

    static func scaleInset(for width: CGFloat) -> CGFloat {
        width - width / activeScale
    }

    let opacity: Double
    let blur: Double
    let scale: Double

    init(row: LyricsTimeline.Row, focus: LyricsTimeline.Row?, highlighted: Bool, browsing: Bool, enhanced: Bool) {
        func position(_ row: LyricsTimeline.Row) -> Int {
            switch row {
            case .group(let index): return index * 2
            case .interlude(let gap): return gap.nextGroupIndex * 2 - 1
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

