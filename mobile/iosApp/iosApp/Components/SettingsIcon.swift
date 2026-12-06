import SwiftUI

struct SettingsIcon<Content: View>: View {
    @Environment(\.airmedyColors) private var colors
    var size: CGFloat = 28
    let tint: Color
    @ViewBuilder var content: Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)

        content
            .font(.system(size: size * 0.48, weight: .regular))
            .imageScale(.medium)
            .symbolRenderingMode(.monochrome)
            .foregroundStyle(colors.onPrimary)
            .shadow(color: .black.opacity(0.22), radius: size * 0.025, y: size * 0.025)
            .frame(width: size, height: size)
            .background {
                shape.fill(
                    LinearGradient(
                        colors: [tint.mix(with: .white, by: 0.035), tint.mix(with: .black, by: 0.035)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            }
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(
                    LinearGradient(
                        colors: [.white.opacity(0.32), .clear, .black.opacity(0.16)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.5
                )
                .allowsHitTesting(false)
            }
            .accessibilityHidden(true)
    }
}

extension SettingsIcon where Content == Image {
    init(systemName: String, size: CGFloat = 28, tint: Color) {
        self.init(size: size, tint: tint) { Image(systemName: systemName) }
    }
}
