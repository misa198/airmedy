import SwiftUI

struct DiscCard: View {
    let title: String
    let subtitle: String
    let artworkURL: URL?

    @Environment(\.airmedyColors) private var colors

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ArtworkCard(url: artworkURL)
                .accessibilityHidden(true)

            Text(title)
                .font(.body.bold())
                .foregroundStyle(colors.textMain)
                .padding(.top, 8)
                .padding(.horizontal, 2)

            Text(subtitle)
                .font(.subheadline)
                .foregroundStyle(colors.textMuted)
                .padding(.top, 2)
                .padding(.horizontal, 2)
        }
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }
}
