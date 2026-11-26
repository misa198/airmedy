import AppKit
import SwiftUI

struct LiquidGlassInput: View {
    enum Kind { case text, search }

    static let searchHeight: CGFloat = 38

    @Environment(\.themePalette) private var palette
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focused: Bool
    @GestureState private var pressed = false
    let placeholder: String
    @Binding var text: String
    var kind: Kind = .text
    var focus: FocusState<Bool>.Binding? = nil
    var fieldIdentifier: String? = nil
    var clearable = true

    var body: some View {
        let inputFocus = focus ?? $focused
        Group {
            switch kind {
            case .text:
                let title = String(localized: LocalizedStringResource(String.LocalizationValue(placeholder), locale: locale))
                HStack(spacing: 8) {
                    TextField(title, text: $text, prompt: Text(verbatim: title))
                        .textFieldStyle(.plain)
                        .controlSize(.large)
                        .focused(inputFocus)
                        .focusEffectDisabled()
                        .accessibilityIdentifier(fieldIdentifier ?? "", isEnabled: fieldIdentifier != nil)
                    clearButton
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(palette.text.opacity(inputFocus.wrappedValue ? 0.14 : 0.06),
                            in: .rect(cornerRadius: 8))
            case .search:
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 14))
                        .foregroundStyle(palette.muted)
                        .accessibilityHidden(true)
                    TextField(LocalizedStringKey(placeholder), text: $text)
                        .textFieldStyle(.plain)
                        .font(.system(size: 14))
                        .focused(inputFocus)
                        .accessibilityIdentifier(fieldIdentifier ?? "", isEnabled: fieldIdentifier != nil)
                    clearButton
                }
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity)
                .frame(height: Self.searchHeight)
                .background {
                    // Animate the glass alone; native glass deformation also moves the text editor.
                    Color.clear
                        .glassEffect(.regular, in: Capsule())
                        // Recreate the native material when its appearance changes, keeping the editor mounted.
                        .id(palette.theme)
                        .scaleEffect(pressed && !reduceMotion ? 0.98 : 1)
                        .animation(reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.75), value: pressed)
                }
                .simultaneousGesture(
                    DragGesture(minimumDistance: 0)
                        .updating($pressed) { _, pressed, _ in pressed = true }
                )
            }
        }
        .frame(maxWidth: .infinity)
        .background {
            if inputFocus.wrappedValue {
                InputOutsideClickMonitor {
                    inputFocus.wrappedValue = false
                }
                .accessibilityHidden(true)
            }
        }
    }

    @ViewBuilder
    private var clearButton: some View {
        if clearable && !text.isEmpty {
            Button("common.clear_text", systemImage: "xmark.circle.fill") {
                text = ""
                (focus ?? $focused).wrappedValue = true
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.plain)
            .foregroundStyle(palette.muted)
        }
    }
}

struct InputOutsideClickMonitor: NSViewRepresentable {
    let onOutsideClick: () -> Void

    func makeNSView(context: Context) -> MonitorView { MonitorView() }
    func updateNSView(_ view: MonitorView, context: Context) { view.onOutsideClick = onOutsideClick }
    static func dismantleNSView(_ view: MonitorView, coordinator: ()) { view.uninstall() }

    final class MonitorView: NSView {
        var onOutsideClick: (() -> Void)?
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return uninstall() }
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) {
                [weak self] event in
                if let self, let window = self.window, event.window === window,
                   !self.bounds.contains(self.convert(event.locationInWindow, from: nil)) {
                    self.onOutsideClick?()
                }
                return event
            }
        }

        func uninstall() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}
