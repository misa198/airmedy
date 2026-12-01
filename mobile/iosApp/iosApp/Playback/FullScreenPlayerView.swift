import SwiftUI

/// Placeholder full screen player.
///
/// Presented as a full screen cover with a zoom transition from the mini
/// player; dragging down dismisses it interactively. Only the layout exists
/// for now: artwork, metadata, progress, transport, volume, and secondary
/// actions are static placeholders and every control except Close is disabled.
struct FullScreenPlayerView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            grabber
            Spacer(minLength: 16)
            artwork
                .layoutPriority(-1)
            Spacer(minLength: 24)
            VStack(spacing: 24) {
                metadata
                progress
                transport
                volume
                secondaryActions
            }
            .disabled(true)
        }
        .padding(.horizontal, 28)
        .padding(.bottom, 8)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(.white)
        .background { FullScreenPlayerBackdrop().ignoresSafeArea() }
        .environment(\.colorScheme, .dark)
        .accessibilityIdentifier("fullScreenPlayer")
    }

    // MARK: Sections

    private var grabber: some View {
        Button { dismiss() } label: {
            Capsule()
                .fill(.white.opacity(0.4))
                .frame(width: 40, height: 5)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("close"))
        .accessibilityIdentifier("fullScreenPlayer.close")
    }

    private var artwork: some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(.white.opacity(0.12))
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                Image(systemName: "music.note")
                    .font(.system(size: 72, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.35))
            }
            .shadow(color: .black.opacity(0.35), radius: 24, y: 12)
            .frame(maxWidth: .infinity)
            .accessibilityHidden(true)
    }

    private var metadata: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("mini_player_not_playing")
                    .font(.title3.weight(.semibold))
                    .lineLimit(1)
                placeholderBar(width: 120, height: 14)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            circleButton("heart", label: "player_heart")
            circleButton("ellipsis", label: "player_more")
        }
    }

    private var progress: some View {
        VStack(spacing: 6) {
            Capsule()
                .fill(.white.opacity(0.2))
                .frame(height: 6)
            HStack {
                Text(verbatim: "--:--")
                Spacer()
                Text(verbatim: "--:--")
            }
            .font(.caption2.monospacedDigit().weight(.medium))
            .foregroundStyle(.white.opacity(0.6))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("player_seek"))
    }

    private var transport: some View {
        HStack {
            transportButton("backward.fill", size: 30, label: "player_previous")
            Spacer()
            transportButton("play.fill", size: 44, label: "player_play")
            Spacer()
            transportButton("forward.fill", size: 30, label: "player_next")
        }
        .padding(.horizontal, 24)
    }

    private var volume: some View {
        HStack(spacing: 12) {
            Image(systemName: "speaker.fill")
            Capsule()
                .fill(.white.opacity(0.2))
                .frame(height: 6)
            Image(systemName: "speaker.wave.3.fill")
        }
        .font(.caption)
        .foregroundStyle(.white.opacity(0.6))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("player_volume"))
    }

    private var secondaryActions: some View {
        HStack {
            iconButton("quote.bubble", label: "player_lyrics")
            Spacer()
            iconButton("airplay.audio", label: "player_cast")
            Spacer()
            iconButton("list.bullet", label: "player_queue")
        }
        .padding(.horizontal, 32)
    }

    // MARK: Building blocks

    private func placeholderBar(width: CGFloat, height: CGFloat) -> some View {
        Capsule()
            .fill(.white.opacity(0.18))
            .frame(width: width, height: height)
            .accessibilityHidden(true)
    }

    private func transportButton(_ symbol: String, size: CGFloat, label: LocalizedStringResource) -> some View {
        Button {} label: {
            Image(systemName: symbol)
                .font(.system(size: size))
                .frame(width: 64, height: 64)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(label))
    }

    private func circleButton(_ symbol: String, label: LocalizedStringResource) -> some View {
        Button {} label: {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .frame(width: 32, height: 32)
                .background(.white.opacity(0.15), in: .circle)
                .frame(width: 44, height: 44)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(label))
    }

    private func iconButton(_ symbol: String, label: LocalizedStringResource) -> some View {
        Button {} label: {
            Image(systemName: symbol)
                .font(.title3)
                .frame(width: 44, height: 44)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white.opacity(0.7))
        .accessibilityLabel(Text(label))
    }
}

/// The player's background. The shell also shows it behind the cover while the
/// player is presented, so the zoom transition's rounded corners blend into an
/// identical backdrop instead of exposing the light tab content.
struct FullScreenPlayerBackdrop: View {
    var body: some View {
        LinearGradient(
            colors: [Color(white: 0.28), Color(white: 0.12)],
            startPoint: .top,
            endPoint: .bottom
        )
    }
}

#Preview {
    FullScreenPlayerView()
}
