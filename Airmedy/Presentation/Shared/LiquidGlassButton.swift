import SwiftUI

struct LiquidGlassButton: View {
    @Environment(\.themePalette) private var palette
    @Environment(\.isEnabled) private var isEnabled

    let title: LocalizedStringKey
    let systemImage: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(palette.background)
                .padding(.horizontal, 16)
                .frame(height: LiquidGlassInput.searchHeight)
                .contentShape(Capsule())
                .glassEffect(.regular.tint(palette.text).interactive(isEnabled), in: Capsule())
        }
        .buttonStyle(.plain)
    }
}
