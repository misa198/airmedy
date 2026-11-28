import SwiftUI

struct EmptyPlaceholder: View {
    @Environment(\.themePalette) private var palette
    let systemImage: String
    let message: LocalizedStringKey

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: systemImage)
                .font(.system(size: 36, weight: .light))
                .accessibilityHidden(true)
            Text(message)
                .font(.callout)
        }
        .multilineTextAlignment(.center)
        .foregroundStyle(palette.muted)
        .padding(24)
        .frame(maxWidth: .infinity)
    }
}
