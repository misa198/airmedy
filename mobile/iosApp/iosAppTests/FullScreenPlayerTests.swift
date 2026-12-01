import UIKit
import XCTest
@testable import Airmedy

final class FullScreenPlayerTests: XCTestCase {
    func testAirPlayOutputUsesRecognizableDeviceSymbols() {
        let routes = [
            ("Thành’s MAC MINI", "macmini"),
            ("Mac Studio", "macstudio"),
            ("MacBook Air", "laptopcomputer"),
            ("iMac", "desktopcomputer"),
            ("Bedroom Apple TV", "appletv"),
            ("HomePod mini", "homepodmini"),
            ("HomePod", "homepod")
        ]
        for (name, symbol) in routes {
            XCTAssertEqual(PlayerAirPlayOutput(portName: name)?.symbol, symbol, name)
            XCTAssertNotNil(UIImage(systemName: symbol), name)
        }
    }

    func testAirPlayOutputRequiresADeviceNameAndUsesTheNativeIconForUnknownModels() throws {
        XCTAssertNil(PlayerAirPlayOutput(portName: "AirPlay"))
        XCTAssertNil(PlayerAirPlayOutput(portName: " airplay\n"))
        XCTAssertNil(PlayerAirPlayOutput(portName: " "))
        let output = try XCTUnwrap(PlayerAirPlayOutput(portName: "Living Room"))
        XCTAssertEqual(output.name, "Living Room")
        XCTAssertNil(output.symbol)
    }

    func testSelectingAnActivePanelRestoresTheArtwork() {
        for panel in [FullScreenPlayerPanel.lyrics, .queue] {
            let selection = panel.toggled(from: nil)
            XCTAssertEqual(selection, panel)
            XCTAssertNil(panel.toggled(from: selection))
        }
    }

    func testSwitchingPanelsKeepsASelection() {
        XCTAssertEqual(FullScreenPlayerPanel.lyrics.toggled(from: .queue), .lyrics)
        XCTAssertEqual(FullScreenPlayerPanel.queue.toggled(from: .lyrics), .queue)
    }

    func testPanelArtworkMovesBetweenCenterAndTopLeading() {
        let portrait = CGSize(width: 360, height: 480)
        let short = CGSize(width: 360, height: 320)
        XCTAssertEqual(FullScreenPlayerView.artworkFrame(in: portrait, metadataHeight: 64, compactSize: 72,
                                                        compact: false, status: .playing),
                       CGRect(x: 0, y: 20, width: 360, height: 360))
        XCTAssertEqual(FullScreenPlayerView.artworkFrame(in: short, metadataHeight: 64, compactSize: 60,
                                                        compact: false, status: .playing),
                       CGRect(x: 60, y: 0, width: 240, height: 240))
        XCTAssertEqual(FullScreenPlayerView.artworkFrame(in: portrait, metadataHeight: 64, compactSize: 72,
                                                        compact: true, status: .paused),
                       CGRect(x: 0, y: 0, width: 72, height: 72))
    }

    func testPausedArtworkShrinksAroundItsCenterAndStaysSmallWhileLoadingPaused() {
        let size = CGSize(width: 360, height: 480)
        let large = FullScreenPlayerView.artworkFrame(in: size, metadataHeight: 64, compactSize: 72,
                                                     compact: false, status: .preparing(startPaused: false))
        for status: PlaybackSnapshot.Status in [.paused, .preparing(startPaused: true)] {
            let small = FullScreenPlayerView.artworkFrame(in: size, metadataHeight: 64, compactSize: 72,
                                                         compact: false, status: status)
            XCTAssertEqual(small.width, large.width * 0.75)
            XCTAssertEqual(small.midX, large.midX)
            XCTAssertEqual(small.midY, large.midY)
        }
    }

    func testDownwardSwipeFromArtworkDismissesThePlayer() {
        XCTAssertEqual(swipe(width: 15, height: 220, startsInMediaArea: true), .dismiss)
        XCTAssertEqual(swipe(width: 5, height: 65, predictedHeight: 500, startsInMediaArea: true), .dismiss)
        XCTAssertNil(swipe(width: 15, height: 65, startsInMediaArea: true))
    }

    func testVerticalDragFollowsTheFingerBackToTheTopWithSidewaysDrift() throws {
        let axis = try XCTUnwrap(FullScreenPlayerSwipe.Axis(translation: CGSize(width: 5, height: 60)))

        let heights: [CGFloat] = [60, 18, 4, 1, 0, -3]
        for height in heights {
            let translation = CGSize(width: 55, height: height)
            XCTAssertEqual(axis.verticalOffset(for: translation), max(0, height))
        }
        XCTAssertNil(swipe(width: 55, height: 4, startsInMediaArea: true, axis: axis))
        XCTAssertEqual(swipe(width: 250, height: 220, startsInMediaArea: true, axis: axis), .dismiss)
    }

