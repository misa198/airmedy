import SwiftUI

/// Shared by the tray panel and both mini-player control modes.
struct PlaybackButtons: View {
    let player: PlaybackModel
    let activeColor: Color
    let inactiveColor: Color
    let accessibilityPrefix: String

    var body: some View {
        let snapshot = player.snapshot
        let playing = snapshot.state == .playing
        return ZStack {
            control("tray.shuffle", symbol: "shuffle", size: 17, active: snapshot.shuffle, id: "shuffle", action: player.shuffle)
                .position(x: 40, y: 17)
            control("tray.previous_track", symbol: "backward.fill", size: 20, id: "previous", action: player.previous)
                .position(x: 100, y: 17)
            PlayPauseButton(playing: playing, color: activeColor, identifier: "\(accessibilityPrefix).control.playPause",
                           action: player.toggle)
                .position(x: 155, y: 17)
            control("tray.next_track", symbol: "forward.fill", size: 20, id: "next", action: player.next)
                .position(x: 210, y: 17)
            control(snapshot.repeatMode == .one ? "tray.repeat_one" : "tray.repeat",
                    symbol: snapshot.repeatMode == .one ? "repeat.1" : "repeat", size: 17,
                    active: snapshot.repeatMode != .off, id: "repeat") {
                player.repeatMode()
            }
            .position(x: 270, y: 17)
        }
        .frame(width: 310, height: 34)
    }

    private func control(_ label: LocalizedStringKey, symbol: String, size: CGFloat, active: Bool = true,
                         id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .medium))
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(active ? activeColor : inactiveColor)
        .help(Text(label))
        .accessibilityLabel(Text(label))
        .accessibilityAddTraits(active && (id == "shuffle" || id == "repeat") ? .isSelected : [])
        .accessibilityIdentifier("\(accessibilityPrefix).control.\(id)")
    }
}

private struct PlayPauseButton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let playing: Bool
    let color: Color
    let identifier: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ScalingPlayPauseIcon(progress: playing ? 1 : 0, color: color)
                .animation(reduceMotion ? nil : .timingCurve(0.33, 1, 0.68, 1, duration: 0.2), value: playing)
                .frame(width: 34, height: 34)
                .contentShape(Rectangle())
        }
        .buttonStyle(PlayPausePressStyle())
        .foregroundStyle(color)
        .help(Text(playing ? "tray.pause" : "tray.play"))
        .accessibilityLabel(Text(playing ? "tray.pause" : "tray.play"))
        .accessibilityIdentifier(identifier)
    }
}

private struct PlayPausePressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.82 : 1)
            .animation(reduceMotion ? nil : .timingCurve(0.4, 0, 0.2, 1, duration: configuration.isPressed ? 0.06 : 0.1),
                       value: configuration.isPressed)
    }
}

/// The play symbol shrinks and fades out while the pause symbol grows in.
struct ScalingPlayPauseIcon: View, Animatable {
    struct SymbolAppearance: Equatable {
        let scale: CGFloat
        let opacity: Double
    }

    var progress: CGFloat
    let color: Color

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    static func appearance(progress: CGFloat) -> (play: SymbolAppearance, pause: SymbolAppearance) {
        let p = min(1, max(0, progress))
        return (
            play: SymbolAppearance(scale: 1 - p * 0.48, opacity: Double(min(1, (1 - p) * 2))),
            pause: SymbolAppearance(scale: 0.52 + p * 0.48, opacity: Double(min(1, p * 2)))
        )
    }

    var body: some View {
        let symbols = Self.appearance(progress: progress)
        ZStack {
            Image(systemName: "play.fill")
                .scaleEffect(symbols.play.scale)
                .opacity(symbols.play.opacity)
            Image(systemName: "pause.fill")
                .scaleEffect(symbols.pause.scale)
                .opacity(symbols.pause.opacity)
        }
        .font(.system(size: 28, weight: .medium))
        .foregroundStyle(color)
        .accessibilityHidden(true)
    }
}
