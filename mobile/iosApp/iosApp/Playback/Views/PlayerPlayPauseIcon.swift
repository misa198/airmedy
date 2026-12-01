import SwiftUI

struct PlayerPlayPauseIcon: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isPlaying: Bool

    var body: some View {
        ScalingPlayPauseIcon(progress: isPlaying ? 1 : 0)
            .animation(reduceMotion ? nil : .timingCurve(0.33, 1, 0.68, 1, duration: 0.2), value: isPlaying)
            .accessibilityHidden(true)
    }
}

struct PlayPausePressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.modifier(PlayPausePressFeedback(isPressed: configuration.isPressed))
    }
}

private struct PlayPausePressFeedback: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var scale: CGFloat = 1
    let isPressed: Bool

    func body(content: Content) -> some View {
        content
            .scaleEffect(reduceMotion ? (isPressed ? 0.82 : 1) : scale)
            .onChange(of: isPressed) { _, pressed in
                // Start outside the native button's press transaction.
                withAnimation(reduceMotion ? nil : .timingCurve(0.4, 0, 0.2, 1, duration: pressed ? 0.06 : 0.1)) {
                    scale = pressed ? 0.82 : 1
                }
            }
    }
}

struct ScalingPlayPauseIcon: View, Animatable {
    struct SymbolAppearance: Equatable {
        let scale: CGFloat
        let opacity: Double
    }

    var progress: CGFloat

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
    }
}
