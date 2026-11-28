import AppKit
import XCTest
import SwiftUI
@testable import Airmedy

@MainActor
final class MiniPlayerTests: XCTestCase {
    func testHostingViewRejectsImplicitNativeTitlebarDragging() {
        let host = MiniPlayerHostingView(rootView: Color.clear.frame(width: 320, height: 155))
        XCTAssertFalse(host.mouseDownCanMoveWindow)
    }

    func testNativeDragRegionPassesControlsThroughAndKeepsBackgroundDraggable() {
        let container = NSView(frame: CGRect(x: 0, y: 0, width: 320, height: 320))
        let region = MiniPlayerWindowDragRegion.DragView(frame: container.bounds)
        container.addSubview(region)
        region.exclusions = [CGRect(x: 20, y: 230, width: 280, height: 18)]
        for (point, draggable) in [(CGPoint(x: 160, y: 210), true),
                                   (CGPoint(x: 160, y: 235), false),
                                   (CGPoint(x: 160, y: 340), false)] {
            XCTAssertEqual(region.canDrag(at: region.convert(point, to: nil)), draggable)
        }
    }

    func testPanelTabsOpenSwitchWithoutResizingAndToggleClosedInBothModes() {
        for compact in [false, true] {
            let layout = MiniPlayerLayout()
            let start = compact
                ? layout.finishResize(frame(height: 155), screen: screen, bottom: true)
                : frame(height: 320)
            let opened = layout.selectPanel(.lyrics, frame: start, screen: screen)
            XCTAssertTrue(layout.panelOpen)
            XCTAssertEqual(layout.selectedPanel, .lyrics)
            XCTAssertEqual(layout.mode, compact ? .compact : .normal)
            let switched = layout.selectPanel(.queue, frame: opened, screen: screen)
            XCTAssertEqual(switched, opened)
            XCTAssertEqual(layout.selectedPanel, .queue)
            XCTAssertFalse(layout.showsLyricsBackground(at: layout.displayedPanelHeight(in: switched.size)))
            let closed = layout.selectPanel(.queue, frame: switched, screen: screen)
            XCTAssertFalse(layout.panelOpen)
            XCTAssertEqual(closed.height, start.height)
            let reopened = layout.selectPanel(.lyrics, frame: closed, screen: screen)
            XCTAssertEqual(reopened, opened)
        }
    }

    func testLyricsRevealBeforePanelReachesItsOpenHeight() {
        for mode in [MiniPlayerLayout.Mode.normal, .compact] {
            let layout = MiniPlayerLayout()
            layout.mode = mode
            let start = frame(height: layout.controlHeight(width: 320))
            let opened = layout.selectPanel(.lyrics, frame: start, screen: screen)
            let openHeight = layout.displayedPanelHeight(in: opened.size)

            XCTAssertFalse(layout.hasReachedLyricsHeight(openHeight - 1))
            XCTAssertTrue(layout.showsLyricsBackground(at: openHeight - 1))
            XCTAssertEqual(layout.panelViewportHeight(at: openHeight - 40), openHeight)
            XCTAssertTrue(layout.hasReachedLyricsHeight(openHeight))

            layout.beginResize(.bottom)
            XCTAssertEqual(layout.panelViewportHeight(at: openHeight - 40), openHeight - 40)
            XCTAssertTrue(layout.hasReachedLyricsHeight(openHeight - 40))
            let resized = layout.finishResize(frame(height: opened.height - 40), screen: screen, bottom: true)
            XCTAssertTrue(layout.hasReachedLyricsHeight(layout.displayedPanelHeight(in: resized.size)))

            let closed = layout.selectPanel(.lyrics, frame: resized, screen: screen)
            XCTAssertFalse(layout.hasReachedLyricsHeight(openHeight))
            let closing = CGSize(width: closed.width, height: closed.height + 1)
            XCTAssertEqual(layout.panelViewportHeight(at: 1), resized.height - closed.height)
            XCTAssertTrue(layout.showsLyricsBackground(at: layout.displayedPanelHeight(in: closing)))
            XCTAssertFalse(layout.showsLyricsBackground(at: layout.displayedPanelHeight(in: closed.size)))
        }
    }

