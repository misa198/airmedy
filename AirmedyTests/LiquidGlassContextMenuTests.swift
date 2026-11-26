import AppKit
import Combine
import SwiftUI
import XCTest
@testable import Airmedy

@MainActor
final class LiquidGlassContextMenuTests: XCTestCase {
    func testKeyboardFocusSkipsDisabledItemsAndWraps() {
        let disabled = LiquidGlassContextMenu.Item(title: "Disabled", icon: "star", isEnabled: false, action: {})
        let enabled = LiquidGlassContextMenu.Item(title: "Enabled", icon: "star", action: {})
        let menu = LiquidGlassContextMenuItems(items: [disabled, enabled, disabled, enabled], close: {})

        XCTAssertEqual(menu.nextFocus(from: nil, movingDown: true), 1)
        XCTAssertEqual(menu.nextFocus(from: 1, movingDown: true), 3)
        XCTAssertEqual(menu.nextFocus(from: 3, movingDown: true), 1)
        XCTAssertEqual(menu.nextFocus(from: 3, movingDown: false), 1)
        XCTAssertEqual(menu.nextFocus(from: 1, movingDown: false), 3)
        XCTAssertNil(LiquidGlassContextMenuItems(items: [disabled], close: {}).nextFocus(from: nil, movingDown: true))
    }

    func testRightClickAndControlClickOpenAfterFirstClickWithoutInterceptingNormalClicks() async throws {
        let view = ContextClickTarget.ClickView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 200, height: 200),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer { window.close() }
        var anchors: [CGPoint] = []
        let opened = expectation(description: "Each context click opens the menu")
        opened.expectedFulfillmentCount = 3
        view.open = {
            anchors.append($0)
            opened.fulfill()
        }

        func event(_ type: NSEvent.EventType, modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: NSPoint(x: 40, y: 60),
                                            modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber,
                                            context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }

        let rightClick = try event(.rightMouseDown)
        let controlClick = try event(.leftMouseDown, modifiers: .control)
        let ordinaryClick = try event(.leftMouseDown)
        let anchor = window.convertPoint(toScreen: rightClick.locationInWindow)
        let backgroundClick = try XCTUnwrap(NSEvent.mouseEvent(
            with: .rightMouseDown, location: anchor, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ))
        XCTAssertFalse(window.isKeyWindow)
        XCTAssertTrue(view.acceptsFirstMouse(for: rightClick))
        XCTAssertTrue(view.acceptsFirstMouse(for: controlClick))
        XCTAssertFalse(view.acceptsFirstMouse(for: ordinaryClick))
        view.rightMouseDown(with: rightClick)
        view.mouseDown(with: controlClick)
        view.mouseDown(with: ordinaryClick)
        XCTAssertNil(view.menu(for: backgroundClick))
        XCTAssertTrue(anchors.isEmpty, "The panel must wait for AppKit to finish dispatching the click")

