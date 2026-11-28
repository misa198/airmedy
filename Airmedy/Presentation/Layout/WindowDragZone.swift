import SwiftUI
import AppKit

/// Title-bar replacement for the hidden-title-bar main window: drag moves the window,
/// double-click toggles zoom (maximize ↔ previous size). Inactive in fullscreen so
/// clicks reach the content that moves into the former title-bar band.
struct WindowDragZone: NSViewRepresentable {
    func makeNSView(context: Context) -> DragZoneView { DragZoneView() }
    func updateNSView(_ view: DragZoneView, context: Context) {}

    final class DragZoneView: NSView {
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let window, !window.styleMask.contains(.fullScreen) else { return nil }
            return super.hitTest(point)
        }

        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            if event.clickCount == 2 {
                window.zoom(nil)
            } else {
                window.performDrag(with: event)
            }
        }
    }
}

extension View {
    /// Overlays a window drag/zoom band of `height` points along the top edge.
    func windowDragZone(height: CGFloat = 24) -> some View {
        overlay(alignment: .top) {
            WindowDragZone()
                .frame(height: height)
                .accessibilityHidden(true)
        }
    }
}
