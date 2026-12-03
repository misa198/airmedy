import SwiftUI

enum LibraryDetailLayout {
    static let artworkWidth: CGFloat = 340
    static let horizontalPadding: CGFloat = 24
    static let titleFont = Font.title2.bold()
    static let subtitleFont = Font.callout.weight(.regular)
}

struct LibraryDetailHero<Artwork: View, MenuContent: View>: View {
    @Environment(\.airmedyColors) private var colors
    @Environment(\.locale) private var locale
    @Environment(PlaybackModel.self) private var playback: PlaybackModel?

    let title: Text
    var subtitle: String? = nil
    var year = 0
    let trackIDs: [String]
    let duration: Int
    var showsMenuWhenEmpty = false
    @ViewBuilder let artwork: () -> Artwork
    @ViewBuilder let menu: () -> MenuContent

    private var metadata: String {
        let count = String(localized: "\(trackIDs.count) tracks", locale: locale)
        let time = LibraryAlbum.durationText(duration, locale: locale)
        return (year > 0 ? [String(year), count, time] : [count, time]).joined(separator: " · ")
    }

    var body: some View {
        VStack(spacing: 8) {
            artwork()
                .frame(maxWidth: LibraryDetailLayout.artworkWidth)
                .padding(.bottom, 8)
                .accessibilityHidden(true)
            title
                .font(LibraryDetailLayout.titleFont)
                .lineLimit(2)
                .foregroundStyle(colors.textMain)
                .accessibilityAddTraits(.isHeader)
            if let subtitle {
                Text(subtitle)
                    .font(LibraryDetailLayout.subtitleFont)
                    .lineLimit(1)
                    .foregroundStyle(colors.textMuted)
            }
            Text(metadata)
                .font(.subheadline)
                .foregroundStyle(colors.textMuted)

            HStack(spacing: 16) {
                Button { playback?.shuffle(trackIDs) } label: {
                    circleAction("player_shuffle", symbol: "shuffle")
                }
                .disabled(playback == nil || trackIDs.isEmpty)
                Button { playback?.play(trackIDs) } label: {
                    Label("player_play", systemImage: "play.fill")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(colors.background)
                        .padding(.horizontal, 32)
                        .frame(minHeight: 48)
                        .background(colors.textMain, in: .capsule)
                        .contentShape(.capsule)
                }
                .disabled(playback == nil || trackIDs.isEmpty)
                Menu(content: menu) {
                    circleAction("album_row_more_options", symbol: "ellipsis")
                }
                .menuStyle(.borderlessButton)
                .menuOrder(.fixed)
                .tint(colors.textMain)
                .disabled(trackIDs.isEmpty && !showsMenuWhenEmpty)
                .accessibilityLabel(Text("album_row_more_options"))
            }
            .buttonStyle(.plain)
            .padding(.top, 8)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.bottom, 24)
    }

    private func circleAction(_ title: LocalizedStringResource, symbol: String) -> some View {
        Label(title, systemImage: symbol)
            .labelStyle(.iconOnly)
            .font(.body.weight(.semibold))
            .foregroundStyle(colors.textMain)
            .frame(width: 44, height: 44)
            .background(colors.glassElevated, in: .circle)
            .overlay { Circle().strokeBorder(colors.borderGlass) }
            .contentShape(.circle)
    }
}

struct LibraryDetailArtworkBackdrop: View {
    @Environment(\.airmedyColors) private var colors

    let url: URL?

    var body: some View {
        if let url {
            Rectangle()
                .fill(colors.background)
                .overlay {
                    LocalArtworkImage(url: url, maxPixelSize: 32) { Color.clear }
                        .blur(radius: 48)
                        .opacity(0.45)
                }
                .clipped()
                .mask { LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom) }
                .frame(height: 360)
                .ignoresSafeArea(edges: .top)
                .accessibilityHidden(true)
                .allowsHitTesting(false)
        }
    }
}
