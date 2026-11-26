import AppKit
import SwiftUI

struct AppSlider: NSViewRepresentable {
    @Environment(\.locale) private var locale
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.themePalette) private var palette
    @Binding var value: Double
    var range: ClosedRange<Double> = 0...1
    var step: Double? = nil
    var allowsScrollWheel = false
    var label: LocalizedStringResource = "Playback position"
    var foreground: Color? = nil
    var onEditingChanged: (Bool) -> Void = { _ in }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> Control {
        let slider = Control()
        slider.cell = Cell()
        slider.isContinuous = true
        slider.controlSize = .small
        slider.target = context.coordinator
        slider.action = #selector(Coordinator.changed(_:))
        slider.onEditingChanged = { [weak coordinator = context.coordinator] in
            coordinator?.parent.onEditingChanged($0)
        }
        slider.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return slider
    }

    func updateNSView(_ slider: Control, context: Context) {
        context.coordinator.parent = self
        slider.minValue = range.lowerBound
        slider.maxValue = range.upperBound
        slider.increment = step ?? (range.upperBound - range.lowerBound) / 100
        slider.isEnabled = isEnabled
        slider.allowsScrollWheel = allowsScrollWheel
        (slider.cell as? Cell)?.fill = NSColor(foreground ?? palette.text)
        slider.synchronize(value: value.isFinite ? value : range.lowerBound)
        var localizedLabel = label
        localizedLabel.locale = locale
        slider.setAccessibilityLabel(String(localized: localizedLabel))
        slider.needsDisplay = true
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Control, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 100, height: 16)
    }

    final class Coordinator: NSObject {
        var parent: AppSlider
        init(_ parent: AppSlider) { self.parent = parent }

        @objc func changed(_ slider: Control) {
            guard slider.isEnabled else { return }
            var value = slider.doubleValue
            if let step = parent.step {
                value = parent.range.lowerBound + ((value - parent.range.lowerBound) / step).rounded() * step
            }
            value = min(parent.range.upperBound, max(parent.range.lowerBound, value))
            slider.doubleValue = value
            parent.value = value
            if !slider.isTracking { parent.onEditingChanged(false) }
        }
    }

    final class Cell: NSSliderCell {
        var fill = NSColor.labelColor

        private var progress: Double {
            maxValue > minValue ? min(1, max(0, (doubleValue - minValue) / (maxValue - minValue))) : 0
        }

        override func drawBar(inside rect: NSRect, flipped: Bool) {
            let bar = NSRect(x: rect.minX, y: rect.midY - 2, width: rect.width, height: 4)
            let enabled = isEnabled ? 1.0 : 0.4
            fill.withAlphaComponent(0.15 * enabled).setFill()
            NSBezierPath(roundedRect: bar, xRadius: 2, yRadius: 2).fill()
            fill.withAlphaComponent(enabled).setFill()
            NSBezierPath(roundedRect: NSRect(x: bar.minX, y: bar.minY, width: bar.width * progress, height: 4),
                         xRadius: 2, yRadius: 2).fill()
        }

        override func drawKnob(_ knobRect: NSRect) {
            guard isEnabled, let slider = controlView as? Control,
                  slider.hovering || isHighlighted || slider.window?.firstResponder === slider else { return }
            let bar = barRect(flipped: slider.isFlipped)
            let centerX = min(bar.maxX - 6, max(bar.minX + 6, bar.minX + bar.width * progress))
            fill.withAlphaComponent(1).setFill()
            NSBezierPath(ovalIn: NSRect(x: centerX - 6, y: knobRect.midY - 6, width: 12, height: 12)).fill()
        }
    }

    final class Control: NSSlider {
        override var mouseDownCanMoveWindow: Bool { false }
        var increment = 0.01
        var allowsScrollWheel = false
        var hovering = false
        private(set) var isTracking = false
        var onEditingChanged: ((Bool) -> Void)?
        private var hoverArea: NSTrackingArea?
        private var scrollEndTimer: Timer?
        private var deferredValue: Double?

        func synchronize(value: Double) {
            guard !isTracking else { return }
            if scrollEndTimer != nil {
                deferredValue = value
            } else {
                doubleValue = value
            }
        }

        private func finishScrolling() {
            scrollEndTimer?.invalidate()
            scrollEndTimer = nil
            if !isTracking, let deferredValue { doubleValue = deferredValue }
            deferredValue = nil
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil { finishScrolling() }
            super.viewWillMove(toWindow: newWindow)
        }

        override func mouseDown(with event: NSEvent) {
            guard isEnabled else { return }
            finishScrolling()
            isTracking = true
            onEditingChanged?(true)
            cell?.isHighlighted = true
            defer {
                cell?.isHighlighted = false
                isTracking = false
                needsDisplay = true
                onEditingChanged?(false)
            }
            // NSSliderCell maps the pointer onto the bar inset by half the knob width and keeps the
            // grab offset when the knob is hit; the drawn bar spans the full width, so track manually.
            track(event)
            while let next = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
                track(next)
                if next.type == .leftMouseUp { break }
            }
        }

        private func track(_ event: NSEvent) {
            guard let sliderCell = cell as? NSSliderCell, maxValue > minValue else { return }
            let bar = sliderCell.barRect(flipped: isFlipped)
            guard bar.width > 0 else { return }
            let x = convert(event.locationInWindow, from: nil).x
            let fraction = min(1, max(0, (x - bar.minX) / bar.width))
            doubleValue = minValue + fraction * (maxValue - minValue)
            sendAction(action, to: target)
            needsDisplay = true
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let hoverArea { removeTrackingArea(hoverArea) }
            let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                      owner: self, userInfo: nil)
            addTrackingArea(area)
            hoverArea = area
        }

        override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
        override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }

        override func keyDown(with event: NSEvent) {
            guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else {
                super.keyDown(with: event)
                return
            }
            switch event.keyCode {
            case 123, 125: adjust(by: -increment)
            case 124, 126: adjust(by: increment)
            default: super.keyDown(with: event)
            }
        }

        override func accessibilityPerformIncrement() -> Bool { adjust(by: increment) }
        override func accessibilityPerformDecrement() -> Bool { adjust(by: -increment) }

        override func scrollWheel(with event: NSEvent) {
            guard allowsScrollWheel, isEnabled else {
                nextResponder?.scrollWheel(with: event)
                return
            }
            let delta = event.scrollingDeltaY
            guard delta != 0 else {
                nextResponder?.scrollWheel(with: event)
                return
            }
            // Snapshot echoes must not move the thumb while wheel input is still arriving.
            scrollEndTimer?.invalidate()
            let timer = Timer(timeInterval: 0.2, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.finishScrolling() }
            }
            scrollEndTimer = timer
            RunLoop.main.add(timer, forMode: .common)
            // Precise trackpad deltas are pixels rather than mouse-wheel lines.
            adjust(by: delta * increment * (event.hasPreciseScrollingDeltas ? 0.1 : 1))
        }

        @discardableResult
        private func adjust(by delta: Double) -> Bool {
            guard isEnabled else { return false }
            deferredValue = nil
            doubleValue = min(maxValue, max(minValue, doubleValue + delta))
            sendAction(action, to: target)
            return true
        }
    }
}
