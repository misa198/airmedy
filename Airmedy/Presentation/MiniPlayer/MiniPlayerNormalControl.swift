import SwiftUI

struct MiniPlayerNormalControl: View {
    @Environment(\.themePalette) private var palette
    @Environment(\.locale) private var locale
    let player: PlaybackModel
    let showsOverlay: Bool

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                palette.background
                if let artwork = player.artwork {
                    Image(nsImage: artwork)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                        .accessibilityHidden(true)
                } else {
                    Image(systemName: "music.note")
                        .font(.system(size: 56))
                        .foregroundStyle(palette.muted)
                        .accessibilityHidden(true)
                }

                if showsOverlay {
                    ZStack(alignment: .bottom) {
                        LinearGradient(stops: [
                            .init(color: .clear, location: 0),
                            .init(color: .black.opacity(0.55), location: 0.45),
                            .init(color: .black.opacity(0.9), location: 1)
                        ], startPoint: .top, endPoint: .bottom)
                        .allowsHitTesting(false)

                        VStack(spacing: 12) {
                            metadata
                                .padding(.horizontal, 20)
                            MiniPlayerPlaybackControls(player: player)
                        }
                        .padding(.bottom, 16)
                        .environment(\.themePalette, ThemePalette(theme: .black))
                    }
                    .transition(.opacity)
                    // Keep the departing overlay above artwork until its fade finishes.
                    .zIndex(1)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipped()
        }
        .contentShape(Rectangle())
    }

    private var metadata: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                MarqueeText(text: player.snapshot.current?.title ?? String(localized: LocalizedStringResource("layout.player", locale: locale)),
                            font: .systemFont(ofSize: 16, weight: .semibold), color: .white, fade: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("miniPlayer.title")
                MarqueeText(text: player.snapshot.current?.rawArtistNames ?? String(localized: LocalizedStringResource("player.selectTrack", locale: locale)),
                            font: .systemFont(ofSize: 12), color: .white.opacity(0.8), fade: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("miniPlayer.artist")
            }
            MiniPlayerFavoriteButton(player: player)
                .foregroundStyle(.white)
        }
    }

}
