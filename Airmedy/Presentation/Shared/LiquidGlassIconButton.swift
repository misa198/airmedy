import SwiftUI

struct LiquidGlassIconButton: View {
    let title: LocalizedStringKey
    let systemImage: String
    var size = LiquidGlassInput.searchHeight
    var iconSize: CGFloat = 14
    var isSelected = false
    var selectionInset: CGFloat = 2
    let action: () -> Void

    var body: some View {
        Button(title, systemImage: systemImage, action: action)
            .labelStyle(.iconOnly)
            .buttonStyle(IconStyle(size: size, iconSize: iconSize, isSelected: isSelected, selectionInset: selectionInset))
    }

    private struct IconStyle: ButtonStyle {
        @Environment(\.themePalette) private var palette
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        let size: CGFloat
        let iconSize: CGFloat
        let isSelected: Bool
        let selectionInset: CGFloat

        func makeBody(configuration: Configuration) -> some View {
            let foreground = isSelected ? Color.black : palette.text
            configuration.label
                .font(.system(size: iconSize, weight: .medium))
                .foregroundStyle(foreground)
                .tint(foreground)
                .frame(width: size, height: size)
                .background {
                    Circle().fill(.white)
                        .padding(selectionInset)
                        .scaleEffect(isSelected ? 1 : 0.01)
                        .opacity(isSelected ? 1 : 0)
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: isSelected)
                }
                .contentShape(Circle())
                .glassEffect(.regular.interactive(), in: Circle())
        }
    }
}
