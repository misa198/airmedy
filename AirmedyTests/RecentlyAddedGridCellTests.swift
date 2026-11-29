import AppKit
import SwiftUI
import XCTest
@testable import Airmedy

@MainActor
final class RecentlyAddedGridCellTests: XCTestCase {
    func testDrawerGridKeepsDestinationCardSizesThroughoutNativeResize() async throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 640),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let state = NativeGridDrawerTestState()
        let host = NSHostingView(rootView: NativeGridDrawerTestView(state: state))
        window.contentView = host
        window.orderBack(nil)
        host.layoutSubtreeIfNeeded()
        func findCollection(in view: NSView) -> NSCollectionView? {
            if let collection = view as? NSCollectionView { return collection }
            return view.subviews.lazy.compactMap { findCollection(in: $0) }.first
        }
        let collection = try XCTUnwrap(findCollection(in: host))

        for (inset, side): (CGFloat, CGFloat) in [(320, 194), (0, 220)] {
            withAnimation(.easeInOut(duration: 0.3)) { state.inset = inset }
            for _ in 0..<12 {
                try await Task.sleep(for: .milliseconds(25))
                host.layoutSubtreeIfNeeded()
                XCTAssertEqual(collection.frame.width, 1000 - inset, accuracy: 1)
                let frame = try XCTUnwrap(collection.layoutAttributesForItem(at: IndexPath(item: 0, section: 0))).frame
                XCTAssertEqual(frame.width, side, accuracy: 1)
            }
            // Native clip-view resizing must not replace SwiftUI's target geometry.
            collection.setFrameSize(NSSize(width: 850, height: collection.frame.height))
            XCTAssertEqual(collection.frame.width, 1000 - inset, accuracy: 1)
        }
    }

    func testResizePlacesCardsImmediatelyWithoutAnimation() async throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 840, height: 900),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: VirtualGrid(
            artworkItems: (0..<12).map { Album(id: String($0)) }, configuration: false,
            configureCell: { (_: RecentlyAddedGridCell, _) in }
        ))
        window.contentView = host
        window.orderBack(nil)
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        func findCollection(in view: NSView) -> NSCollectionView? {
            if let collection = view as? NSCollectionView { return collection }
            return view.subviews.lazy.compactMap { findCollection(in: $0) }.first
        }
        let collection = try XCTUnwrap(findCollection(in: host))
        let path = IndexPath(item: 3, section: 0)
        let cell = try XCTUnwrap(collection.item(at: path))
        let original = cell.view.frame
        window.setContentSize(NSSize(width: 680, height: 900))
        host.layoutSubtreeIfNeeded()
        CATransaction.flush()
        try await Task.sleep(for: .milliseconds(50))
        let destination = try XCTUnwrap(collection.layoutAttributesForItem(at: path)).frame
        XCTAssertGreaterThan(destination.minY, original.minY)
        XCTAssertEqual(cell.view.frame.minY, destination.minY, accuracy: 1)
        XCTAssertEqual(cell.view.layer?.presentation()?.frame.minY ?? -1, destination.minY, accuracy: 1)
        XCTAssertNil(cell.view.layer?.animation(forKey: "position"))
        XCTAssertEqual(try XCTUnwrap(cell.view.layer?.presentation()).opacity, 1)
        XCTAssertNil(cell.view.layer?.animation(forKey: "opacity"))
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertTrue(collection.item(at: path) === cell)
        XCTAssertEqual(cell.view.frame.minY, destination.minY, accuracy: 1)

        for width: CGFloat in [840, 680, 839, 1000, 680, 840] {
            window.setContentSize(NSSize(width: width, height: 900))
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(35))
        }
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(collection.item(at: path) === cell)
        XCTAssertEqual(cell.view.frame.minY, original.minY, accuracy: 1)
        XCTAssertEqual(cell.view.frame.minX, original.minX, accuracy: 1)
    }

    func testCardSpacingFollowsNativeViewportDuringDrawerResize() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 640),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: VirtualGrid(
            artworkItems: (0..<12).map { Album(id: String($0)) }, configuration: false,
            configureCell: { (_: RecentlyAddedGridCell, _) in }
        ))
        window.contentView = host
        host.layoutSubtreeIfNeeded()

        func findCollection(in view: NSView) -> NSCollectionView? {
            if let collection = view as? NSCollectionView { return collection }
            return view.subviews.lazy.compactMap { findCollection(in: $0) }.first
        }
        let collection = try XCTUnwrap(findCollection(in: host))

        for (width, columns) in [(1000.0, 4), (840.0, 4), (839.0, 3), (680.0, 3), (1000.0, 4)] {
            window.setContentSize(NSSize(width: width, height: 640))
            host.layoutSubtreeIfNeeded()
            let frames = try (0...columns).map { index in
                try XCTUnwrap(collection.layoutAttributesForItem(at: IndexPath(item: index, section: 0))).frame
            }
            XCTAssertEqual(frames[0].minX, 24, accuracy: 1, "Viewport \(width)")
            XCTAssertEqual(frames[0].height, frames[0].width + 68, accuracy: 1, "Viewport \(width)")
            XCTAssertEqual(frames[columns - 1].maxX, width - 24, accuracy: 1, "Viewport \(width)")
            for index in 1..<columns {
                XCTAssertEqual(frames[index].minY, frames[0].minY, "Viewport \(width)")
                XCTAssertEqual(frames[index].minX - frames[index - 1].maxX, 24, accuracy: 1, "Viewport \(width)")
            }
            XCTAssertEqual(frames[columns].minY - frames[0].maxY, 40, accuracy: 1, "Viewport \(width)")
        }
    }

    func testCardOpensTheAssignedAlbumAndHidesNavigationWithoutOne() throws {
        let cell = RecentlyAddedGridCell()
        let card = cell.view
        card.frame = NSRect(x: 0, y: 0, width: 180, height: 248)
        card.layoutSubtreeIfNeeded()
        var opened: [SidebarDestination] = []
        let cache = NSCache<NSString, CGImage>()

        func configure(albumID: String?, title: String) {
            cell.configure(track: Track(id: "track", albumID: albumID, albumTitle: title),
                           palette: ThemePalette(theme: .light), locale: Locale(identifier: "en"),
                           library: nil, artwork: cache, reduceMotion: true, open: { opened.append($0) },
                           play: {}, accessibilityActions: [], context: { _ in })
        }

        configure(albumID: "first", title: "First Album")
        let albumButton = try XCTUnwrap(card.hitTest(NSPoint(x: 20, y: 90)) as? NSButton)
        XCTAssertTrue(card.hitTest(NSPoint(x: 20, y: 218)) === albumButton)
        albumButton.performClick(nil)
        XCTAssertEqual(opened, [.album("first", "First Album")])

        cell.prepareForReuse()
        XCTAssertTrue(albumButton.isHidden)
        configure(albumID: nil, title: "")
        XCTAssertFalse(card.hitTest(NSPoint(x: 20, y: 90)) === albumButton)
        configure(albumID: "", title: "Missing ID")
        XCTAssertTrue(albumButton.isHidden)
        albumButton.performClick(nil)
        XCTAssertEqual(opened, [.album("first", "First Album")])

        configure(albumID: "second", title: "Second Album")
        albumButton.performClick(nil)
        XCTAssertEqual(opened.last, .album("second", "Second Album"))
    }

    func testHoverRevealsPlayAndZoomsArtworkUntilExitOrReuse() async throws {
        let cell = RecentlyAddedGridCell()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 180, height: 248),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = cell.view
        defer { window.close() }
        cell.view.needsLayout = true
        cell.view.layoutSubtreeIfNeeded()

        let bitmap = try XCTUnwrap(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        bitmap.setFillColor(NSColor.systemBlue.cgColor)
        bitmap.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        let cache = NSCache<NSString, CGImage>()
        cache.setObject(try XCTUnwrap(bitmap.makeImage()), forKey: "cover")
        var plays = 0
        func configure(reduceMotion: Bool) {
            let track = Track(id: "track", albumID: "album", albumTitle: "Album", artworkKey: "cover",
                              artists: [ArtistReference(id: "artist", name: "Artist")])
            cell.configure(track: track, palette: ThemePalette(theme: .light),
                           locale: Locale(identifier: "en"), library: nil, artwork: cache,
                           reduceMotion: reduceMotion, open: { _ in }, play: { plays += 1 },
                           accessibilityActions: [], context: { _ in })
        }
        func hoverEvent(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.enterExitEvent(with: type, location: CGPoint(x: 90, y: 192),
                                                modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
        }

        configure(reduceMotion: false)
        let controls = cell.view.subviews.compactMap { $0 as? NSButton }
        let metadata = cell.view.subviews.compactMap { $0 as? NSTextField }.filter { !$0.isSelectable }.map(\.stringValue)
        XCTAssertTrue(metadata.contains("Album"))
        XCTAssertTrue(metadata.contains("Artist"))
        let cover = try XCTUnwrap(cell.view.subviews.first { $0.frame.size == NSSize(width: 180, height: 180) })
        let coverLayer = try XCTUnwrap(cover.layer)
        XCTAssertEqual(coverLayer.cornerRadius, 14)
        let artwork = try XCTUnwrap(coverLayer.sublayers?.first)
        let play = try XCTUnwrap(controls.first { $0.image != nil })
        let playLayer = try XCTUnwrap(play.layer)
        let enter = try hoverEvent(.mouseEntered)
        let exit = try hoverEvent(.mouseExited)
        window.orderFrontRegardless()
        window.displayIfNeeded()
        CATransaction.flush()
        let cardLayer = try XCTUnwrap(playLayer.superlayer)

        XCTAssertEqual(play.frame.midY - cover.frame.midY, 16, accuracy: 0.001)
        cell.view.mouseEntered(with: enter)
        XCTAssertEqual(artwork.transform.m11, 1.05, accuracy: 0.001)
        XCTAssertEqual(artwork.frame.midX, cover.bounds.midX, accuracy: 0.001)
        XCTAssertEqual(artwork.frame.midY, cover.bounds.midY, accuracy: 0.001)
        let zoomDuration = try XCTUnwrap(artwork.animation(forKey: "transform.scale")).duration
        XCTAssertEqual(zoomDuration, 0.3)
        XCTAssertEqual(play.alphaValue, 1)
        XCTAssertEqual(playLayer.animation(forKey: "opacity")?.duration, zoomDuration)
        XCTAssertEqual(playLayer.animation(forKey: "position")?.duration, zoomDuration)
        XCTAssertEqual(play.frame.midY, cover.frame.midY, accuracy: 0.001)

        var renderedArtwork: CALayer?
        for _ in 0..<20 {
            try await Task.sleep(for: .milliseconds(25))
            if let layer = artwork.presentation(), layer.frame.width > cover.bounds.width + 1 {
                renderedArtwork = layer
                break
            }
        }
        let renderedFrame = try XCTUnwrap(renderedArtwork, "The onscreen artwork layer must actually zoom").frame
        XCTAssertEqual(renderedFrame.midX, cover.bounds.midX, accuracy: 0.01)
        XCTAssertEqual(renderedFrame.midY, cover.bounds.midY, accuracy: 0.01)
        let renderedPlay = try XCTUnwrap(playLayer.presentation()).frame.midY - coverLayer.frame.midY
        let belowArtwork = cardLayer.bounds.midY - coverLayer.frame.midY
        XCTAssertGreaterThan(renderedPlay * belowArtwork, 0, "Play must approach the artwork center from below")
        XCTAssertLessThan(abs(renderedPlay), 16)
        play.performClick(nil)
        XCTAssertEqual(plays, 1)

        cell.view.mouseExited(with: exit)
        XCTAssertEqual(artwork.transform.m11, 1, accuracy: 0.001)
        XCTAssertLessThan(play.alphaValue, 0.01)
        XCTAssertEqual(play.frame.midY - cover.frame.midY, 16, accuracy: 0.001)

        cell.view.mouseEntered(with: enter)
        cell.prepareForReuse()
        XCTAssertEqual(artwork.transform.m11, 1, accuracy: 0.001)
        XCTAssertLessThan(play.alphaValue, 0.01)
        XCTAssertNil(artwork.animation(forKey: "transform.scale"))
        XCTAssertNil(playLayer.animation(forKey: "position"))

        configure(reduceMotion: true)
        cell.view.mouseEntered(with: enter)
        XCTAssertEqual(play.alphaValue, 1)
        XCTAssertEqual(artwork.transform.m11, 1, accuracy: 0.001)
        XCTAssertEqual(play.frame.midY, cover.frame.midY, accuracy: 0.001)
        let playCenter = play.convert(NSPoint(x: play.bounds.midX, y: play.bounds.midY), to: cell.view.superview)
        XCTAssertTrue(cell.view.hitTest(playCenter) === play)
        XCTAssertNil(playLayer.animation(forKey: "opacity"))
    }
}

@Observable @MainActor
private final class NativeGridDrawerTestState {
    var inset: CGFloat = 0
}

private struct NativeGridDrawerTestView: View {
    let state: NativeGridDrawerTestState

    var body: some View {
        VirtualGrid(artworkItems: (0..<50).map { Album(id: String($0)) }, configuration: false,
                    configureCell: { (_: RecentlyAddedGridCell, _) in })
            .modifier(DrawerContentInset(width: state.inset, interpolatesLayout: false))
    }
}