    func testDraggingMetadataMovesHostedWindowWithPointer() throws {
        let suite = "Airmedy.MiniPlayerDrag.\(UUID().uuidString)"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let service = PlaybackService(repository: SQLiteStore(), audio: SettingsAudio(),
                                      power: SettingsPower(), notifier: SettingsNotifier())
        let controller = MiniPlayerController(player: PlaybackModel(service: service),
                                             appearance: AppearanceState(preferences: preferences), preferences: preferences)
        controller.show()
        defer { controller.window?.close() }
        let window = try XCTUnwrap(controller.window)
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        let start = window.frame
        let point = CGPoint(x: start.midX, y: start.minY + 112)
        func send(_ type: NSEvent.EventType, offset: CGFloat) throws {
            let pointer = CGPoint(x: point.x + offset, y: point.y)
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: window.convertPoint(fromScreen: pointer),
                modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            window.sendEvent(event)
        }
        try send(.leftMouseDown, offset: 0)
        try send(.leftMouseDragged, offset: 15)
        try send(.leftMouseDragged, offset: 40)
        try send(.leftMouseUp, offset: 40)
        XCTAssertEqual(window.frame, start.offsetBy(dx: 40, dy: 0))
    }

    func testPinChangesNativeWindowLevelAndRestoresOnReopen() throws {
        let preferencesName = "Airmedy.MiniPlayerPin.\(UUID().uuidString)"
        let preferences = UserDefaults(suiteName: preferencesName)!
        defer { preferences.removePersistentDomain(forName: preferencesName) }
        let service = PlaybackService(repository: SQLiteStore(), audio: SettingsAudio(),
                                      power: SettingsPower(), notifier: SettingsNotifier())
        let controller = MiniPlayerController(player: PlaybackModel(service: service),
                                              appearance: AppearanceState(preferences: preferences), preferences: preferences)
        var mainWindowReopens = 0
        controller.show(onClose: {
            XCTAssertNil(controller.window)
            mainWindowReopens += 1
        })
        defer { controller.window?.close() }
        let window = try XCTUnwrap(controller.window)
        XCTAssertEqual(window.level, .normal)
        XCTAssertFalse(try XCTUnwrap(window.contentView).mouseDownCanMoveWindow)
        XCTAssertFalse(try XCTUnwrap(window.contentView?.subviews.first).mouseDownCanMoveWindow)
        controller.togglePin()
        XCTAssertEqual(window.level, .floating)
        controller.togglePin()
        XCTAssertEqual(window.level, .normal)
        controller.togglePin()
        window.close()
        XCTAssertNil(controller.window)
        XCTAssertEqual(mainWindowReopens, 1)
        controller.show()
        XCTAssertEqual(controller.window?.level, .floating)
        controller.window?.close()
        XCTAssertEqual(mainWindowReopens, 1)
    }

    func testPlacementFollowsRearrangedDisplayAndFitsItsSmallerWorkArea() {
        let placement = MiniPlayerPlacement(mode: .normal, isPinned: false, displayID: 2,
                                            topLeft: CGPoint(x: 200, y: 100), width: 500)
        let primary = CGRect(x: 0, y: 24, width: 1200, height: 800)
        let left = CGRect(x: -1000, y: 44, width: 1000, height: 800)
        XCTAssertEqual(placement.restoredFrame(on: [(1, primary), (2, left)]),
                       CGRect(x: -800, y: 244, width: 500, height: 500))
        let smaller = CGRect(x: 1200, y: 24, width: 700, height: 370)
        XCTAssertEqual(placement.restoredFrame(on: [(1, primary), (2, smaller)], panelHeight: 300),
                       CGRect(x: 1400, y: 24, width: 370, height: 370))
    }

