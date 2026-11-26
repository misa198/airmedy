import AppKit
import Carbon.HIToolbox
import SwiftUI

struct DelimiterInput: View {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.themePalette) private var palette
    let title: LocalizedStringKey
    let identifier: String
    @Binding var values: [String]
    let canEdit: Bool
    @FocusState private var inputFocused: Bool
    @State private var draft = ""
    @State private var error: String?
    private let minimumInputWidth: CGFloat = 100

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(palette.muted)
            DelimiterFlowLayout(spacing: 6, minimumInputWidth: minimumInputWidth) {
                chips
                input
            }
            .font(.system(size: 12))
            .padding(6)
            .background(palette.text.opacity(0.02), in: RoundedRectangle(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(palette.text.opacity(0.06)) }
            if let error {
                Text(LocalizedStringKey(error))
                    .font(.caption)
                    .foregroundStyle(.red)
                    .accessibilityIdentifier("library.delimiters.\(identifier).error")
            }
        }
    }

    private var input: some View {
        TextField("settings.delimiters.add_placeholder", text: $draft)
            .textFieldStyle(.plain)
            .focused($inputFocused)
            .frame(minWidth: minimumInputWidth, maxWidth: .infinity)
            .accessibilityLabel(Text(title))
            .accessibilityIdentifier("library.delimiters.\(identifier).input")
            .onSubmit(add)
            .background {
                DelimiterBackspaceMonitor(removeLast: removeLast)
                    .frame(width: 0, height: 0)
                    .accessibilityHidden(true)
            }
            .onChange(of: draft) { error = nil }
    }

    private var chips: some View {
        ForEach(values, id: \.self) { value in
            HStack(spacing: 4) {
                Text(value).fontDesign(.monospaced)
                Button {
                    values.removeAll { $0 == value }
                    error = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .semibold))
                        .frame(width: 16, height: 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!canEdit)
                .accessibilityLabel(Text("settings.delimiters.remove"))
                .accessibilityValue(value)
                .accessibilityIdentifier("library.delimiters.\(identifier).remove.\(value)")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(palette.text.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
            .fixedSize()
        }
    }

    private func add() {
        guard canEdit else { return }
        let value = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        error = Self.validationError(value, existing: values)
        guard error == nil else { return }
        values.append(value)
        draft = ""
        inputFocused = true
    }

    private func removeLast() -> Bool {
        guard inputFocused, isEnabled, canEdit, draft.isEmpty, !values.isEmpty else { return false }
        values.removeLast()
        error = nil
        return true
    }

    static func validationError(_ value: String, existing: [String]) -> String? {
        if value.isEmpty { return "settings.delimiters.error_empty" }
        if value.unicodeScalars.count > 5 { return "settings.delimiters.error_too_long" }
        if existing.contains(value) { return "settings.delimiters.error_duplicate" }
        return nil
    }
}

private struct DelimiterFlowLayout: Layout {
    let spacing: CGFloat
    let minimumInputWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let layout = arrange(subviews, width: bounds.width)
        for index in subviews.indices {
            let position = layout.positions[index]
            let proposal = index == subviews.indices.last
                ? ProposedViewSize(width: max(minimumInputWidth, bounds.width - position.x), height: nil)
                : .unspecified
            subviews[index].place(at: CGPoint(x: bounds.minX + position.x, y: bounds.minY + position.y),
                                  anchor: .leading, proposal: proposal)
        }
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (size: CGSize, positions: [CGPoint]) {
        let sizes = subviews.indices.map { index in
            let proposal = index == subviews.indices.last
                ? ProposedViewSize(width: minimumInputWidth, height: nil)
                : .unspecified
            return subviews[index].sizeThatFits(proposal)
        }
        let rowHeight = sizes.map(\.height).max() ?? 0
        var x: CGFloat = 0
        var y: CGFloat = 0
        var usedWidth: CGFloat = 0
        var positions: [CGPoint] = []
        for size in sizes {
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
            }
            positions.append(CGPoint(x: x, y: y + rowHeight / 2))
            usedWidth = max(usedWidth, x + size.width)
            x += size.width + spacing
        }
        return (CGSize(width: width.isFinite ? max(width, usedWidth) : usedWidth, height: y + rowHeight), positions)
    }
}

private struct DelimiterBackspaceMonitor: NSViewRepresentable {
    let removeLast: () -> Bool

    func makeNSView(context: Context) -> MonitorView { MonitorView() }
    func updateNSView(_ view: MonitorView, context: Context) { view.removeLast = removeLast }
    static func dismantleNSView(_ view: MonitorView, coordinator: ()) { view.uninstall() }

    final class MonitorView: NSView {
        var removeLast: (() -> Bool)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return uninstall() }
            guard monitor == nil else { return }
            // The AppKit field editor consumes Backspace before SwiftUI can handle it.
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window, event.window === window,
                      event.keyCode == kVK_Delete, !event.isARepeat,
                      event.modifierFlags.intersection([.command, .option, .control, .shift, .function]).isEmpty,
                      let editor = window.firstResponder as? NSTextView, editor.isFieldEditor,
                      editor.string.isEmpty, !editor.hasMarkedText(),
                      self.removeLast?() == true else { return event }
                return nil
            }
        }

        func uninstall() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}
