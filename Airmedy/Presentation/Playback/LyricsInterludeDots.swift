import SwiftUI

struct LyricsInterludeDots: View {
    @Environment(\.themePalette) private var palette
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let gap: LyricsTimeline.Interlude
    let milliseconds: Double
    let isBrowsing: Bool
    let isDuet: Bool
    var sizeScale: Double = 1
    var rowOpacity: Double = 1

    private func foreground(_ opacity: Double) -> Color {
        if contrast == .increased && opacity < 1 { return palette.muted }
        return palette.text.opacity(opacity)
    }

    var body: some View {
        let dotSize: CGFloat = 9 * sizeScale
        let litScale: CGFloat = 1.15
        // Let the fullscreen row own distance fading, as it does for unsung karaoke text.
        let idleOpacity = min(1, 0.35 / max(rowOpacity, 0.001))
        return HStack(spacing: 8 * sizeScale) {
            ForEach(0..<LyricsTimeline.Interlude.dotCount, id: \.self) { index in
                let isLit = gap.isDotLit(index, at: milliseconds)
                Circle()
                    .fill(foreground(isBrowsing ? 1 : idleOpacity))
                    .overlay {
                        Circle().fill(foreground(1)).opacity(isLit ? 1 : 0)
                    }
                    .frame(width: dotSize, height: dotSize)
                    .scaleEffect(isLit ? litScale : 1)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.45), value: isLit)
            }
        }
        .padding(isDuet ? .trailing : .leading, (dotSize * (litScale - 1) / 2).rounded(.up))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("lyrics.interlude"))
    }
}
