import SwiftUI

/// Placeholder mini player rendered in the tab bar's bottom accessory.
///
/// The system places it above the tab bar (`.expanded`) or inline beside the
/// minimized tab bar (`.inline`); the layout adapts to that placement.
/// Tapping the track area opens the full screen player. Playback is not wired
/// yet, so transport controls are disabled.
struct MiniPlayerView: View {
    var onExpand: () -> Void = {}

    @Environment(\.tabViewBottomAccessoryPlacement) private var placement

    var body: some View {
        HStack(spacing: 4) {
            Button(action: onExpand) {
                HStack(spacing: 12) {
                    artwork
                    Text("mini_player_not_playing")
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: .infinity)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("mini_player_not_playing"))
            .accessibilityHint(Text("full_screen_player"))
            .accessibilityIdentifier("miniPlayer.expand")

            controls
        }
        .padding(.horizontal, 12)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("miniPlayer")
    }

    private var artwork: some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(.quaternary)
            .frame(width: 30, height: 30)
            .overlay {
                Image(systemName: "music.note")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .accessibilityHidden(true)
    }

    private var controls: some View {
        HStack(spacing: 4) {
            Button {} label: {
                Image(systemName: "play.fill")
                    .frame(width: 36, height: 36)
            }
            .accessibilityLabel(Text("player_play"))

            if placement != .inline {
                Button {} label: {
                    Image(systemName: "forward.fill")
                        .frame(width: 36, height: 36)
                }
                .accessibilityLabel(Text("player_next"))
            }
        }
        .font(.body)
        .buttonStyle(.plain)
        .disabled(true)
    }
}

#Preview {
    TabView {
        Tab("Home", systemImage: "house") { Color.clear }
    }
    .tabViewBottomAccessory { MiniPlayerView() }
}
