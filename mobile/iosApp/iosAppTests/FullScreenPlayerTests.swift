import AVFAudio
import SwiftUI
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
        let transition = PlaybackSnapshot.ArtworkTransition(id: 1, from: nil, to: nil, startedElapsedMs: 0)

        view.setArtwork(first, allowsBlend: true, duration: transition.duration)
        XCTAssertNil(cover.layer.animation(forKey: kCATransition))
        XCTAssertTrue(placeholder.isHidden)

        view.setArtwork(second, allowsBlend: true, duration: transition.duration)
        view.frame.size = CGSize(width: 72, height: 72)
        view.setNeedsLayout()
        view.layoutIfNeeded()
        view.setArtwork(second, allowsBlend: true, duration: nil)
        XCTAssertEqual(picture.frame, view.bounds)
        XCTAssertTrue(picture.image?.cgImage === second)
        XCTAssertEqual(cover.layer.animation(forKey: kCATransition)?.duration, 3)

        view.setArtwork(second, allowsBlend: false, duration: transition.duration)
        XCTAssertNil(cover.layer.animation(forKey: kCATransition))
        view.setArtwork(nil, allowsBlend: true, duration: nil)
        XCTAssertNil(picture.image)
        XCTAssertFalse(placeholder.isHidden)
    }

    @MainActor
    func testOpeningArtworkResumesTheOutgoingCoverAtTheElapsedPoint() throws {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4))
        let first = try XCTUnwrap(renderer.image { _ in }.cgImage)
        let second = try XCTUnwrap(renderer.image { _ in }.cgImage)
        let view = FullScreenArtworkView(frame: CGRect(x: 0, y: 0, width: 300, height: 300))
        let cover = try XCTUnwrap(view.subviews.first)
        let picture = try XCTUnwrap(cover.subviews.first as? UIImageView)
        let placeholder = try XCTUnwrap(cover.subviews.last as? UIImageView)
        let blend = FullScreenArtworkView.EntryBlend(image: first, elapsed: 2, duration: 4)

        view.setArtwork(nil, allowsBlend: true, duration: 4, isResolved: false)
        let before = CACurrentMediaTime()
        view.setArtwork(second, allowsBlend: true, duration: 4, entryBlend: blend)
        let after = CACurrentMediaTime()

        XCTAssertTrue(picture.image?.cgImage === second)
        XCTAssertTrue(placeholder.isHidden)
        XCTAssertNil(cover.layer.animation(forKey: kCATransition))
        let outgoing = try XCTUnwrap(cover.subviews.dropFirst().first as? UIImageView)
        XCTAssertTrue(outgoing.image?.cgImage === first)
        let fade = try XCTUnwrap(outgoing.layer.animation(forKey: "opacity"))
        XCTAssertEqual(fade.duration, 4)
        XCTAssertGreaterThanOrEqual(fade.beginTime + 2, before)
        XCTAssertLessThanOrEqual(fade.beginTime + 2, after)

        view.setArtwork(second, allowsBlend: false, duration: 4, entryBlend: blend)
        XCTAssertNil(outgoing.superview)
        XCTAssertTrue(picture.image?.cgImage === second)
    }

    @MainActor
    func testOpeningArtworkShowsIncomingCoverWhenTheOutgoingCoverOrBlendIsGone() throws {
        let image = try XCTUnwrap(UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).image { _ in }.cgImage)
        let expired = FullScreenArtworkView.EntryBlend(image: image, elapsed: 4, duration: 4)

        for blend in [nil, expired] {
            let view = FullScreenArtworkView(frame: .zero)
            let cover = try XCTUnwrap(view.subviews.first)
            let picture = try XCTUnwrap(cover.subviews.first as? UIImageView)
            let placeholder = try XCTUnwrap(cover.subviews.last as? UIImageView)

            view.setArtwork(nil, allowsBlend: true, duration: 4, isResolved: false)
            view.setArtwork(image, allowsBlend: true, duration: 4, entryBlend: blend)

            XCTAssertEqual(cover.subviews.count, 2)
            XCTAssertNil(cover.layer.animation(forKey: kCATransition))
            XCTAssertTrue(picture.image?.cgImage === image)
            XCTAssertTrue(placeholder.isHidden)
        }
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
            XCTAssertEqual(PlayerAirPlayOutput(portType: .airPlay, portName: name)?.symbol, symbol, name)
            XCTAssertNotNil(UIImage(systemName: symbol), name)
        }
    }

    func testNonAirPlayRoutesStayInactiveEvenWithAnAirPlayDeviceName() {
        for portType in [AVAudioSession.Port.bluetoothA2DP, .bluetoothLE, .bluetoothHFP, .headphones, .builtInSpeaker] {
            XCTAssertNil(PlayerAirPlayOutput(portType: portType, portName: "HomePod"), portType.rawValue)
        }
    }

    func testAirPlayWithoutADestinationNameKeepsTheNativeIcon() throws {
        for name in ["AirPlay", " airplay\n", " "] {
            let output = try XCTUnwrap(PlayerAirPlayOutput(portType: .airPlay, portName: name))
            XCTAssertNil(output.name)
            XCTAssertNil(output.symbol)
        }
        let output = try XCTUnwrap(PlayerAirPlayOutput(portType: .airPlay, portName: "Living Room"))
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
    func testLyricsStayVisibleDuringTemporarySceneInactivity() {
        XCTAssertTrue(FullScreenPlayerView.lyricsAreVisible(panel: .lyrics, scenePhase: .active))
        XCTAssertTrue(FullScreenPlayerView.lyricsAreVisible(panel: .lyrics, scenePhase: .inactive))
        XCTAssertFalse(FullScreenPlayerView.lyricsAreVisible(panel: .lyrics, scenePhase: .background))
        XCTAssertFalse(FullScreenPlayerView.lyricsAreVisible(panel: .queue, scenePhase: .inactive))
        XCTAssertFalse(FullScreenPlayerView.lyricsAreVisible(panel: nil, scenePhase: .inactive))
    }

    @MainActor
    func testMetadataMarqueeKeepsScrollingDuringTemporarySceneInactivity() {
        XCTAssertFalse(PlayerMarqueeText.pausesAnimation(in: .active))
        XCTAssertFalse(PlayerMarqueeText.pausesAnimation(in: .inactive))
        XCTAssertTrue(PlayerMarqueeText.pausesAnimation(in: .background))
    }

    @MainActor
    func testKeepScreenOnRequiresPlayingLyricsInTheForeground() {
        func keepsScreenOn(enabled: Bool = true, panel: FullScreenPlayerPanel? = .lyrics,
                           isPlaying: Bool = true, isSceneActive: Bool = true, isFindingLyrics: Bool = false) -> Bool {
            FullScreenPlayerView.shouldKeepScreenOnForLyrics(enabled: enabled, panel: panel, isPlaying: isPlaying,
                                                            isSceneActive: isSceneActive, isFindingLyrics: isFindingLyrics)
        }

        XCTAssertTrue(keepsScreenOn())
        XCTAssertFalse(keepsScreenOn(enabled: false))
        XCTAssertFalse(keepsScreenOn(panel: nil))
        XCTAssertFalse(keepsScreenOn(panel: .queue))
        XCTAssertFalse(keepsScreenOn(isPlaying: false))
        XCTAssertFalse(keepsScreenOn(isSceneActive: false))
        XCTAssertFalse(keepsScreenOn(isFindingLyrics: true))
    }

    @MainActor
    func testIdleTimerStaysDisabledUntilEveryHoldIsReleased() {
        var disabled = false
        let holds = IdleTimerHolds { disabled = $0 }
        let lyrics = UUID(), dismissedLyrics = UUID(), sync = "sync"

        holds.set(true, for: lyrics)
        holds.set(true, for: sync)
        // Sync finishing must not end the lyrics request.
        holds.set(false, for: sync)
        XCTAssertTrue(disabled)

        // A dismissed player disappearing after a new one appeared keeps the new request.
        holds.set(false, for: dismissedLyrics)
        XCTAssertTrue(disabled)

        holds.set(false, for: lyrics)
        XCTAssertFalse(disabled)
        XCTAssertFalse(holds.isHeld)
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

    func testQueueInsertsOnlyRowsAppendedToTheEnd() {
        XCTAssertEqual(PlayerQueueRowUpdate.appendedRows(from: ["a", "b"], to: ["a", "b", "c", "d"]), 2..<4)
        XCTAssertNil(PlayerQueueRowUpdate.appendedRows(from: [], to: ["a"]))
        XCTAssertNil(PlayerQueueRowUpdate.appendedRows(from: ["a", "b"], to: ["a", "b"]))
        XCTAssertNil(PlayerQueueRowUpdate.appendedRows(from: ["a", "b"], to: ["b", "a", "c"]))
        XCTAssertNil(PlayerQueueRowUpdate.appendedRows(from: ["a", "b"], to: ["a", "c", "b"]))
        XCTAssertNil(PlayerQueueRowUpdate.appendedRows(from: ["a", "b"], to: ["a"]))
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

    func testQueueReorderKeepsTheTableLayoutWhileThePanelGrows() {
        // At rest the 420 pt panel clips an 874 pt table whose inset ends scrolling at the panel's end.
        let resting = PlayerQueueDragGeometry.tableLayout(visible: 420, resting: 420, stable: 874)
        XCTAssertEqual(resting.height, 874)
        XCTAssertEqual(resting.bottomInset, 454)

        // Collapsing the controls grows the panel to 640 pt without resizing the table or its range.
        let reordering = PlayerQueueDragGeometry.tableLayout(visible: 640, resting: 420, stable: 874)
        XCTAssertEqual(reordering.height, resting.height)
        XCTAssertEqual(reordering.bottomInset, resting.bottomInset)

        XCTAssertEqual(PlayerQueueDragGeometry.tableLayout(visible: 420, resting: 420, stable: 0).bottomInset, 0)
    }

    func testQueueKeepsItsRestingHeightUntilThePanelShrinksBackAfterADrop() {
        XCTAssertFalse(PlayerQueueDragGeometry.panelIsAtRest(visible: 640, resting: 420, holding: true, returning: false))
        // Frames of the panel shrinking after the drop must not shorten the scroll range.
        XCTAssertFalse(PlayerQueueDragGeometry.panelIsAtRest(visible: 600, resting: 420, holding: false, returning: true))
        XCTAssertTrue(PlayerQueueDragGeometry.panelIsAtRest(visible: 420, resting: 420, holding: false, returning: true))
        XCTAssertTrue(PlayerQueueDragGeometry.panelIsAtRest(visible: 500, resting: 420, holding: false, returning: false))
    }

    func testDroppedRowBelowTheRestingPanelScrollsBackIntoView() {
        // Dropped at 560-612 while the grown panel showed it; the 420 pt panel at offset 100 ends at 520.
        XCTAssertEqual(PlayerQueueDragGeometry.revealOffset(rowMinY: 560, rowMaxY: 612, offset: 100, visible: 420), 192)
        XCTAssertNil(PlayerQueueDragGeometry.revealOffset(rowMinY: 200, rowMaxY: 252, offset: 100, visible: 420))
        XCTAssertEqual(PlayerQueueDragGeometry.revealOffset(rowMinY: 40, rowMaxY: 92, offset: 100, visible: 420), 40)
    }

    func testQueueDragOnlyAutoscrollsNearTheVerticalEdges() {
        XCTAssertLessThan(PlayerQueueDragGeometry.scrollSpeed(touchY: 25, height: 400), 0)
        XCTAssertEqual(PlayerQueueDragGeometry.scrollSpeed(touchY: 200, height: 400), 0)
        XCTAssertGreaterThan(PlayerQueueDragGeometry.scrollSpeed(touchY: 375, height: 400), 0)
    }

    func testQueueDragAutoscrollsOnlyAfterLeavingTheLiftPoint() {
        XCTAssertFalse(PlayerQueueDragGeometry.armsAutoscroll(touchY: 380, liftY: 380))
        XCTAssertFalse(PlayerQueueDragGeometry.armsAutoscroll(touchY: 388, liftY: 380))
        XCTAssertTrue(PlayerQueueDragGeometry.armsAutoscroll(touchY: 392, liftY: 380))
        XCTAssertTrue(PlayerQueueDragGeometry.armsAutoscroll(touchY: 368, liftY: 380))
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

    @MainActor
    func testContextMenuLiftsTheFullSourceWithATransparentBackground() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let row = UIView(frame: CGRect(x: 0, y: 80, width: 393, height: 52))
        window.addSubview(row)
        let coordinator = LibraryContextMenu<EmptyView, EmptyView>.Coordinator()
        let interaction = UIContextMenuInteraction(delegate: coordinator)
        row.addInteraction(interaction)
        let identifier = UUID() as NSUUID
        let configuration = UIContextMenuConfiguration(identifier: identifier, previewProvider: nil, actionProvider: nil)

        let lift = try XCTUnwrap(coordinator.contextMenuInteraction(interaction, configuration: configuration,
                                                                    highlightPreviewForItemWithIdentifier: identifier))
        let dismissal = try XCTUnwrap(coordinator.contextMenuInteraction(interaction, configuration: configuration,
                                                                         dismissalPreviewForItemWithIdentifier: identifier))
        for preview in [lift, dismissal] {
            XCTAssertEqual(preview.parameters.backgroundColor, .clear)
            XCTAssertTrue(preview.view === row)
            XCTAssertEqual(preview.size, row.bounds.size)
        }
    }

    @MainActor
    func testQueueTrackMenuOnlyOffersQueueEditsForNonCurrentMembers() {
        let queue = PlaybackSnapshot.Queue(trackIDs: ["history", "current", "upcoming"], currentIndex: 1)
        for id in ["history", "upcoming"] {
            let actions = LibraryTrackMenuItems.queueActions(for: id, in: queue, isQueueRow: true)
            XCTAssertTrue(actions.playNext)
            XCTAssertTrue(actions.remove)
            XCTAssertFalse(actions.add)
        }
        for id in ["current", "removed"] {
            let actions = LibraryTrackMenuItems.queueActions(for: id, in: queue, isQueueRow: true)
            XCTAssertFalse(actions.playNext)
            XCTAssertFalse(actions.remove)
            XCTAssertFalse(actions.add)
        }
        let libraryActions = LibraryTrackMenuItems.queueActions(for: "removed", in: queue, isQueueRow: false)
        XCTAssertTrue(libraryActions.playNext)
        XCTAssertTrue(libraryActions.add)
        XCTAssertFalse(libraryActions.remove)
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