    func testPlacementCentersOnPrimaryWhenSavedDisplayIsDisconnected() {
        let placement = MiniPlayerPlacement(mode: .compact, isPinned: true, displayID: 2,
                                            topLeft: CGPoint(x: 120, y: 80), width: 400)
        let primary = CGRect(x: 72, y: 24, width: 1000, height: 800)
        XCTAssertEqual(placement.restoredFrame(on: [(1, primary)]),
                       CGRect(x: 372, y: 346.5, width: 400, height: 155))
        XCTAssertNil(placement.restoredFrame(on: []))
    }

    private let screen = CGRect(x: -1000, y: 20, width: 1440, height: 1000)

    private func frame(width: CGFloat = 320, height: CGFloat) -> CGRect {
        CGRect(x: -800, y: 1020 - height, width: width, height: height)
    }

    func testResizeEdgeRejectsInteriorAndRecognizesExteriorEdgesAndCorners() {
        let window = frame(height: 320)
        for point in [CGPoint(x: window.midX, y: window.maxY - 1),
                      CGPoint(x: window.minX + 1, y: window.midY),
                      CGPoint(x: window.maxX - 1, y: window.midY),
                      CGPoint(x: window.midX, y: window.minY + 1),
                      CGPoint(x: window.minX + 1, y: window.maxY - 1)] {
            XCTAssertTrue(MiniPlayerGeometry.resizeEdge(at: point, frame: window).isEmpty)
        }
        XCTAssertEqual(MiniPlayerGeometry.resizeEdge(at: CGPoint(x: window.midX, y: window.maxY + 2), frame: window), .top)
        XCTAssertEqual(MiniPlayerGeometry.resizeEdge(at: CGPoint(x: window.minX - 2, y: window.midY), frame: window), .left)
        XCTAssertEqual(MiniPlayerGeometry.resizeEdge(at: CGPoint(x: window.midX, y: window.minY - 2), frame: window), .bottom)
        XCTAssertEqual(MiniPlayerGeometry.resizeEdge(at: CGPoint(x: window.maxX + 2, y: window.maxY + 2), frame: window), [.top, .right])
    }

    func testNativeResizeAcceptsBorderMouseDownJustInsideEveryEdgeAndCorner() {
        let window = frame(width: 450, height: 450)
        let cases: [(CGPoint, MiniPlayerGeometry.Edge)] = [
            (CGPoint(x: window.midX, y: window.minY + 1), .bottom),
            (CGPoint(x: window.midX, y: window.maxY - 1), .top),
            (CGPoint(x: window.minX + 1, y: window.midY), .left),
            (CGPoint(x: window.maxX - 1, y: window.midY), .right),
            (CGPoint(x: window.minX + 1, y: window.minY + 1), [.left, .bottom]),
            (CGPoint(x: window.minX + 1, y: window.maxY - 1), [.left, .top]),
            (CGPoint(x: window.maxX - 1, y: window.minY + 1), [.right, .bottom]),
            (CGPoint(x: window.maxX - 1, y: window.maxY - 1), [.right, .top])
        ]
        for (pointer, edge) in cases {
            XCTAssertEqual(MiniPlayerGeometry.nativeResizeEdge(at: pointer, frame: window), edge)
        }
    }

    func testCompactBottomResizeSelectsModeWithoutOpeningPanel() {
        let cases: [(CGFloat, CGFloat, MiniPlayerLayout.Mode, CGFloat)] = [
            (320, 319, .compact, 0), (320, 320, .normal, 0),
            (450, 354, .compact, 0), (450, 355, .compact, 0),
            (450, 449, .compact, 0), (450, 450, .normal, 0),
            (450, 649, .normal, 0), (450, 650, .normal, 0)
        ]
        for (width, height, mode, panel) in cases {
            let layout = MiniPlayerLayout()
            _ = layout.finishResize(frame(height: 155), screen: screen, bottom: true)
            let result = layout.finishResize(frame(width: width, height: height), screen: screen, bottom: true)
            XCTAssertEqual(layout.mode, mode)
            XCTAssertEqual(layout.panelHeight, panel)
            XCTAssertEqual(result.height, layout.controlHeight(width: width) + panel)
        }
    }

