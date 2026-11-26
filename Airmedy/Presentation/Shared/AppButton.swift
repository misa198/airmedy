import SwiftUI

struct AppButton: View {
    let title: LocalizedStringKey
    var systemImage: String? = nil
    var role: ButtonRole? = nil
    var prominent = false
    var fullWidth = false
    let action: () -> Void

    var body: some View {
        Button(role: role, action: action) {
            if let systemImage {
                Label(title, systemImage: systemImage)
                    .labelStyle(.titleAndIcon)
            } else {
                Text(title)
            }
        }
        .buttonStyle(Style(prominent: prominent, destructive: role == .destructive, fullWidth: fullWidth))
    }

    private struct Style: ButtonStyle {
        @Environment(\.themePalette) private var palette
        @Environment(\.isEnabled) private var isEnabled

        let prominent: Bool
        let destructive: Bool
        let fullWidth: Bool

        func makeBody(configuration: Configuration) -> some View {
            let shape = Capsule()
            configuration.label
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(prominent ? (destructive ? .white : palette.accentForeground) : palette.text)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 20)
                .frame(maxWidth: fullWidth ? .infinity : nil, alignment: .center)
                .frame(height: LiquidGlassInput.searchHeight)
                .background(prominent ? (destructive ? .red : palette.accent) : palette.text.opacity(0.08), in: shape)
                .contentShape(shape)
                .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.45)
        }
    }
}
