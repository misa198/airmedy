import SwiftUI

struct LiquidGlassButtonGroup<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 0) {
            content
        }
        .buttonStyle(GroupIconStyle())
        .padding(2)
        .glassEffect( in: Capsule())
    }

    private struct GroupIconStyle: ButtonStyle {
        @Environment(\.themePalette) private var palette

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .labelStyle(.iconOnly)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(palette.text)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
                .opacity(configuration.isPressed ? 0.5 : 1)
        }
    }
}