    func testClosedControlTransitionUsesPlaceholderAndCompactDragNeverRevealsPanel() {
        let layout = MiniPlayerLayout()
        _ = layout.finishResize(frame(height: 155), screen: screen, bottom: true)
        layout.beginResize(.bottom)
        XCTAssertFalse(layout.showsControlTransition(in: CGSize(width: 450, height: 155)))
        XCTAssertTrue(layout.showsControlTransition(in: CGSize(width: 450, height: 355)))
        XCTAssertEqual(layout.displayedPanelHeight(in: CGSize(width: 450, height: 355)), 0)
        XCTAssertEqual(layout.displayedPanelHeight(in: CGSize(width: 450, height: 800)), 0)
        let capped = MiniPlayerGeometry.resize(frame(width: 450, height: 155), edge: .bottom,
                                               delta: CGSize(width: 0, height: -1000), screen: screen, mode: .compact)
        XCTAssertEqual(capped.height, 450)
        XCTAssertTrue(layout.showsControlTransition(in: CGSize(width: 450, height: 450)))
        _ = layout.finishResize(frame(width: 450, height: 800), screen: screen, bottom: true)
        XCTAssertEqual(layout.mode, .normal)
        XCTAssertFalse(layout.panelOpen)
        XCTAssertTrue(layout.showsControlTransition(in: CGSize(width: 450, height: 300)))
        XCTAssertFalse(layout.showsControlTransition(in: CGSize(width: 450, height: 450)))
        _ = layout.togglePanel(frame(width: 450, height: 450), screen: screen)
        XCTAssertFalse(layout.showsControlTransition(in: CGSize(width: 450, height: 300)))
    }

    func testNormalToCompactResizeShowsPlaceholderUntilItReachesCompactHeight() {
        let layout = MiniPlayerLayout()
        layout.beginResize(.bottom)
        XCTAssertTrue(layout.showsControlTransition(in: CGSize(width: 450, height: 300)))
        _ = layout.finishResize(frame(width: 450, height: 200), screen: screen, bottom: true)
        XCTAssertEqual(layout.mode, .compact)
        XCTAssertTrue(layout.showsControlTransition(in: CGSize(width: 450, height: 180)))
        XCTAssertEqual(layout.displayedPanelHeight(in: CGSize(width: 450, height: 180)), 0)
        XCTAssertFalse(layout.showsControlTransition(in: CGSize(width: 450, height: 155)))
        layout.beginResize(.right)
        XCTAssertFalse(layout.showsControlTransition(in: CGSize(width: 450, height: 300)))
    }

    func testNormalDragAtMinimumDisplaysCompactBeforeAndAfterRelease() {
        let layout = MiniPlayerLayout()
        layout.beginResize(.bottom)
        let minimum = frame(width: 450, height: 155)
        XCTAssertTrue(layout.showsControlTransition(in: CGSize(width: 450, height: 180)))
        XCTAssertEqual(layout.mode, .normal)
        XCTAssertFalse(layout.showsControlTransition(in: minimum.size))
        XCTAssertEqual(layout.displayedControlMode(in: minimum.size), .compact)
        let settled = layout.finishResize(minimum, screen: screen, bottom: true)
        XCTAssertEqual(layout.mode, .compact)
        XCTAssertEqual(layout.displayedControlMode(in: settled.size), .compact)
        XCTAssertFalse(layout.showsControlTransition(in: settled.size))
    }

