import UIKit
import XCTest
@testable import Airmedy

final class FullScreenPlayerTests: XCTestCase {
    @MainActor
    func testNativeArtworkKeepsItsBlendWhileResizingAndClearsItWhenMotionIsDisabled() throws {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4))
        let first = try XCTUnwrap(renderer.image { _ in }.cgImage)
        let second = try XCTUnwrap(renderer.image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }.cgImage)
        let view = FullScreenArtworkView(frame: CGRect(x: 0, y: 0, width: 300, height: 300))
        let cover = try XCTUnwrap(view.subviews.first)
        let picture = try XCTUnwrap(cover.subviews.first as? UIImageView)
        let placeholder = try XCTUnwrap(cover.subviews.last as? UIImageView)

        view.setArtwork(first, allowsBlend: true, duration: 4)
        XCTAssertNil(cover.layer.animation(forKey: kCATransition))
        XCTAssertTrue(placeholder.isHidden)

        view.setArtwork(second, allowsBlend: true, duration: 4)
        view.frame.size = CGSize(width: 72, height: 72)
        view.setNeedsLayout()
        view.layoutIfNeeded()
        view.setArtwork(second, allowsBlend: true, duration: nil)
        XCTAssertEqual(picture.frame, view.bounds)
        XCTAssertTrue(picture.image?.cgImage === second)
        XCTAssertEqual(cover.layer.animation(forKey: kCATransition)?.duration, 4)

        view.setArtwork(second, allowsBlend: false, duration: 4)
        XCTAssertNil(cover.layer.animation(forKey: kCATransition))
        view.setArtwork(nil, allowsBlend: true, duration: nil)
        XCTAssertNil(picture.image)
        XCTAssertFalse(placeholder.isHidden)
    }

    func testTransportTapStaysInsideTheButtonTarget() {
        XCTAssertTrue(TransportTapStyle.containsTap(at: CGPoint(x: 22, y: 22)))
        XCTAssertTrue(TransportTapStyle.containsTap(at: CGPoint(x: 43, y: 43)))
        XCTAssertFalse(TransportTapStyle.containsTap(at: CGPoint(x: 22, y: -1)))
        XCTAssertFalse(TransportTapStyle.containsTap(at: CGPoint(x: 22, y: 45)))
        XCTAssertFalse(TransportTapStyle.containsTap(at: CGPoint(x: 45, y: 22)))
    }

    func testTransportTapRejectsADragThatStaysInsideTheButton() {
        let start = CGPoint(x: 11, y: 22)
        XCTAssertTrue(TransportTapStyle.isTapMovement(from: start, to: CGPoint(x: 13, y: 23)))
        XCTAssertFalse(TransportTapStyle.isTapMovement(from: start, to: CGPoint(x: 33, y: 22)))
    }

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

    @MainActor
    func testQueueStatusBadgeShowsOneSymbolWithShuffleTakingPrecedence() {
        let cases: [(PlaybackSnapshot.Queue, String?)] = [
            (.init(), nil),
            (.init(repeatMode: .all), "repeat"),
            (.init(repeatMode: .one), "repeat.1"),
            (.init(shuffle: true), "shuffle"),
            (.init(shuffle: true, repeatMode: .all), "shuffle"),
            (.init(shuffle: true, repeatMode: .one), "shuffle")
        ]
        for (queue, expected) in cases {
            let symbol = FullScreenPlayerView.queueStatusBadgeSymbol(for: queue)
            XCTAssertEqual(symbol, expected)
            if let symbol { XCTAssertNotNil(UIImage(systemName: symbol)) }
        }
    }

    @MainActor
    func testQueuePlayingBarsFollowPlaybackReduceMotionAndWindowAttachment() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let indicator = PlayerQueuePlayingBarsView()
        let bars = try XCTUnwrap(indicator.layer.sublayers)
        let scaleKey = "transform.scale.y"
        XCTAssertEqual(bars.count, 3)

        indicator.setPlayback(isPlaying: true, reduceMotion: false)
        XCTAssertTrue(bars.allSatisfy { $0.animationKeys()?.isEmpty ?? true })
        window.addSubview(indicator)
        XCTAssertTrue(bars.allSatisfy { $0.animation(forKey: scaleKey) is CAKeyframeAnimation })

        indicator.setPlayback(isPlaying: false, reduceMotion: false)
        XCTAssertTrue(bars.allSatisfy { $0.animation(forKey: scaleKey) is CABasicAnimation })

        indicator.setPlayback(isPlaying: true, reduceMotion: true)
        XCTAssertTrue(bars.allSatisfy { $0.animationKeys()?.isEmpty ?? true })
        indicator.setPlayback(isPlaying: true, reduceMotion: false)
        XCTAssertTrue(bars.allSatisfy { $0.animation(forKey: scaleKey) is CAKeyframeAnimation })

        indicator.removeFromSuperview()
        XCTAssertTrue(bars.allSatisfy { $0.animationKeys()?.isEmpty ?? true })
    }

    func testQueueDragKeepsItsWidthAndStaysInsideTheVisibleRows() {
        let viewport = CGRect(x: 0, y: 120, width: 393, height: 420)
        let row = PlayerQueueDragGeometry.rowFrame(touchY: 100, grabOffset: 15, height: 52, in: viewport)
        XCTAssertEqual(row, CGRect(x: 0, y: 205, width: 393, height: 52))

        let above = PlayerQueueDragGeometry.rowFrame(touchY: -20, grabOffset: 15, height: 52, in: viewport)
        let below = PlayerQueueDragGeometry.rowFrame(touchY: 510, grabOffset: 15, height: 52, in: viewport)
        XCTAssertEqual(above.minY, viewport.minY)
        XCTAssertEqual(below.maxY, viewport.maxY)
        XCTAssertEqual(above.width, row.width)
        XCTAssertEqual(below.width, row.width)
    }

    func testQueueDragOnlyAutoscrollsNearTheVerticalEdges() {
        XCTAssertLessThan(PlayerQueueDragGeometry.scrollSpeed(touchY: 25, height: 400), 0)
        XCTAssertEqual(PlayerQueueDragGeometry.scrollSpeed(touchY: 200, height: 400), 0)
        XCTAssertGreaterThan(PlayerQueueDragGeometry.scrollSpeed(touchY: 375, height: 400), 0)
    }

    func testQueueReorderCannotBounceBackAgainstAutoscroll() {
        XCTAssertTrue(PlayerQueueDragGeometry.canMove(from: 9, to: 8, centerY: 410, targetMidY: 442, scrollSpeed: -240))
        XCTAssertFalse(PlayerQueueDragGeometry.canMove(from: 8, to: 9, centerY: 496, targetMidY: 494, scrollSpeed: -240))
        XCTAssertTrue(PlayerQueueDragGeometry.canMove(from: 8, to: 9, centerY: 496, targetMidY: 494, scrollSpeed: 240))
        XCTAssertFalse(PlayerQueueDragGeometry.canMove(from: 9, to: 8, centerY: 410, targetMidY: 442, scrollSpeed: 240))
        XCTAssertTrue(PlayerQueueDragGeometry.canMove(from: 8, to: 9, centerY: 496, targetMidY: 494, scrollSpeed: 0))
    }

    @MainActor
    func testQueueReorderKeepsTheTablesScrollOffsetDuringUpwardAutoscroll() {
        let viewport = PlayerQueuePanel.Viewport(frame: CGRect(x: 0, y: 0, width: 393, height: 400))
        let table = viewport.table
        let rows = QueueTableRows()
        table.dataSource = rows
        table.rowHeight = 52
        table.reloadData()
        table.layoutIfNeeded()
        let start = table.contentSize.height
        XCTAssertEqual(start, 52 * CGFloat(rows.ids.count))

        for destination in stride(from: 17, through: 8, by: -1) {
            table.contentOffset.y = CGFloat(destination) * 52
            let offset = table.contentOffset
            let moved = rows.ids.remove(at: destination + 1)
            rows.ids.insert(moved, at: destination)
            viewport.moveRowDuringAutoscroll(from: IndexPath(row: destination + 1, section: 0),
                                             to: IndexPath(row: destination, section: 0), animated: false)
            XCTAssertEqual(table.contentOffset, offset)
            XCTAssertEqual(table.contentSize.height, start)
            XCTAssertEqual(table.indexPathsForVisibleRows?.first?.row, destination)
        }
        XCTAssertEqual(rows.ids[8], 18)
    }

    @MainActor
    func testQueueReorderSlidesTheRowEnteringFromEitherEdgeWithoutMovingTheViewport() throws {
        for destination in [8, 10] {
            let viewport = PlayerQueuePanel.Viewport(frame: CGRect(x: 0, y: 0, width: 393, height: 416))
            let table = viewport.table
            let rows = QueueTableRows()
            table.dataSource = rows
            table.rowHeight = 52
            table.reloadData()
            table.layoutIfNeeded()
            table.contentOffset.y = CGFloat(destination == 8 ? 9 : 2) * 52
            let offset = table.contentOffset
            let source = IndexPath(row: 9, section: 0)
            let target = IndexPath(row: destination, section: 0)
            let moved = rows.ids.remove(at: source.row)
            rows.ids.insert(moved, at: destination)

            viewport.moveRowDuringAutoscroll(from: source, to: target, animated: true)

            XCTAssertEqual(table.contentOffset, offset)
            let entering = try XCTUnwrap(table.cellForRow(at: source))
            XCTAssertEqual(entering.accessibilityIdentifier, String(destination))
            let slide = try XCTUnwrap(
                entering.contentView.layer.animation(forKey: PlayerQueuePanel.Viewport.rowSlideKey) as? CABasicAnimation
            )
            XCTAssertEqual((slide.fromValue as? NSNumber)?.doubleValue, destination == 8 ? -52 : 52)
            XCTAssertEqual((slide.toValue as? NSNumber)?.doubleValue, 0)
        }
    }

    @MainActor
    func testQueueDragPreviewStaysAtTopWhileTheTableCorrectsItsScrollOffset() {
        let viewport = PlayerQueuePanel.Viewport(frame: CGRect(x: 0, y: 0, width: 393, height: 400))
        let table = viewport.table
        table.contentSize = CGSize(width: 393, height: 1_200)
        table.contentOffset.y = 240
        let preview = viewport.showDragPreview(UIView(), forRow: CGRect(x: 0, y: 240, width: 393, height: 52))
        let restingFrame = CGRect(x: 0, y: 0, width: 393, height: 52)
        let previewCenter = CGPoint(x: restingFrame.midX, y: restingFrame.midY)

        // Scrolling up can expose rows whose measured heights correct the offset in either direction.
        for offset: CGFloat in [240, 230, 238, 214, 225, 0] {
            table.contentOffset.y = offset
            XCTAssertEqual(preview.convert(preview.bounds, to: viewport), restingFrame)
            XCTAssertEqual(viewport.convert(previewCenter, to: table).y, previewCenter.y + offset)
        }
    }

    func testQueueReorderKeepsTheCurrentTrackWhenRowsMoveAcrossIt() {
        var queue = PlaybackSnapshot.Queue(trackIDs: ["a", "b", "c"], currentIndex: 1)

        XCTAssertTrue(queue.moveTrack(from: 0, to: 2))
        XCTAssertEqual(queue.trackIDs, ["b", "c", "a"])
        XCTAssertEqual(queue.currentIndex, 0)

        XCTAssertTrue(queue.moveTrack(from: 0, to: 1))
        XCTAssertEqual(queue.trackIDs, ["c", "b", "a"])
        XCTAssertEqual(queue.currentTrackID, "b")
        XCTAssertEqual(queue.currentIndex, 1)
    }

    func testQueueReorderRejectsInvalidRowsAndPreservesAnEmptySelection() {
        var queue = PlaybackSnapshot.Queue(trackIDs: ["a", "b"])

        XCTAssertFalse(queue.moveTrack(from: 0, to: 2))
        XCTAssertFalse(queue.moveTrack(from: -1, to: 0))
        XCTAssertFalse(queue.moveTrack(from: 0, to: 0))
        XCTAssertEqual(queue.trackIDs, ["a", "b"])

        XCTAssertTrue(queue.moveTrack(from: 1, to: 0))
        XCTAssertEqual(queue.trackIDs, ["b", "a"])
        XCTAssertNil(queue.currentTrackID)
        XCTAssertEqual(queue.currentIndex, -1)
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

@MainActor
private final class QueueTableRows: NSObject, UITableViewDataSource {
    var ids = Array(0..<30)

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { ids.count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell()
        cell.accessibilityIdentifier = String(ids[indexPath.row])
        return cell
    }
}
