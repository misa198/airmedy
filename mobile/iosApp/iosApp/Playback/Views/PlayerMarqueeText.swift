import SwiftUI

/// A single accessible line that loops when the metadata exceeds its available width.
struct PlayerMarqueeText: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.tabViewBottomAccessoryPlacement) private var accessoryPlacement
    @State private var textWidth: CGFloat = 0
    @State private var availableWidth: CGFloat = 0
    @State private var start = Date.now

    let text: String

    var body: some View {
        let scrolls = !reduceMotion && availableWidth > 0 && textWidth > availableWidth
        line
            .opacity(scrolls ? 0 : 1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { availableWidth = $0 }
            .overlay(alignment: .leading) {
                line.fixedSize(horizontal: true, vertical: false)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { textWidth = $0 }
                    .hidden()
            }
            .overlay(alignment: .leading) {
                if scrolls { marquee(width: availableWidth) }
            }
            .onChange(of: scrolls) { _, scrolls in
                if scrolls { start = .now }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: text))
    }

    private var line: some View {
        Text(verbatim: text)
            .lineLimit(1)
    }

    static func pausesAnimation(in scenePhase: ScenePhase) -> Bool {
        // Control Center can leave the player visible while the scene is inactive.
        scenePhase == .background
    }

    private func marquee(width: CGFloat) -> some View {
        let gap: CGFloat = 28
        let travel = textWidth + gap
        let speed: CGFloat = 30
        let cycle = 1.25 + travel / speed
        return TimelineView(.animation(paused: Self.pausesAnimation(in: scenePhase))) { timeline in
            let elapsed = max(timeline.date.timeIntervalSince(start), 0)
            let position = max(CGFloat(elapsed).truncatingRemainder(dividingBy: cycle) - 1.25, 0) * speed
            HStack(spacing: gap) {
                line
                line
            }
            .fixedSize(horizontal: true, vertical: false)
            .offset(x: layoutDirection == .leftToRight ? -position : position)
            .frame(width: width, alignment: .leading)
            .mask {
                HStack(spacing: 0) {
                    Rectangle()
                    LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: min(width, 14))
                }
            }
        }
        // Refresh the animation schedule when the tab bar moves its accessory.
        .id(accessoryPlacement)
        .onChange(of: textWidth) { start = .now }
    }
}