    func testNormalKeepsExistingCollapseThreshold() {
        let layout = MiniPlayerLayout()
        let retained = layout.finishResize(frame(width: 450, height: 221), screen: screen, bottom: true)
        XCTAssertEqual(layout.mode, .normal)
        XCTAssertEqual(retained.height, 450)
        let compact = layout.finishResize(frame(width: 450, height: 220), screen: screen, bottom: true)
        XCTAssertEqual(layout.mode, .compact)
        XCTAssertEqual(compact.height, 155)
    }

    func testOpeningCompactPanelAndWideningKeepsCompactControls() {
        let layout = MiniPlayerLayout()
        let compact = layout.finishResize(frame(height: 155), screen: screen, bottom: true)
        let opened = layout.togglePanel(compact, screen: screen)
        XCTAssertEqual(opened.height, 475)
        XCTAssertEqual(layout.mode, .compact)
        let resized = MiniPlayerGeometry.resize(opened, edge: .right, delta: CGSize(width: 280, height: 0),
                                                screen: screen, mode: layout.mode, panelHeight: layout.panelHeight)
        let settled = layout.finishResize(resized, screen: screen, bottom: false)
        XCTAssertEqual(settled.width, 600)
        XCTAssertEqual(layout.mode, .compact)
        XCTAssertEqual(layout.controlHeight(width: 600), 155)
        XCTAssertEqual(settled.height, opened.height, accuracy: 0.001)
        XCTAssertEqual(layout.panelHeight, settled.height - 155, accuracy: 0.001)
        let closed = layout.togglePanel(settled, screen: screen)
        XCTAssertEqual(closed.height, 155)
        XCTAssertEqual(layout.mode, .compact)
    }

    func testCompactControlsStay155WithoutPanelWhenWidened() {
        let layout = MiniPlayerLayout()
        let compact = layout.finishResize(frame(height: 155), screen: screen, bottom: true)
        let resized = MiniPlayerGeometry.resize(compact, edge: .right, delta: CGSize(width: 1000, height: 0),
                                                screen: screen, mode: layout.mode)
        let settled = layout.finishResize(resized, screen: screen, bottom: false)
        XCTAssertEqual(settled.size, CGSize(width: 600, height: 155))
        XCTAssertEqual(layout.mode, .compact)
        XCTAssertFalse(layout.panelOpen)
    }

    func testPanelClosesBelow200InBothModesWithoutChangingMode() {
        for compact in [true, false] {
            let layout = MiniPlayerLayout()
            if compact { _ = layout.finishResize(frame(height: 155), screen: screen, bottom: true) }
            let control = layout.controlHeight(width: 320)
            _ = layout.togglePanel(frame(height: control), screen: screen)
            let minimum = layout.finishResize(frame(height: control + 200), screen: screen, bottom: true)
            XCTAssertTrue(layout.panelOpen)
            XCTAssertEqual(minimum.height, control + 200)
            let closed = layout.finishResize(frame(height: control + 199), screen: screen, bottom: true)
            XCTAssertFalse(layout.panelOpen)
            XCTAssertEqual(closed.height, control)
            XCTAssertEqual(layout.mode, compact ? .compact : .normal)
        }
    }

    func testBottomDragCanOpenNormalPanelAndClosesUndersizedRemainder() {
        let layout = MiniPlayerLayout()
        let undersized = layout.finishResize(frame(height: 519), screen: screen, bottom: true)
        XCTAssertEqual(undersized.height, 320)
        XCTAssertFalse(layout.panelOpen)
        let opened = layout.finishResize(frame(height: 520), screen: screen, bottom: true)
        XCTAssertEqual(opened.height, 520)
        XCTAssertEqual(layout.panelHeight, 200)
        XCTAssertEqual(layout.mode, .normal)
    }

