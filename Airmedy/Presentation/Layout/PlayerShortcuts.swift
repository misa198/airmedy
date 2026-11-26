import AppKit
import SwiftUI

/// Main-window keyboard shortcuts, ported from desktop `App.vue` `handleKeyDown`
/// (macOS branch: Cmd stands in for Ctrl).
enum PlayerShortcut: Equatable {
    case togglePlayPause, next, previous, fastForward, rewind
    case volumeUp, volumeDown, toggleMute, toggleShuffle, cycleRepeat, search

    private enum Key: UInt16 {
        case space = 49, left = 123, right = 124, down = 125, up = 126
    }

    /// Toggles fire once per press; seeking and volume follow key repeat.
    var repeats: Bool {
        switch self {
        case .next, .previous, .fastForward, .rewind, .volumeUp, .volumeDown: true
        default: false
        }
    }

    /// - Parameters:
    ///   - keyCode: Hardware key code (arrows and space are layout-independent).
    ///   - characters: `charactersIgnoringModifiers`, used for letter keys so non-QWERTY layouts work.
    ///   - modifiers: Device-independent modifier flags of the event.
    static func match(keyCode: UInt16, characters: String?, modifiers: NSEvent.ModifierFlags) -> PlayerShortcut? {
        let flags = modifiers.intersection([.command, .option, .control, .shift])
        let key = Key(rawValue: keyCode)
        if key == .space { return flags.isEmpty ? .togglePlayPause : nil }
        if flags == .command {
            switch key {
            case .right: return .next
            case .left: return .previous
            case .up: return .volumeUp
            case .down: return .volumeDown
            default: break
            }
            switch characters?.lowercased() {
            case "s": return .toggleShuffle
            case "r": return .cycleRepeat
            case "f": return .search
            default: return nil
            }
        }
        if flags == [.command, .option] {
            switch key {
            case .right: return .fastForward
            case .left: return .rewind
            case .down: return .toggleMute
            default: return nil
            }
        }
        return nil
    }
}

extension View {
    /// Handles `PlayerShortcut`s for key events in this view's window.
    func playerShortcuts(_ handler: @escaping (PlayerShortcut) -> Void) -> some View {
        background(PlayerShortcutMonitor(handler: handler).frame(width: 0, height: 0).accessibilityHidden(true))
    }
}

private struct PlayerShortcutMonitor: NSViewRepresentable {
    let handler: (PlayerShortcut) -> Void

    func makeNSView(context: Context) -> MonitorView { MonitorView() }
    func updateNSView(_ view: MonitorView, context: Context) { view.handler = handler }
    static func dismantleNSView(_ view: MonitorView, coordinator: ()) { view.uninstall() }

    final class MonitorView: NSView {
        var handler: ((PlayerShortcut) -> Void)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window == nil ? uninstall() : install()
        }

        private func install() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, self.handle(event) else { return event }
                return nil
            }
        }

        func uninstall() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        private func handle(_ event: NSEvent) -> Bool {
            guard let window, let eventWindow = event.window,
                  eventWindow === window || eventWindow.sheetParent === window,
                  let shortcut = PlayerShortcut.match(keyCode: event.keyCode,
                                                      characters: event.charactersIgnoringModifiers,
                                                      modifiers: event.modifierFlags)
            else { return false }
            if let editor = eventWindow.firstResponder as? NSText {
                // Passing through would let the Playback menu steal text-editing keys.
                editor.keyDown(with: event)
                return true
            }
            // Sheets/modals keep their own keys.
            guard eventWindow === window, window.attachedSheet == nil else { return false }
            if event.isARepeat && !shortcut.repeats { return true }
            handler?(shortcut)
            return true
        }
    }
}
