import SwiftUI

struct MiniPlayerCompactControl: View {
    @Environment(\.themePalette) private var palette
    @Environment(\.locale) private var locale
    let player: PlaybackModel

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 12) {
                artwork
                VStack(alignment: .leading, spacing: 2) {
                    MarqueeText(text: player.snapshot.current?.title ?? String(localized: LocalizedStringResource("layout.player", locale: locale)),
                                font: .systemFont(ofSize: 14, weight: .medium), color: palette.text, fade: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("miniPlayer.title")
                    MarqueeText(text: player.snapshot.current?.rawArtistNames ?? String(localized: LocalizedStringResource("player.selectTrack", locale: locale)),
                                font: .systemFont(ofSize: 12), color: palette.muted, fade: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("miniPlayer.artist")
                }
                MiniPlayerFavoriteButton(player: player)
                    .foregroundStyle(palette.text)
            }
            .padding(.horizontal, 15)
            MiniPlayerPlaybackControls(player: player, horizontalPadding: 15)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 15)
        .frame(height: 155)
    }

    private var artwork: some View {
        Group {
            if let artwork = player.artwork {
                Image(nsImage: artwork).resizable().scaledToFill()
            } else {
                Image(systemName: "music.note")
                    .font(.system(size: 26))
                    .foregroundStyle(palette.muted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: 56, height: 56)
        .background(palette.surface)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(palette.text.opacity(0.15), lineWidth: 1))
        .accessibilityHidden(true)
    }
}
