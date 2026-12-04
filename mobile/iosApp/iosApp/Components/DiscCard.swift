import SwiftUI

struct DiscCard: View {
    let title: String
    let subtitle: String
    let artworkURL: URL?
    var placeholderSymbol = "music.note"
    var isCircular = false

    @Environment(\.airmedyColors) private var colors

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ArtworkCard(url: artworkURL, placeholderSymbol: placeholderSymbol, isCircular: isCircular)
                .accessibilityHidden(true)

            Text(title)
                .font(.body.bold())
                .foregroundStyle(colors.textMain)
                .padding(.top, 8)
                .padding(.horizontal, 2)

            if !subtitle.isEmpty {
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(colors.textMuted)
                    .padding(.top, 2)
                    .padding(.horizontal, 2)
            }
        }
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }
}

struct DiscCardMenuPreview<Cover: View>: View {
    let title: Text
    var subtitle = ""
    @ViewBuilder let artwork: () -> Cover

    @Environment(\.airmedyColors) private var colors

    var body: some View {
        HStack(spacing: 16) {
            artwork()
                .frame(width: 88, height: 88)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                title
                    .font(.headline)
                    .foregroundStyle(colors.textMain)
                    .lineLimit(2)

                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(colors.textMuted)
                        .lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16)
        .frame(width: 264)
        .background(colors.card, in: .rect(cornerRadius: 36))
        .accessibilityElement(children: .combine)
    }
}

extension DiscCardMenuPreview where Cover == ArtworkCard {
    init(title: String, subtitle: String, artworkURL: URL?) {
        self.init(title: Text(title), subtitle: subtitle) {
            ArtworkCard(url: artworkURL, cornerRadius: 16)
        }
    }
}
