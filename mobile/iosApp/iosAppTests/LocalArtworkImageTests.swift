import SwiftUI
import UIKit
import XCTest
@testable import Airmedy

final class LocalArtworkImageTests: XCTestCase {
    @MainActor
    func testPlaylistMosaicDoesNotRenderFallbackWhileCoversLoad() throws {
        let tracks = (1...4).map { index in
            LibraryDetailTrack(id: String(index), title: "Track \(index)", artists: "Artist",
                               artworkURL: URL(fileURLWithPath: "/cover-\(index).jpg"))
        }
        let mosaic = LibraryPlaylist(id: "mosaic", name: "Mosaic", tracks: tracks, customArtworkURL: nil)
        let empty = LibraryPlaylist(id: "empty", name: "Empty", tracks: [], customArtworkURL: nil)

        func render(_ playlist: LibraryPlaylist, fallbackTint: Color) throws -> Data {
            var colors = AirmedyColors.light
            colors.textMuted = fallbackTint
            let artwork = LibraryPlaylistArtwork(playlist: playlist, maxPixelSize: 240, cornerRadius: 10, placeholderSize: 26)
                .frame(width: 72, height: 72)
                .environment(\.airmedyColors, colors)
            return try XCTUnwrap(ImageRenderer(content: artwork).uiImage?.pngData())
        }

        XCTAssertEqual(try render(mosaic, fallbackTint: .red), try render(mosaic, fallbackTint: .blue))
        XCTAssertNotEqual(try render(empty, fallbackTint: .red), try render(empty, fallbackTint: .blue))
    }

    func testDecodedThumbnailsAreAvailableSynchronouslyForRecreatedViews() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: url) }
        let png = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).pngData { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        try png.write(to: url)

        XCTAssertNil(LocalArtworkImageState.cached(at: url, maxPixelSize: 160))
        let decoded = await LocalArtworkImageState.thumbnail(at: url, maxPixelSize: 160)
        XCTAssertNotNil(decoded)
        XCTAssertEqual(LocalArtworkImageState.cached(at: url, maxPixelSize: 160)?.url, url)
        // Another size decodes separately rather than reusing a thumbnail of the wrong resolution.
        XCTAssertNil(LocalArtworkImageState.cached(at: url, maxPixelSize: 1024))
        XCTAssertNil(LocalArtworkImageState.cached(at: nil, maxPixelSize: 160))
    }

    @MainActor
    func testArtworkRemainsVisibleUntilReplacementResolves() throws {
        let first = URL(fileURLWithPath: "/first.jpg")
        let second = URL(fileURLWithPath: "/second.jpg")
        let image = try XCTUnwrap(UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).image { _ in }.cgImage)
        var state = LocalArtworkImageState()

        XCTAssertNil(state.displayed(for: first, retainsArtworkWhileLoading: true))
        state.resolve(image, for: first)

        XCTAssertEqual(state.displayed(for: second, retainsArtworkWhileLoading: true)?.url, first)
        XCTAssertNil(state.displayed(for: second, retainsArtworkWhileLoading: false))
        XCTAssertNil(state.displayed(for: nil, retainsArtworkWhileLoading: true))

        state.resolve(image, for: second)
        XCTAssertEqual(state.displayed(for: second, retainsArtworkWhileLoading: true)?.url, second)

        state.resolve(nil, for: first)
        XCTAssertNil(state.displayed(for: first, retainsArtworkWhileLoading: true))
    }
}
