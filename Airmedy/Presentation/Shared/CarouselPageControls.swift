import SwiftUI

/// Previous / next page buttons for paged sections (desktop `SearchSection.vue` and Home carousels).
/// Hidden when there is a single page; each button is disabled at its edge.
struct CarouselPageControls: View {
    let page: Int
    let pageCount: Int
    let change: (Int) -> Void

    var body: some View {
        HStack(spacing: 8) {
            if pageCount > 1 {
                button("common.back", symbol: "chevron.left") { change(page - 1) }
                    .disabled(page == 0)
                button("common.forward", symbol: "chevron.right") { change(page + 1) }
                    .disabled(page >= pageCount - 1)
            }
        }
    }

    private func button(_ title: LocalizedStringKey, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .labelStyle(.iconOnly)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 36, height: 36)
        }
        .buttonStyle(CarouselButtonStyle())
        .help(Text(title))
    }
}

struct CarouselButtonStyle: ButtonStyle {
    @Environment(\.themePalette) private var palette
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.isFocused) private var isFocused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false
    var accentOnHover = false

    func makeBody(configuration: Configuration) -> some View {
        let active = isEnabled && (hovered || configuration.isPressed)
        let highlighted = active && accentOnHover
        configuration.label
            .foregroundStyle(highlighted ? palette.accentForeground : palette.text)
            .background(highlighted ? palette.accent : palette.text.opacity(active ? 0.10 : 0.05), in: Capsule())
            .overlay { Capsule().strokeBorder(palette.accent, lineWidth: isFocused && isEnabled ? 2 : 0) }
            .contentShape(Capsule())
            .opacity(isEnabled ? 1 : 0.20)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: active)
            .onHover { hovered = $0 }
    }
}