    func testPanelReopensAtLastResizeCheckpointAfterToggleOrAutomaticClose() {
        let layout = MiniPlayerLayout()
        let compact = layout.finishResize(frame(height: 155), screen: screen, bottom: true)
        _ = layout.togglePanel(compact, screen: screen)
        let resized = layout.finishResize(frame(height: 515), screen: screen, bottom: true)
        XCTAssertEqual(layout.panelHeight, 360)
        let closed = layout.togglePanel(resized, screen: screen)
        let reopened = layout.togglePanel(closed, screen: screen)
        XCTAssertEqual(reopened.height, 515)
        let autoClosed = layout.finishResize(frame(height: 354), screen: screen, bottom: true)
        XCTAssertFalse(layout.panelOpen)
        XCTAssertEqual(layout.togglePanel(autoClosed, screen: screen).height, 515)
    }

    func testDefaultPanelTracksWidthUntilResizeCheckpointAndFitsSmallerScreen() {
        let layout = MiniPlayerLayout()
        let opened = layout.togglePanel(frame(height: 320), screen: screen)
        let closed = layout.togglePanel(opened, screen: screen)
        let wider = MiniPlayerGeometry.resize(closed, edge: .right, delta: CGSize(width: 80, height: 0), screen: screen)
        _ = layout.finishResize(wider, screen: screen, bottom: false)
        let reopened = layout.togglePanel(wider, screen: screen)
        XCTAssertEqual(reopened.height, 800)
        XCTAssertEqual(layout.panelHeight, 400)
        _ = layout.finishResize(frame(width: 400, height: 900), screen: screen, bottom: true)
        _ = layout.togglePanel(frame(width: 400, height: 900), screen: screen)
        let smaller = CGRect(x: -1000, y: 20, width: 1440, height: 650)
        let limited = layout.togglePanel(frame(width: 400, height: 400), screen: smaller)
        XCTAssertEqual(limited.height, 650)
        XCTAssertEqual(layout.panelHeight, 250)
        let shut = layout.togglePanel(limited, screen: smaller)
        XCTAssertEqual(layout.togglePanel(shut, screen: screen).height, 900)
    }

    func testSideAndTopResizeKeepPanelHeightAndMode() {
        for compact in [false, true] {
            for edge in [MiniPlayerGeometry.Edge.left, .right, .top] {
                let layout = MiniPlayerLayout()
                if compact { _ = layout.finishResize(frame(height: 155), screen: screen, bottom: true) }
                let control = layout.controlHeight(width: 400)
                let start = layout.finishResize(CGRect(x: -800, y: 300, width: 400, height: control + 250), screen: screen, bottom: false)
                let delta = CGSize(width: edge == .left ? -60 : 60, height: 60)
                let dragged = MiniPlayerGeometry.resize(start, edge: edge, delta: delta, screen: screen,
                                                        mode: layout.mode, panelHeight: layout.panelHeight)
                XCTAssertEqual(dragged.width, 460)
                XCTAssertEqual(dragged.height, (compact ? 155 : 460) + 250)
                XCTAssertEqual(edge == .left ? dragged.maxX : dragged.minX, edge == .left ? start.maxX : start.minX)
                XCTAssertEqual(edge == .top ? dragged.minY : dragged.maxY, edge == .top ? start.minY : start.maxY)
                _ = layout.finishResize(dragged, screen: screen, bottom: false)
                XCTAssertEqual(layout.panelHeight, 250)
                XCTAssertEqual(layout.mode, compact ? .compact : .normal)
            }
        }
    }

