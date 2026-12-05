import AppKit
import MetalKit
import SwiftUI
import XCTest
@testable import Airmedy

@MainActor
final class FullscreenPlayerTests: XCTestCase {
    func testOpeningVinylMidBlendUsesPreviousCoverAndRemainingTime() throws {
        let previous = NSImage(size: NSSize(width: 20, height: 20))
        let incoming = NSImage(size: previous.size)
        let disc = VinylDiscView(frame: .zero)
        let start = ContinuousClock.now - .seconds(2)
        let blend = FullscreenArtworkBlend(previous: previous, start: start, duration: 4)
        XCTAssertEqual(blend.remainingOpacity(at: start + .seconds(2)), 0.5)
        disc.setArtwork(incoming, blend: blend)
        let outgoing = try XCTUnwrap(disc.layer?.sublayers?.first?.sublayers?.first)
        XCTAssertTrue(outgoing.contents as? NSImage === previous)
        let fade = try XCTUnwrap(outgoing.animation(forKey: "artworkFade"))
        XCTAssertGreaterThan(fade.duration, 0)
        XCTAssertLessThanOrEqual(fade.duration, 2)
        disc.setArtwork(incoming, blend: nil)
        XCTAssertNil(outgoing.animation(forKey: "artworkFade"))
        XCTAssertNil(outgoing.contents)
    }

    func testVinylSeeksRetargetArmWithoutRestartingSpin() throws {
        let disc = VinylDiscView(frame: CGRect(x: 0, y: 0, width: 200, height: 200))
        let arm = VinylArmView(frame: CGRect(x: 0, y: 0, width: 32, height: 110))
        disc.setTransport(isPlaying: true, reduceMotion: false)
        let label = try XCTUnwrap(disc.layer?.sublayers?.first)
        let needle = try XCTUnwrap(arm.layer?.sublayers?.first)
        let start = try XCTUnwrap(label.animation(forKey: "spin")).beginTime
        for degrees in [2.0, 20, 9, 27] {
            arm.move(to: degrees, playing: true, reduced: false)
            disc.setTransport(isPlaying: true, reduceMotion: false)
            XCTAssertEqual(label.animation(forKey: "spin")?.beginTime, start)
            XCTAssertEqual(try XCTUnwrap(needle.value(forKeyPath: "transform.rotation.z") as? Double),
                           -degrees * .pi / 180, accuracy: 0.001)
        }
        XCTAssertNotNil(needle.animation(forKey: "swing"))
        arm.move(to: 27, playing: true, reduced: true)
        XCTAssertNil(needle.animation(forKey: "swing"))
    }

    func testVinylCoastsAndCanResumeMidStop() {
        var rotation = VinylRotation()
        rotation.advance(seconds: 1, playing: true)
        let playingAngle = rotation.angle
        rotation.advance(seconds: 0.5, playing: false)
        XCTAssertGreaterThan(rotation.angle, playingAngle)
        XCTAssertEqual(rotation.speed, 20, accuracy: 0.001)
        let coastingAngle = rotation.angle
        rotation.advance(seconds: 0.1, playing: true)
        XCTAssertGreaterThan(rotation.angle, coastingAngle)
        XCTAssertGreaterThan(rotation.speed, 20)
        rotation.advance(seconds: 2, playing: false)
        XCTAssertEqual(rotation.speed, 0)
        let stoppedAngle = rotation.angle
        rotation.advance(seconds: 10, playing: false)
        XCTAssertEqual(rotation.angle, stoppedAngle)
    }

