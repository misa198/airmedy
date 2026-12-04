import SwiftUI
import UIKit.UIGestureRecognizerSubclass

struct PlayerTransportButton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let control: TransportTapStyle.Control
    let iconSize: CGFloat
    var hitWidth = TransportTapStyle.hitSize
    var isPlaying = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            icon
                .font(.system(size: iconSize))
                .accessibilityHidden(true)
        }
        .buttonStyle(TransportTapStyle(control: control, iconSize: iconSize, hitWidth: hitWidth))
        .accessibilityLabel(Text(title))
    }

    @ViewBuilder
    private var icon: some View {
        switch control {
        case .playPause:
            ScalingPlayPauseIcon(progress: isPlaying ? 1 : 0)
                .animation(reduceMotion ? nil : .timingCurve(0.4, 0, 0.2, 1, duration: 0.32), value: isPlaying)
        case .previous:
            Image(systemName: "backward.fill")
        case .next:
            Image(systemName: "forward.fill")
        }
    }

    private var title: LocalizedStringResource {
        switch control {
        case .playPause: isPlaying ? "player_pause" : "player_play"
        case .previous: "player_previous"
        case .next: "player_next"
        }
    }
}

struct TransportTapStyle: PrimitiveButtonStyle {
    enum Control {
        case playPause, previous, next

        var skipDirection: CGFloat {
            switch self {
            case .playPause: 0
            case .previous: -1
            case .next: 1
            }
        }
    }

    static let hitSize: CGFloat = 44
    let control: Control
    let iconSize: CGFloat
    let hitWidth: CGFloat

    struct Release {
        let control: Control
        let iconSize: CGFloat
        let progress: CGFloat

        var rippleDiameter: CGFloat {
            let multiplier = control == .playPause ? 1.08 + 0.42 * progress : 1.34 + 0.38 * progress
            return iconSize * multiplier + 8
        }

        var rippleOpacity: Double { 0.14 * Double(1 - progress) }
        var outgoingOpacity: Double { Double(max(0, 1 - progress / 0.76)) }
        var incomingProgress: CGFloat { min(1, max(0, (progress - 0.28) / 0.72)) }
        var incomingOffset: CGFloat { -control.skipDirection * iconSize * 0.34 * (1 - incomingProgress) }
    }

    static func containsTap(at location: CGPoint, width: CGFloat = hitSize) -> Bool {
        CGRect(x: 0, y: 0, width: width, height: hitSize).contains(location)
    }

    static func isTapMovement(from start: CGPoint, to point: CGPoint) -> Bool {
        hypot(point.x - start.x, point.y - start.y) <= 10
    }

    func makeBody(configuration: Configuration) -> some View {
        TapTarget(configuration: configuration, control: control, iconSize: iconSize, hitWidth: hitWidth)
    }

    private struct TapTarget: View {
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var isPressed = false
        @State private var releaseProgress: CGFloat = 1

        let configuration: Configuration
        let control: Control
        let iconSize: CGFloat
        let hitWidth: CGFloat

        var body: some View {
            TransportButtonFeedback(
                label: configuration.label,
                control: control,
                iconSize: iconSize,
                isPressed: isEnabled && isPressed,
                progress: isEnabled && !reduceMotion ? releaseProgress : 1
            )
            .opacity(isEnabled ? 1 : 0.45)
            .frame(width: hitWidth, height: TransportTapStyle.hitSize)
            .contentShape(.interaction, .rect)
            .gesture(TransportTapGesture(hitWidth: hitWidth, onPress: updatePress, onTap: {
                if isEnabled { configuration.trigger() }
            }))
            .accessibilityAction {
                if isEnabled { configuration.trigger() }
            }
            .onChange(of: isEnabled) { _, enabled in
                if !enabled {
                    isPressed = false
                    releaseProgress = 1
                }
            }
        }

        private func updatePress(_ pressed: Bool) {
            guard isEnabled, isPressed != pressed else { return }
            isPressed = pressed
            if pressed {
                releaseProgress = 0
            } else {
                withAnimation(reduceMotion ? nil : .timingCurve(0.4, 0, 0.2, 1, duration: control == .playPause ? 0.3 : 0.62)) {
                    releaseProgress = 1
                }
            }
        }
    }
}

private struct TransportButtonFeedback<Label: View>: View, Animatable {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let label: Label
    let control: TransportTapStyle.Control
    let iconSize: CGFloat
    let isPressed: Bool
    var progress: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        let release = TransportTapStyle.Release(control: control, iconSize: iconSize, progress: isPressed ? 0 : progress)
        let playPause = control == .playPause
        ZStack {
            Circle()
                .fill(.foreground)
                .frame(width: release.rippleDiameter, height: release.rippleDiameter)
                .opacity(isPressed ? (playPause ? 0.10 : 0.11) : release.rippleOpacity)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            label
                .modifier(PlayPausePressFeedback(
                    isPressed: isPressed && !reduceMotion,
                    pressedScale: playPause ? 0.82 : 0.68,
                    pressDuration: playPause ? 0.12 : 0.17
                ))
                .opacity(playPause || reduceMotion ? 1 : release.outgoingOpacity)
                .overlay {
                    if !playPause && !reduceMotion {
                        label
                            .scaleEffect(0.48 + 0.52 * release.incomingProgress)
                            .offset(x: release.incomingOffset)
                            .opacity(Double(release.incomingProgress))
                            .clipped()
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
        }
    }
}

private struct TransportTapGesture: UIGestureRecognizerRepresentable {
    let hitWidth: CGFloat
    let onPress: (Bool) -> Void
    let onTap: () -> Void

    func makeUIGestureRecognizer(context: Context) -> Recognizer {
        Recognizer()
    }

    func updateUIGestureRecognizer(_ recognizer: Recognizer, context: Context) {
        let converter = context.converter
        recognizer.contains = { TransportTapStyle.containsTap(at: converter.convert(globalPoint: $0), width: hitWidth) }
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
    let pressedScale: CGFloat
    let pressDuration: Double

    func body(content: Content) -> some View {
        content
            .scaleEffect(reduceMotion ? (isPressed ? pressedScale : 1) : scale)
            .onChange(of: isPressed) { _, pressed in
                // Start outside the native button's press transaction.
                withAnimation(reduceMotion ? nil : .timingCurve(0.4, 0, 0.2, 1, duration: pressed ? pressDuration : 0.22)) {
                    scale = pressed ? pressedScale : 1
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
            play: SymbolAppearance(scale: 1 - p * 0.48, opacity: Double(1 - p)),
            pause: SymbolAppearance(scale: 0.52 + p * 0.48, opacity: Double(p))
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