    func testNonBottomResizeLocksDisplayedPanelAndCheckpointThroughIntermediateFrames() {
        for compact in [false, true] {
            let edges: [MiniPlayerGeometry.Edge] = [.left, .right, .top, [.top, .left], [.top, .right], [.bottom, .left], [.bottom, .right]]
            for edge in edges {
                let layout = MiniPlayerLayout()
                if compact { _ = layout.finishResize(frame(height: 155), screen: screen, bottom: true) }
                let control = layout.controlHeight(width: 400)
                _ = layout.finishResize(frame(width: 400, height: control + 250), screen: screen, bottom: false)
                layout.resizeEdge = edge
                // Hosting view width and height can arrive in separate layout passes.
                XCTAssertEqual(layout.displayedPanelHeight(in: CGSize(width: 460, height: control + 250)), 250)
                XCTAssertEqual(layout.displayedPanelHeight(in: CGSize(width: 400, height: control + 310)), 250)
                let settled = layout.finishResize(frame(width: 460, height: control + 310), screen: screen, bottom: false)
                XCTAssertEqual(layout.panelHeight, 250)
                XCTAssertEqual(settled.height, layout.controlHeight(width: 460) + 250)
                XCTAssertNil(layout.resizeEdge)
                let closed = layout.togglePanel(settled, screen: screen)
                _ = layout.togglePanel(closed, screen: screen)
                XCTAssertEqual(layout.panelHeight, 250)
            }
        }
    }

    func testNormalEdgesKeepSquareAndOppositeAnchor() {
        let start = CGRect(x: -800, y: 300, width: 400, height: 400)
        let edges: [MiniPlayerGeometry.Edge] = [.left, .right, .top, [.top, .left], [.top, .right], [.bottom, .left], [.bottom, .right]]
        for edge in edges {
            let result = MiniPlayerGeometry.resize(start, edge: edge,
                                                    delta: CGSize(width: 70, height: 80), screen: screen)
            XCTAssertEqual(result.width, result.height)
            XCTAssertTrue((320...600).contains(result.width))
            XCTAssertTrue(screen.contains(result))
            XCTAssertEqual(edge.contains(.left) ? result.maxX : result.minX,
                           edge.contains(.left) ? start.maxX : start.minX)
            XCTAssertEqual(edge.contains(.top) ? result.minY : result.maxY,
                           edge.contains(.top) ? start.minY : start.maxY)
        }
    }

    func testCornersUseEitherAxisAndKeepPanelHeightAndOppositeCorner() {
        let corners: [MiniPlayerGeometry.Edge] = [[.top, .left], [.top, .right], [.bottom, .left], [.bottom, .right]]
        for compact in [false, true] {
            let control: CGFloat = compact ? 155 : 400
            let start = CGRect(x: -800, y: 300, width: 400, height: control + 250)
            for corner in corners {
                for vertical in [false, true] {
                    let delta = CGSize(width: vertical ? 0 : (corner.contains(.left) ? -40 : 40),
                                       height: vertical ? (corner.contains(.top) ? 40 : -40) : 0)
                    let result = MiniPlayerGeometry.resize(start, edge: corner, delta: delta, screen: screen,
                                                            mode: compact ? .compact : .normal, panelHeight: 250)
                    XCTAssertEqual(result.width, 440, accuracy: 0.001)
                    XCTAssertEqual(result.height, (compact ? 155 : 440) + 250)
                    XCTAssertEqual(corner.contains(.left) ? result.maxX : result.minX,
                                   corner.contains(.left) ? start.maxX : start.minX)
                    XCTAssertEqual(corner.contains(.top) ? result.minY : result.maxY,
                                   corner.contains(.top) ? start.minY : start.maxY)
                }
            }
        }
    }

    func testCompactWithoutPanelSidesAndCornersUseOnlyHorizontalMovement() {
        let start = CGRect(x: -800, y: 500, width: 400, height: 155)
        let edges: [MiniPlayerGeometry.Edge] = [.left, .right, [.top, .left], [.top, .right], [.bottom, .left], [.bottom, .right]]
        for edge in edges {
            let vertical = MiniPlayerGeometry.resize(start, edge: edge, delta: CGSize(width: 0, height: 1000),
                                                     screen: screen, mode: .compact)
            XCTAssertEqual(vertical, start)
            let diagonal = MiniPlayerGeometry.resize(start, edge: edge, delta: CGSize(width: 40, height: -1000),
                                                     screen: screen, mode: .compact)
            XCTAssertEqual(diagonal.width, edge.contains(.left) ? 360 : 440)
            XCTAssertEqual(diagonal.height, 155)
            XCTAssertEqual(diagonal.minY, start.minY)
        }
        let bottom = MiniPlayerGeometry.resize(start, edge: .bottom, delta: CGSize(width: 40, height: -100),
                                               screen: screen, mode: .compact)
        XCTAssertEqual(bottom.width, 400)
        XCTAssertEqual(bottom.height, 255)
    }

