import SwiftUI

struct PlayerSlider: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection
    @State private var touchStartX: CGFloat = 0
    @State private var drag: Drag?

    let value: Double
    let upperBound: Double
    let step: Double
    let hitHeight: CGFloat
    let label: LocalizedStringResource
    @Binding var preview: Double?
    let valueText: (Double) -> Text
    let pressProgress: Double
    let onInteractionChange: (Bool) -> Void
    var onDrag: ((Double) -> Void)? = nil
    let onCommit: (Double) -> Void

    var body: some View {
        let displayedValue = clamped(preview ?? value)
        GeometryReader { proxy in
            let fraction = upperBound > 0 ? displayedValue / upperBound : 0
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.18))
                Capsule()
                    .fill(.white)
                    .frame(width: proxy.size.width * fraction)
                    .animation(reduceMotion ? nil : .smooth(duration: 0.12), value: fraction)
                    .opacity(0.8 + pressProgress * 0.2)
            }
            .frame(width: proxy.size.width, height: 9, alignment: .leading)
            .clipShape(.capsule)
            .scaleEffect(x: 1 + pressProgress * 0.03, y: 0.8 + pressProgress * 0.2)
            .frame(maxHeight: .infinity)
            .contentShape(.rect)
            .gesture(SliderTouch { state, x in
                handleTouch(state, x: x, width: proxy.size.width)
            })
        }
        .frame(height: hitHeight)
        .disabled(upperBound <= 0)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(label))
        .accessibilityValue(valueText(displayedValue))
        .accessibilityAdjustableAction { direction in
            guard upperBound > 0 else { return }
            let adjusted: Double
            switch direction {
            case .increment: adjusted = clamped(displayedValue + step)
            case .decrement: adjusted = clamped(displayedValue - step)
            @unknown default: return
            }
            if adjusted != displayedValue { onCommit(adjusted) }
        }
    }

    private func handleTouch(_ state: UIGestureRecognizer.State, x: CGFloat, width: CGFloat) {
        switch state {
        case .began:
            guard upperBound > 0 else { return }
            touchStartX = x
            drag = Drag(origin: clamped(value))
            onInteractionChange(true)
        case .changed:
            let translation = x - touchStartX
            let distance = layoutDirection == .rightToLeft ? -translation : translation
            if let target = drag?.update(distance: distance, width: width, upperBound: upperBound), target != preview {
                preview = target
                onDrag?(target)
            }
        case .ended:
            if onDrag == nil, let preview, preview != drag?.origin { onCommit(preview) }
            finishDrag()
        case .cancelled, .failed:
            finishDrag()
        default:
            break
        }
    }

    private func finishDrag() {
        drag = nil
        preview = nil
        onInteractionChange(false)
    }

    private func clamped(_ value: Double) -> Double {
        min(max(value, 0), upperBound)
    }

    struct Drag {
        let origin: Double
        private var hasMoved = false

        init(origin: Double) {
            self.origin = origin
        }

        mutating func update(distance: CGFloat, width: CGFloat, upperBound: Double) -> Double? {
            guard width > 0, upperBound > 0, hasMoved || abs(distance) >= 3 else { return nil }
            hasMoved = true
            return min(max(origin + distance / width * upperBound, 0), upperBound)
        }
    }
}

private struct SliderTouch: UIGestureRecognizerRepresentable {
    let onEvent: (UIGestureRecognizer.State, CGFloat) -> Void

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let recognizer = UILongPressGestureRecognizer()
        recognizer.minimumPressDuration = 0
        recognizer.allowableMovement = .greatestFiniteMagnitude
        return recognizer
    }

    func handleUIGestureRecognizerAction(_ recognizer: UILongPressGestureRecognizer, context: Context) {
        onEvent(recognizer.state, recognizer.location(in: nil).x)
    }
}

/// One timeline drives the feedback independently of the slider's live value.
struct PlayerSliderInteraction<Content: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var press = PlayerSliderPress()
    @State private var isAnimating = false

    @ViewBuilder let content: (Double, @escaping (Bool) -> Void) -> Content

    var body: some View {
        TimelineView(.animation(paused: !isAnimating || reduceMotion)) { context in
            content(isAnimating && !reduceMotion ? press.progress(at: context.date) : press.target) { isPressed in
                let target = isPressed ? 1.0 : 0.0
                guard target != press.target else { return }
                press.move(to: target, at: .now)
                isAnimating = !reduceMotion
            }
        }
        .task(id: press.startDate) { [startDate = press.startDate] in
            guard isAnimating else { return }
            do {
                try await Task.sleep(for: .seconds(PlayerSliderPress.duration))
            } catch {
                return
            }
            guard !Task.isCancelled, press.startDate == startDate else { return }
            isAnimating = false
        }
    }
}

struct PlayerSliderPress {
    static let duration = 0.22
    private var start = 0.0
    private(set) var startDate = Date.distantPast
    private(set) var target = 0.0

    mutating func move(to newTarget: Double, at date: Date) {
        guard newTarget != target else { return }
        start = progress(at: date)
        startDate = date
        target = newTarget
    }

    func progress(at date: Date) -> Double {
        let fraction = date.timeIntervalSince(startDate) / Self.duration
        guard fraction > 0 else { return start }
        guard fraction < 1 else { return target }
        let eased = fraction * fraction * (3 - 2 * fraction)
        return start + (target - start) * eased
    }
}

struct PlayerSliderFeedback: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection

    let progress: Double
    let edge: HorizontalEdge
    var verticalOffset: CGFloat = 0

    func body(content: Content) -> some View {
        let movement = reduceMotion ? 0 : progress
        let isLeft = (edge == .leading) == (layoutDirection == .leftToRight)

        content
            .foregroundStyle(.white)
            .opacity(0.6 + progress * 0.4)
            .scaleEffect(x: 1 + movement * 0.06, y: 1 + movement * 0.12)
            .offset(x: (isLeft ? -4 : 4) * movement, y: verticalOffset * movement)
    }
}