        await fulfillment(of: [opened], timeout: 2)
        XCTAssertEqual(anchors, Array(repeating: anchor, count: 3))
        XCTAssertNil(view.hitTest(NSPoint(x: 40, y: 60)), "The overlay must pass through non-context input")
    }

    func testMenuStaysVisibleNearEveryScreenCorner() {
        let screen = CGRect(x: -1600, y: 100, width: 1600, height: 900)
        let size = CGSize(width: 300, height: 180)
        for x in [screen.minX, screen.midX, screen.maxX] {
            for y in [screen.minY, screen.midY, screen.maxY] {
                let frame = LiquidGlassContextMenuPresenter.frame(at: CGPoint(x: x, y: y), size: size, visibleFrame: screen)
                XCTAssertTrue(screen.insetBy(dx: 8, dy: 8).contains(frame))
                XCTAssertEqual(frame.size, size)
            }
        }
    }

    func testNonactivatingMenuClosesAndCanBeReopenedWithoutAnimation() throws {
        let screen = try XCTUnwrap(NSScreen.main)
        let presenter = LiquidGlassContextMenuPresenter()
        defer { presenter.closeImmediately() }
        let point = CGPoint(x: screen.visibleFrame.midX, y: screen.visibleFrame.midY)
        for _ in 0..<2 {
            presenter.present(at: point, reduceMotion: true) { Text("Menu fixture") }
            let panel = try XCTUnwrap(presenter.panel)
            XCTAssertEqual(panel.styleMask, [.borderless, .nonactivatingPanel])
            XCTAssertFalse(panel.hidesOnDeactivate)
            XCTAssertTrue(panel.isVisible)
            XCTAssertFalse(panel.isOpaque)
            presenter.close()
            XCTAssertNil(presenter.panel)
            XCTAssertFalse(panel.isVisible)
        }
    }

    func testOutsideClickClosesMenuBeforeReachingOtherWindow() throws {
        let screen = try XCTUnwrap(NSScreen.main)
        let presenter = LiquidGlassContextMenuPresenter()
        let window = ClickRecordingWindow(contentRect: CGRect(x: screen.visibleFrame.minX + 20,
                                                               y: screen.visibleFrame.minY + 20,
                                                               width: 100, height: 100),
                                          styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.orderFront(nil)
        defer {
            presenter.closeImmediately()
            window.close()
        }

        for type in [NSEvent.EventType.leftMouseDown, .rightMouseDown] {
            presenter.present(at: CGPoint(x: screen.visibleFrame.midX, y: screen.visibleFrame.midY),
                              reduceMotion: true) { Text("Menu fixture") }
            XCTAssertNotNil(presenter.panel)
            let click = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: CGPoint(x: 20, y: 20),
                                                        modifierFlags: [], timestamp: 0,
                                                        windowNumber: window.windowNumber, context: nil,
                                                        eventNumber: 0, clickCount: 1, pressure: 1))
            window.clicks.removeAll()
            NSApp.sendEvent(click)
            XCTAssertNil(presenter.panel)
            XCTAssertTrue(window.clicks.isEmpty)

            NSApp.sendEvent(click)
            XCTAssertEqual(window.clicks, [type])
        }
    }

    func testClickInMenuChildWindowReachesTheSubmenu() throws {
        let presenter = LiquidGlassContextMenuPresenter()
        let screen = try XCTUnwrap(NSScreen.main)
        presenter.present(at: CGPoint(x: screen.visibleFrame.midX, y: screen.visibleFrame.midY),
                          reduceMotion: true) { Text("Menu fixture") }
        let panel = try XCTUnwrap(presenter.panel)
        let child = ClickRecordingWindow(contentRect: NSRect(x: panel.frame.maxX, y: panel.frame.minY,
                                                                width: 100, height: 100),
                                         styleMask: .borderless, backing: .buffered, defer: false)
        child.isReleasedWhenClosed = false
        panel.addChildWindow(child, ordered: .above)
        defer {
            panel.removeChildWindow(child)
            child.close()
            presenter.closeImmediately()
        }
        let click = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: CGPoint(x: 20, y: 20),
                                                    modifierFlags: [], timestamp: 0, windowNumber: child.windowNumber,
                                                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        NSApp.sendEvent(click)
        XCTAssertTrue(presenter.panel === panel)
        XCTAssertEqual(child.clicks, [.leftMouseDown])
    }

    func testClosingMenuCollapsesPanelAndWaitsForSubmenuToLeave() async throws {
        let presenter = LiquidGlassContextMenuPresenter()
        let screen = try XCTUnwrap(NSScreen.main)
        let appeared = expectation(description: "Menu content appeared")
        let collapsing = expectation(description: "Menu content observed collapse")
        let dismissed = expectation(description: "Menu dismissed after submenu left")
        presenter.present(at: CGPoint(x: screen.visibleFrame.midX, y: screen.visibleFrame.midY),
                          reduceMotion: false, onDismiss: { dismissed.fulfill() }) {
            CollapseProbe(appeared: { appeared.fulfill() }, collapsing: { collapsing.fulfill() })
        }
        await fulfillment(of: [appeared], timeout: 2)
        let panel = try XCTUnwrap(presenter.panel)
        let child = NSWindow(contentRect: CGRect(x: panel.frame.maxX, y: panel.frame.minY, width: 100, height: 100),
                             styleMask: .borderless, backing: .buffered, defer: false)
        child.isReleasedWhenClosed = false
        panel.addChildWindow(child, ordered: .above)
        child.orderFront(nil)
        defer {
            panel.removeChildWindow(child)
            child.close()
            presenter.closeImmediately()
        }

        presenter.close()
        await fulfillment(of: [collapsing], timeout: 2)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(panel.isVisible, "The parent must outlive a submenu that is still dismissing")
        child.orderOut(nil)
        await fulfillment(of: [dismissed], timeout: 2)
        XCTAssertFalse(panel.isVisible)
    }

    private struct CollapseProbe: View {
        @Environment(\.liquidGlassMenuCollapsing) private var collapsingMenu
        let appeared: () -> Void
        let collapsing: () -> Void

        var body: some View {
            Text("Menu fixture")
                .task { appeared() }
                .onChange(of: collapsingMenu) { _, value in if value { collapsing() } }
        }
    }

    func testExpandedMenuRendersVisibleContentAndClosingMakesItTransparent() async throws {
        let expansion = LiquidGlassContextMenuPresenter.Expansion()
        let renderer = ImageRenderer(content: LiquidGlassContextMenuSurface(
            expansion: expansion, reduceMotion: true, anchor: .topLeading,
            menu: Color.red.frame(width: 100, height: 60)
        ))

        func centerAlpha() throws -> CGFloat {
            let image = try XCTUnwrap(renderer.cgImage)
            let bitmap = NSBitmapImageRep(cgImage: image)
            return try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)).alphaComponent
        }

        func setExpanded(_ value: Bool) async {
            let redraw = expectation(description: "Menu renderer observes expansion change")
            redraw.assertForOverFulfill = false
            let observation = renderer.objectWillChange.sink { redraw.fulfill() }
            defer { observation.cancel() }
            expansion.expanded = value
            await fulfillment(of: [redraw], timeout: 2)
        }

        XCTAssertEqual(try centerAlpha(), 0, accuracy: 0.01)
        await setExpanded(true)
        XCTAssertGreaterThan(try centerAlpha(), 0.99, "Opening must update the rendered opacity, not only the state")
        await setExpanded(false)
        XCTAssertEqual(try centerAlpha(), 0, accuracy: 0.01)
    }

    private final class ClickRecordingWindow: NSWindow {
        var clicks: [NSEvent.EventType] = []

        override func sendEvent(_ event: NSEvent) {
            if event.type == .leftMouseDown || event.type == .rightMouseDown {
                clicks.append(event.type)
            } else {
                super.sendEvent(event)
            }
        }
    }
}