    func testOpeningFullscreenLyricsMidSongAlignsSingleAndWrappedActiveLines() throws {
        let suite = "Airmedy.LyricsAnchorTests.\(UUID().uuidString)"
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        let appearance = AppearanceState(preferences: preferences)
        appearance.fullscreenLyricsGlow = false

        func activeTextTop(_ text: String, visible: Bool) throws -> Int {
            let timeline = LyricsTimeline(lines: (0..<80).map { index in
                LyricLine(words: [LyricWord(startTime: index * 1_000, endTime: (index + 1) * 1_000,
                                            word: index == 40 ? text : "MMMM")],
                          startTime: index * 1_000, endTime: (index + 1) * 1_000)
            }, format: .lrc)
            var playback = PlaybackSnapshot()
            playback.state = .paused
            playback.position = 40.5
            let host = NSHostingView(rootView: FullscreenLyricsView(
                content: .timed(timeline), credit: LyricsCreditRow.parse("[provider](https://example.com)"),
                auxiliary: nil, choices: LyricsAuxiliaryChoices(),
                playback: playback, isVisible: visible, onSeek: { _, _ in }
            )
            .environment(appearance)
            .environment(\.themePalette, ThemePalette(theme: .dark))
            .background(.black))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 600),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.contentView = host
            func firstBrightRow() -> Int? {
                host.layoutSubtreeIfNeeded()
                guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let scale = CGFloat(bitmap.pixelsHigh) / host.bounds.height
                for y in 0..<bitmap.pixelsHigh {
                    for x in 0..<bitmap.pixelsWide {
                        if let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), color.redComponent > 0.85 {
                            return Int(CGFloat(y) / scale)
                        }
                    }
                }
                return nil
            }
            var top: Int?
            let aligned = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                top = firstBrightRow()
                return top.map { (120...160).contains($0) } ?? false
            }, object: nil)
            wait(for: [aligned], timeout: 2)
            return try XCTUnwrap(top)
        }

        for visible in [false, true] {
            let singleLineTop = try activeTextTop("MMMM", visible: visible)
            let wrappedTop = try activeTextTop("MMMM\nMMMM", visible: visible)
            XCTAssertEqual(Double(singleLineTop), Double(wrappedTop), accuracy: 3)
            XCTAssertTrue((120...160).contains(singleLineTop))
            XCTAssertTrue((120...160).contains(wrappedTop))
        }
    }

    func testLyricsOverscanKeepsFollowPositionAndOutgoingSpringRowsInsideLazyViewport() {
        for height: CGFloat in [200, 320, 600, 900] {
            let viewport = FullscreenLyricsViewport(height: height)
            let visibleAnchor = viewport.followAnchor.y * viewport.scrollHeight - viewport.overscan
            XCTAssertEqual(visibleAnchor, min(120, height / 2), accuracy: 0.001)
            XCTAssertEqual(viewport.topInset - viewport.overscan, visibleAnchor, accuracy: 0.001)
            XCTAssertEqual(viewport.scrollHeight - viewport.bottomInset - viewport.overscan,
                           visibleAnchor, accuracy: 0.001)
            for rowHeight: CGFloat in [48, 96, 160, 280] {
                let anchor = viewport.followAnchor(rowHeight: rowHeight)
                let rowTop = anchor.y * (viewport.scrollHeight - rowHeight) - viewport.overscan
                XCTAssertEqual(rowTop, visibleAnchor, accuracy: 0.001)
            }

            // Scroll jumps first; a viewport-sized spring can still keep the old row visible.
            let oldRowLayoutY = viewport.topInset - height
            XCTAssertGreaterThanOrEqual(oldRowLayoutY, 0)
            var spring = LyricsLineSpring()
            spring.move(rows: [.group(0), .group(1)], reference: .group(1), delta: height, at: 0)
            XCTAssertEqual(oldRowLayoutY + spring.offset(for: .group(0), at: 0) - viewport.overscan,
                           visibleAnchor, accuracy: 0.001)
            XCTAssertLessThan(oldRowLayoutY - viewport.overscan, 0)
        }
    }

    func testPlayerFitsSquareArtworkAndControlsWithinTheViewport() throws {
        let standardWindow = CGSize(width: 1280, height: 800)
        let largeWindow = CGSize(width: 2300, height: 1350)
        for (window, viewport, expected) in [
            (standardWindow, CGSize(width: 608, height: 656), CGSize(width: 432, height: 656)),
            (CGSize(width: 2300, height: 800), CGSize(width: 668, height: 800), CGSize(width: 450, height: 674)),
            (CGSize(width: 664, height: 800), CGSize(width: 300, height: 656), CGSize(width: 300, height: 524)),
            (largeWindow, CGSize(width: 668, height: 1100), CGSize(width: 640, height: 864)),
            (largeWindow, CGSize(width: 668, height: 850), CGSize(width: 626, height: 850))
        ] {
            let layout = FullscreenPlayerLayout(spacing: 24, scale: FullscreenPlayerLayout.scale(for: window))
            let renderer = ImageRenderer(content: layout {
                Color.red
                Color.blue.frame(height: 200)
            })
            renderer.proposedSize = ProposedViewSize(viewport)
            let size = try XCTUnwrap(renderer.nsImage).size
            XCTAssertEqual(size.width, expected.width, accuracy: 0.01)
            XCTAssertEqual(size.height, expected.height, accuracy: 0.01)
            XCTAssertLessThanOrEqual(size.width, viewport.width)
            XCTAssertLessThanOrEqual(size.height, viewport.height)
        }
    }

    func testLyricsDistanceEffectsAndBrowseReadability() {
        for (distance, expectedBlur) in [(-8, 5.5), (-3, 3), (-2, 2), (-1, 1),
                                         (1, 1), (2, 2), (3, 3), (8, 5.5)] {
            let effect = FullscreenLyricAppearance(distance: distance, highlighted: false,
                                                   browsing: false, enhanced: false)
            let index = min(abs(distance), 3)
            XCTAssertEqual(effect.opacity, [1, 0.25, 0.15, 0.1][index])
            XCTAssertEqual(effect.blur, expectedBlur)
            XCTAssertEqual(effect.scale, 1)
            let browsing = FullscreenLyricAppearance(distance: distance, highlighted: false,
                                                     browsing: true, enhanced: true)
            XCTAssertEqual(browsing.opacity, 1)
            XCTAssertEqual(browsing.blur, 0)
            XCTAssertEqual(browsing.scale, 1)
        }
        for enhanced in [false, true] {
            let active = FullscreenLyricAppearance(distance: 2, highlighted: true,
                                                   browsing: false, enhanced: enhanced)
            XCTAssertEqual(active.opacity, 1)
            XCTAssertEqual(active.blur, 0)
            XCTAssertEqual(active.scale, enhanced ? 1 : 1.06)
        }
    }

    func testLyricsBlurKeepsIncreasingBeyondTheThirdLineAndStaysBounded() {
        let effects = (0...20).map {
            FullscreenLyricAppearance(distance: $0, highlighted: false, browsing: false, enhanced: false)
        }
        for distance in 1...9 {
            XCTAssertGreaterThan(effects[distance].blur, effects[distance - 1].blur)
        }
        XCTAssertTrue(effects.allSatisfy { $0.blur <= 6 })
        for distance in 3...20 {
            XCTAssertEqual(effects[distance].opacity, 0.1)
        }
    }

    func testInterludeUsesTheSameDistanceEffectsAsLyrics() {
        let gap = LyricsTimeline.Interlude(startTime: 0, endTime: 7_000, nextGroupIndex: 3)
        let row = LyricsTimeline.Row.interlude(gap)
        for (focus, distance) in [(LyricsTimeline.Row.group(2), 1), (.group(3), 1), (.group(0), 3)] {
            let dots = FullscreenLyricAppearance(row: row, focus: focus, highlighted: false,
                                                 browsing: false, enhanced: true)
            XCTAssertEqual(dots, FullscreenLyricAppearance(distance: distance, highlighted: false,
                                                           browsing: false, enhanced: true))
        }
        let active = FullscreenLyricAppearance(row: row, focus: row, highlighted: true,
                                               browsing: false, enhanced: true)
        XCTAssertEqual(active.blur, 0)
        XCTAssertEqual(active.opacity, 1)
        let browsing = FullscreenLyricAppearance(row: row, focus: .group(0), highlighted: false,
                                                 browsing: true, enhanced: true)
        XCTAssertEqual(browsing.blur, 0)
        XCTAssertEqual(browsing.opacity, 1)
        let next = FullscreenLyricAppearance(row: .group(3), focus: row, highlighted: false,
                                             browsing: false, enhanced: false)
        XCTAssertEqual(next.blur, 1)
    }

    func testScaledLyricsFitInsideThePanelAtDifferentWidths() {
        for width: CGFloat in [240, 400, 604] {
            let inset = FullscreenLyricAppearance.scaleInset(for: width)
            XCTAssertGreaterThan(inset, 0)
            XCTAssertEqual((width - inset) * FullscreenLyricAppearance.activeScale, width, accuracy: 0.001)
        }
    }

    func testLivingArtworkDrawableFollowsRenderScale() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let renderer = try XCTUnwrap(LivingArtworkRenderer(device: device))
        let view = LivingArtworkBackground.ArtworkMetalView(renderer: renderer)
        defer { view.stop() }
        let layer = try XCTUnwrap(view.layer as? CAMetalLayer)
        XCTAssertFalse(layer.presentsWithTransaction)
        XCTAssertFalse(layer.isOpaque)
        // Detached views assume a 2× backing scale; the drawable uses size × scale × 0.75, rounded up.
        for (size, expected) in [(CGSize(width: 1200, height: 800), CGSize(width: 1800, height: 1200)),
                                 (CGSize(width: 601, height: 901), CGSize(width: 902, height: 1352)),
                                 (CGSize(width: 0, height: 0), CGSize(width: 1, height: 1))] {
            view.setFrameSize(size)
            XCTAssertEqual(layer.drawableSize, expected)
        }
    }

    func testTabsOpenSwitchAndDeselectOnClick() {
        var selection: Int?
        let tabs = AppTabs(selection: Binding(get: { selection }, set: { selection = $0 }),
                           options: [0, 1], identifier: "test.tabs",
                           title: { String($0) }, systemImage: { _ in "music.note" })
        tabs.select(index: 0)
        XCTAssertEqual(selection, 0)
        tabs.select(index: 1)
        XCTAssertEqual(selection, 1)
        tabs.select(index: 1)
        XCTAssertNil(selection)
        tabs.select(index: -1)
        tabs.select(index: 2)
        XCTAssertNil(selection)
    }

    func testDeselectingSecondTabWritesNilWithoutSelectingFirstTab() {
        var selection: Int? = 1
        var changes: [Int?] = []
        let tabs = AppTabs(selection: Binding(get: { selection }, set: {
            selection = $0
            changes.append($0)
        }), options: [0, 1], identifier: "test.tabs",
                           title: { String($0) }, systemImage: { _ in "music.note" })

        tabs.select(index: 1)

        XCTAssertNil(selection)
        XCTAssertEqual(changes, [nil])
    }

    func testFullscreenTabsAndDrawerKeepIndependentSelections() {
        let suite = "Airmedy.FullscreenTests.\(UUID().uuidString)"
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        let layout = MainLayoutState(preferences: preferences)

        func activate(_ index: Int) {
            let tabs = AppTabs(selection: Binding(get: { layout.fullscreenPanel }, set: { layout.fullscreenPanel = $0 }),
                               options: [MainLayoutState.Drawer.lyrics, .queue], identifier: "test.tabs",
                               title: { $0.rawValue }, systemImage: { _ in "music.note" })
            tabs.select(index: index)
        }

        layout.toggleDrawer(.lyrics)
        layout.isFullscreenPlayerOpen = true
        XCTAssertNil(layout.fullscreenPanel)
        activate(0)
        XCTAssertEqual(layout.fullscreenPanel, .lyrics)
        activate(1)
        XCTAssertEqual(layout.fullscreenPanel, .queue)
        XCTAssertEqual(layout.drawer, .lyrics)
        layout.isFullscreenPlayerOpen = false
        XCTAssertEqual(layout.drawer, .lyrics)
        layout.closeDrawer()
        XCTAssertEqual(layout.fullscreenPanel, .queue)
        layout.toggleDrawer(.queue)
        layout.isFullscreenPlayerOpen = true
        XCTAssertNil(layout.fullscreenPanel)
        activate(1)
        XCTAssertEqual(layout.fullscreenPanel, .queue)
        activate(1)
        XCTAssertNil(layout.fullscreenPanel)
        XCTAssertEqual(layout.drawer, .queue)
        activate(0)
        layout.fullscreenPanel = nil
        XCTAssertEqual(layout.drawer, .queue)
        activate(1)
        layout.showTrackInfo(Track(id: "selected"))
        XCTAssertFalse(layout.isFullscreenPlayerOpen)
        XCTAssertEqual(layout.drawer, .trackInfo)
        XCTAssertEqual(layout.trackInfoTrack?.id, "selected")
        XCTAssertEqual(layout.fullscreenPanel, .queue)
        layout.closeDrawer()
        XCTAssertEqual(layout.fullscreenPanel, .queue)
        XCTAssertNil(MainLayoutState(preferences: preferences).fullscreenPanel)
    }

    func testReopeningFullscreenStartsWithBothPanelsClosed() {
        let suite = "Airmedy.FullscreenReopenTests.\(UUID().uuidString)"
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        let layout = MainLayoutState(preferences: preferences)
        layout.toggleDrawer(.lyrics)
        for panel in [MainLayoutState.Drawer.lyrics, .queue] {
            layout.isFullscreenPlayerOpen = true
            layout.fullscreenPanel = panel
            layout.isFullscreenPlayerOpen = true
            XCTAssertEqual(layout.fullscreenPanel, panel)
            layout.isFullscreenPlayerOpen = false
            layout.isFullscreenPlayerOpen = true
            XCTAssertNil(layout.fullscreenPanel)
            XCTAssertEqual(layout.drawer, .lyrics)
            layout.isFullscreenPlayerOpen = false
        }
    }

    func testTabBackdropDropsFramesAfterReleaseAndFromAnEarlierPress() {
        let image = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                              space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
        let backdrop = AppTabsBackdrop()
        backdrop.setRequested(true)
        let firstRequest = backdrop.requestID!
        backdrop.receive(image, requestID: firstRequest)
        XCTAssertNotNil(backdrop.image)
        backdrop.setRequested(false)
        backdrop.receive(image, requestID: firstRequest)
        XCTAssertNil(backdrop.image)
        backdrop.setRequested(true)
        let secondRequest = backdrop.requestID!
        backdrop.receive(image, requestID: firstRequest)
        XCTAssertNil(backdrop.image)
        backdrop.receive(image, requestID: secondRequest)
        XCTAssertNotNil(backdrop.image)
        backdrop.setRequested(false)
        XCTAssertNil(backdrop.requestID)
        XCTAssertNil(backdrop.image)
    }

    func testSeekPreviewsUntilReleaseAndCommitsOnlyOnce() {
        var seek = SeekPreviewState()
        seek.begin(trackID: "first")
        seek.preview(20, trackID: "first")
        seek.preview(35, trackID: "first")
        XCTAssertEqual(seek.position, 35)
        XCTAssertEqual(seek.finish(trackID: "first"), 35)
        XCTAssertEqual(seek.position, 35)
        XCTAssertNil(seek.finish(trackID: "first"))
        seek.acknowledge(position: 5, trackID: "first")
        XCTAssertEqual(seek.position, 35)
        seek.acknowledge(position: 35, trackID: "first")
        XCTAssertNil(seek.position)
    }

    func testBackwardSeekKeepsTargetUntilAcknowledgementThenReleasesToPlaybackTicks() {
        var seek = SeekPreviewState()
        seek.begin(trackID: "first")
        seek.preview(15, trackID: "first")
        XCTAssertEqual(seek.finish(trackID: "first"), 15)
        seek.acknowledge(position: 90.5, trackID: "first")
        XCTAssertEqual(seek.position, 15)
        seek.acknowledge(position: 15.5, trackID: "other")
        XCTAssertEqual(seek.position, 15)
        seek.acknowledge(position: 15.5, trackID: "first")
        XCTAssertEqual(seek.position, 15)
        seek.acknowledge(position: 15, trackID: "first")
        XCTAssertNil(seek.position)
        seek.acknowledge(position: 15.5, trackID: "first")
        XCTAssertNil(seek.position)
    }

    func testSeekFailureClearsPreviewButOldFailureCannotCancelNewGesture() {
        var seek = SeekPreviewState()
        seek.preview(25, trackID: "first")
        XCTAssertEqual(seek.finish(trackID: "first"), 25)
        let oldRequest = seek.requestID
        seek.begin(trackID: "first")
        seek.preview(40, trackID: "first")
        seek.failed(requestID: oldRequest)
        seek.acknowledge(position: 40, trackID: "first")
        XCTAssertEqual(seek.position, 40)
        XCTAssertEqual(seek.finish(trackID: "first"), 40)
        seek.failed(requestID: seek.requestID)
        XCTAssertNil(seek.position)
    }

    func testTrackTransitionRejectsTheRestOfAnOldSeekGesture() {
        var seek = SeekPreviewState()
        seek.begin(trackID: "first")
        seek.preview(20, trackID: "first")
        seek.cancelPreview()
        seek.preview(60, trackID: "second")
        XCTAssertNil(seek.position)
        XCTAssertNil(seek.finish(trackID: "second"))
        seek.begin(trackID: "second")
        seek.preview(10, trackID: "second")
        XCTAssertEqual(seek.finish(trackID: "second"), 10)
    }

    func testAccessibleSeekRejectsMissingTrackAndInvalidPosition() {
        var seek = SeekPreviewState()
        seek.preview(25, trackID: "first")
        XCTAssertEqual(seek.finish(trackID: "first"), 25)
        seek.preview(.nan, trackID: "first")
        XCTAssertNil(seek.finish(trackID: "first"))
        seek.preview(10, trackID: nil)
        XCTAssertNil(seek.finish(trackID: nil))
    }
}
