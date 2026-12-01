import SwiftUI

/// The mini player rendered in the tab bar's bottom accessory.
///
/// The system places it above the tab bar (`.expanded`) or inline beside the
/// minimized tab bar (`.inline`); the layout adapts to that placement.
/// Tapping the track area opens the full screen player.
struct MiniPlayerView: View {
    var onExpand: () -> Void = {}

    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    @Environment(PlaybackModel.self) private var playback: PlaybackModel?

    var body: some View {
        HStack(spacing: 4) {
            Button(action: onExpand) {
                HStack(spacing: 12) {
                    artwork
                    VStack(alignment: .leading, spacing: 0) {
                        if let item = playback?.item {
                            Text(verbatim: item.title)
                                .font(.subheadline.weight(.medium))
                            if placement != .inline {
                                Text(verbatim: item.artist)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            Text("mini_player_not_playing")
                                .font(.subheadline.weight(.medium))
                        }
                    }
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: .infinity)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityHint(Text("full_screen_player"))
            .accessibilityIdentifier("miniPlayer.expand")

            controls
        }
        .padding(.horizontal, 12)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("miniPlayer")
    }

    private var artwork: some View {
        LocalArtworkImage(url: playback?.item?.artworkURL, maxPixelSize: 96, retainsArtworkWhileLoading: true) {
            ZStack {
                Rectangle().fill(.quaternary)
                Image(systemName: "music.note")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 30, height: 30)
        .clipShape(.rect(cornerRadius: 6, style: .continuous))
        .accessibilityHidden(true)
    }

    private var controls: some View {
        HStack(spacing: 4) {
            Button {
                playback?.togglePlayPause()
            } label: {
                PlayerPlayPauseIcon(isPlaying: playback?.isPlaying == true)
                    .frame(width: 36, height: 36)
                    .contentShape(.rect)
            }
            .buttonStyle(PlayPausePressStyle())
            .accessibilityLabel(playback?.isPlaying == true ? Text("player_pause") : Text("player_play"))
            .accessibilityIdentifier("miniPlayer.playPause")

            if placement != .inline {
                Button {
                    playback?.next()
                } label: {
                    Image(systemName: "forward.fill")
                        .frame(width: 36, height: 36)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("player_next"))
                .accessibilityIdentifier("miniPlayer.next")
            }
        }
        .font(.body)
        .disabled(playback?.hasItem != true)
    }
}

#Preview {
    TabView {
        Tab("Home", systemImage: "house") { Color.clear }
    }
    .tabViewBottomAccessory { MiniPlayerView() }
}