    func testOnlyHorizontalSwipesFromMediaAreaChangeTracks() {
        XCTAssertEqual(swipe(width: -70, height: 15, startsInMediaArea: true), .next)
        XCTAssertEqual(swipe(width: 70, height: 15, startsInMediaArea: true), .previous)
        XCTAssertNil(swipe(width: -70, height: 15, startsInMediaArea: false))
        XCTAssertNil(swipe(width: 70, height: 70, startsInMediaArea: true))
    }

    func testHorizontalDragFollowsTheFingerAcrossTheStartingPoint() throws {
        let axis = try XCTUnwrap(FullScreenPlayerSwipe.Axis(translation: CGSize(width: 50, height: 5)))
        let widths: [CGFloat] = [50, 4, 1, 0, -1, -4]
        for width in widths {
            XCTAssertEqual(axis.horizontalOffset(for: CGSize(width: width, height: 25)), width)
        }
        XCTAssertNil(swipe(width: -4, height: 25, startsInMediaArea: true, axis: axis))
    }

    func testMetadataReturnsFromTheReleaseOffsetInBothDirections() {
        let start = Date(timeIntervalSinceReferenceDate: 1)
        for origin: CGFloat in [-64, 64] {
            let motion = FullScreenPlayerMetadataReturn(origin: origin, start: start)
            XCTAssertEqual(motion.offset(at: start), origin)
            let firstFrame = motion.offset(at: start.addingTimeInterval(1.0 / 60))
            XCTAssertGreaterThan(firstFrame / origin, 0.5)
            XCTAssertLessThan(firstFrame / origin, 1)
            XCTAssertEqual(motion.offset(at: start.addingTimeInterval(0.3)), 0, accuracy: 0.001)
        }
    }

    func testSliderTouchKeepsValueUntilHorizontalMovement() {
        var drag = PlayerSlider.Drag(origin: 90)
        XCTAssertNil(drag.update(distance: 0, width: 300, upperBound: 300))
        XCTAssertNil(drag.update(distance: 2, width: 300, upperBound: 300))
        XCTAssertEqual(drag.update(distance: 15, width: 300, upperBound: 300), 105)
        XCTAssertEqual(drag.update(distance: 0, width: 300, upperBound: 300), 90)
    }

    func testVolumeDragClampsAtBothEnds() {
        var drag = PlayerSlider.Drag(origin: 0.25)
        XCTAssertEqual(drag.update(distance: -80, width: 200, upperBound: 1), 0)
        XCTAssertEqual(drag.update(distance: 100, width: 200, upperBound: 1), 0.75)
        XCTAssertEqual(drag.update(distance: 180, width: 200, upperBound: 1), 1)
    }

    func testSliderPressBeginsInterpolatingOnTheFirstFrame() {
        var press = PlayerSliderPress()
        let start = Date(timeIntervalSinceReferenceDate: 1)
        press.move(to: 1, at: start)
        let firstFrame = press.progress(at: start.addingTimeInterval(1.0 / 60))

        XCTAssertEqual(press.progress(at: start), 0)
        XCTAssertGreaterThan(firstFrame, 0)
        XCTAssertLessThan(firstFrame, 1)
        XCTAssertEqual(press.progress(at: start.addingTimeInterval(0.22)), 1, accuracy: 0.0001)
    }

    func testQuickSliderReleaseReversesFromTheCurrentScale() {
        var press = PlayerSliderPress()
        let start = Date(timeIntervalSinceReferenceDate: 1)
        let release = start.addingTimeInterval(0.06)
        press.move(to: 1, at: start)
        let heldProgress = press.progress(at: release)

        press.move(to: 0, at: release)
        XCTAssertGreaterThan(heldProgress, 0)
        XCTAssertEqual(press.progress(at: release), heldProgress)
        XCTAssertLessThan(press.progress(at: release.addingTimeInterval(0.08)), heldProgress)
        XCTAssertEqual(press.progress(at: release.addingTimeInterval(0.25)), 0)
    }

    private func swipe(
        width: CGFloat, height: CGFloat, predictedHeight: CGFloat = 0, startsInMediaArea: Bool,
        axis: FullScreenPlayerSwipe.Axis? = nil
    ) -> FullScreenPlayerSwipe? {
        let translation = CGSize(width: width, height: height)
        return FullScreenPlayerSwipe.action(
            axis: axis ?? FullScreenPlayerSwipe.Axis(translation: translation), translation: translation,
            predictedEnd: CGSize(width: width, height: predictedHeight),
            horizontalVelocity: 0,
            playerHeight: 800,
            startsInMediaArea: startsInMediaArea
        )
    }
}