    func testCompactTopEdgeUsesVerticalDragToResizeWidthAndKeepsHeight() {
        let start = CGRect(x: -800, y: 500, width: 400, height: 155)
        let horizontal = MiniPlayerGeometry.resize(start, edge: .top, delta: CGSize(width: 80, height: 0),
                                                   screen: screen, mode: .compact)
        XCTAssertEqual(horizontal, start)
        let vertical = MiniPlayerGeometry.resize(start, edge: .top, delta: CGSize(width: 0, height: 80),
                                                 screen: screen, mode: .compact)
        XCTAssertEqual(vertical.size, CGSize(width: 480, height: 155))
        XCTAssertEqual(vertical.origin, start.origin)
    }

    func testCompactCornerKeepsCompactControlHeightWhileDraggingAndAfterRelease() {
        let layout = MiniPlayerLayout()
        let start = layout.finishResize(frame(height: 155), screen: screen, bottom: true)
        let dragged = MiniPlayerGeometry.resize(start, edge: [.bottom, .right],
                                                delta: CGSize(width: 160, height: 0), screen: screen, mode: .compact)
        XCTAssertEqual(dragged.width, 480)
        XCTAssertEqual(dragged.height, 155)
        let settled = layout.finishResize(dragged, screen: screen, bottom: false)
        XCTAssertEqual(settled.size, CGSize(width: 480, height: 155))
        XCTAssertEqual(layout.mode, .compact)
    }

    func testCompactCornerDragCannotGoBelowMinimumHeightBeforeRelease() {
        let start = CGRect(x: -800, y: 500, width: 600, height: 155)
        let corners: [MiniPlayerGeometry.Edge] = [[.top, .left], [.top, .right], [.bottom, .left], [.bottom, .right]]
        for corner in corners {
            for vertical in [false, true] {
                let delta = CGSize(width: vertical ? 0 : (corner.contains(.left) ? 1000 : -1000),
                                   height: vertical ? (corner.contains(.top) ? -1000 : 1000) : 0)
                let dragged = MiniPlayerGeometry.resize(start, edge: corner, delta: delta, screen: screen, mode: .compact)
                XCTAssertGreaterThanOrEqual(dragged.height, 155)
                XCTAssertGreaterThanOrEqual(dragged.width, 320)
                XCTAssertEqual(dragged.height, 155)
            }
        }
        let bottom = MiniPlayerGeometry.resize(start, edge: .bottom, delta: CGSize(width: 0, height: 1000),
                                               screen: screen, mode: .compact)
        XCTAssertEqual(bottom.height, 155)
    }

    func testPanelOpeningMovesWindowUpIfNeededAndBottomDragStopsAtScreen() {
        let layout = MiniPlayerLayout()
        let start = CGRect(x: -800, y: 20, width: 320, height: 320)
        let opened = layout.togglePanel(start, screen: screen)
        XCTAssertEqual(opened.height, 640)
        XCTAssertTrue(screen.contains(opened))
        let resized = MiniPlayerGeometry.resize(opened, edge: .bottom, delta: CGSize(width: 100, height: -1000),
                                                screen: screen, mode: layout.mode, panelHeight: layout.panelHeight)
        XCTAssertEqual(resized.minY, screen.minY)
        XCTAssertEqual(resized.maxY, opened.maxY)
        XCTAssertEqual(resized.width, 320)
    }
}
