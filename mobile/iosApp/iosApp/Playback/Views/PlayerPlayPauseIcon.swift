import SwiftUI
import UIKit.UIGestureRecognizerSubclass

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

struct TransportTapStyle: PrimitiveButtonStyle {
    static let hitSize: CGFloat = 44
    var showsPressFeedback = false

    static func containsTap(at location: CGPoint) -> Bool {
        CGRect(x: 0, y: 0, width: hitSize, height: hitSize).contains(location)
    }

    static func isTapMovement(from start: CGPoint, to point: CGPoint) -> Bool {
        hypot(point.x - start.x, point.y - start.y) <= 10
    }

    func makeBody(configuration: Configuration) -> some View {
        TapTarget(configuration: configuration, showsPressFeedback: showsPressFeedback)
            .frame(minWidth: 44, maxWidth: 64)
    }

    private struct TapTarget: View {
        @Environment(\.isEnabled) private var isEnabled
        @State private var isPressed = false

        let configuration: Configuration
        let showsPressFeedback: Bool

        var body: some View {
            configuration.label
                .modifier(PlayPausePressFeedback(isPressed: showsPressFeedback && isPressed))
                .frame(width: TransportTapStyle.hitSize, height: TransportTapStyle.hitSize)
                .contentShape(.interaction, .rect)
                .gesture(TransportTapGesture(onPress: { pressed in
                    if showsPressFeedback { isPressed = pressed }
                }, onTap: {
                    if isEnabled { configuration.trigger() }
                }))
                .accessibilityAction {
                    if isEnabled { configuration.trigger() }
                }
        }
    }
}

private struct TransportTapGesture: UIGestureRecognizerRepresentable {
    let onPress: (Bool) -> Void
    let onTap: () -> Void

    func makeUIGestureRecognizer(context: Context) -> Recognizer {
        Recognizer()
    }

    func updateUIGestureRecognizer(_ recognizer: Recognizer, context: Context) {
        let converter = context.converter
        recognizer.contains = { TransportTapStyle.containsTap(at: converter.convert(globalPoint: $0)) }
        recognizer.onPress = onPress
    }

    func handleUIGestureRecognizerAction(_ recognizer: Recognizer, context: Context) {
        if recognizer.state == .ended { onTap() }
    }

    final class Recognizer: UIGestureRecognizer {
        var contains: (CGPoint) -> Bool = { _ in false }
        var onPress: (Bool) -> Void = { _ in }
        private var start: CGPoint?

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            guard start == nil, touches.count == 1, let touch = touches.first else {
                state = .failed
                return
            }
            let point = touch.location(in: nil)
            guard contains(point) else {
                state = .failed
                return
            }
            start = point
            onPress(true)
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
            if !isTap(touches) { state = .failed }
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
            state = isTap(touches) ? .ended : .failed
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
            state = .failed
        }

        override func reset() {
            super.reset()
            if start != nil { onPress(false) }
            start = nil
        }

        private func isTap(_ touches: Set<UITouch>) -> Bool {
            guard let start, let point = touches.first?.location(in: nil) else { return false }
            return contains(point) && TransportTapStyle.isTapMovement(from: start, to: point)
        }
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
