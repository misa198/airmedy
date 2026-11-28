import SwiftUI

struct MiniPlayerPlaybackControls: View {
    @Environment(\.themePalette) private var palette
    let player: PlaybackModel
    var horizontalPadding: CGFloat = 20

    var body: some View {
        let buttonPalette = TrayPanelPalette(theme: palette.theme)
        VStack(spacing: 2) {
            VStack(spacing: 0) {
                AppSlider(value: Binding(
                    get: { player.seekPosition / max(1, Double(player.snapshot.current?.duration ?? 0)) },
                    set: { player.previewSeek($0 * Double(player.snapshot.current?.duration ?? 0)) }
                ), label: "tray.seek", onEditingChanged: player.editSeek)
                    .disabled((player.snapshot.current?.duration ?? 0) <= 0)
                    .accessibilityIdentifier("miniPlayer.progress")
                    .miniPlayerControlBounds()
                HStack {
                    Text(TrayRules.time(player.seekPosition))
                        .accessibilityIdentifier("miniPlayer.elapsed")
                    Spacer()
                    Text(TrayRules.time(Double(player.snapshot.current?.duration ?? 0)))
                        .accessibilityIdentifier("miniPlayer.duration")
                }
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(palette.muted)
            }
            .padding(.horizontal, horizontalPadding)
            PlaybackButtons(player: player, activeColor: buttonPalette.active, inactiveColor: buttonPalette.inactive,
                            accessibilityPrefix: "miniPlayer")
                .miniPlayerControlBounds()
        }
        .frame(maxWidth: .infinity)
    }
}
