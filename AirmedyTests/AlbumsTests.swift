import AppKit
import XCTest
@testable import Airmedy

final class AlbumsTests: XCTestCase {
    @MainActor
    func testScrollPositionPrefersItemIdentityAndFallsBackToTheNearestIndex() {
        let anchor = LibraryScrollPosition<Album.ID>.Anchor(id: "saved", index: 2, offset: 7)
        let first = Album(id: "first")
        let second = Album(id: "second")
        let third = Album(id: "third")
        XCTAssertEqual(anchor.index(in: [Album(id: "saved"), first, second, third]), 0)
        XCTAssertEqual(anchor.index(in: [first, second, third]), 2)
        XCTAssertEqual(anchor.index(in: [first, second]), 1)
        XCTAssertNil(anchor.index(in: [Album]()))
    }

    @MainActor
    func testAlbumsBrowserStaysMountedUntilLeavingItsNavigationPath() {
        let layout = MainLayoutState(preferences: .standard)
        let first = SidebarDestination.album("one", "One")
        let second = SidebarDestination.album("two", "Two")
        XCTAssertFalse(layout.keepsAlbumsBrowser)
        layout.destination = .albums
        XCTAssertTrue(layout.keepsAlbumsBrowser)
        layout.destination = first
        XCTAssertTrue(layout.keepsAlbumsBrowser)
        layout.destination = second
        XCTAssertTrue(layout.keepsAlbumsBrowser)
        layout.goBackFromDetail()
        XCTAssertTrue(layout.keepsAlbumsBrowser)
        layout.goBackFromDetail()
        XCTAssertEqual(layout.destination, .albums)
        XCTAssertTrue(layout.keepsAlbumsBrowser)
        layout.destination = first
        layout.destination = .search
        XCTAssertFalse(layout.keepsAlbumsBrowser)
        layout.destination = first
        XCTAssertFalse(layout.keepsAlbumsBrowser)
    }

    @MainActor
    func testAlbumBackReturnsToTheOpeningScreen() {
        let layout = MainLayoutState(preferences: .standard)
        let first = SidebarDestination.album("one", "One")
        let second = SidebarDestination.album("two", "Two")
        layout.destination = .search
        layout.destination = first
        layout.destination = second
        layout.goBackFromDetail()
        XCTAssertEqual(layout.destination, first)
        layout.goBackFromDetail()
        XCTAssertEqual(layout.destination, .search)
        layout.destination = .recentlyAdded
        layout.destination = second
        layout.goBackFromDetail()
        XCTAssertEqual(layout.destination, .recentlyAdded)
    }

    func testDetailSearchMatchesTitleAndArtistAcrossTheFullAlbum() async throws {
        let tracks = (0..<102).map { Track(id: "\($0)", title: "Song", albumTitle: "Ánh") } + [
            Track(id: "title", title: "Ánh sáng"),
            Track(id: "artist", title: "Song", rawArtistNames: "Đặng Ánh"),
        ]
        let results = try await TrackTableOptions.display(tracks, query: "anh", sort: nil, descending: false,
                                                          locale: Locale(identifier: "vi"), includeAlbum: false)
        XCTAssertEqual(results.map(\.id), ["title", "artist"])
    }

    @MainActor
    func testResizedColumnsKeepTheirWidthsWhenViewportChangesOrColumnsAreHidden() throws {
        let saved = AlbumColumnWidths(number: 60, columns: [.title: 400, .artist: 210, .year: 20])
        let preferred = try JSONDecoder().decode(AlbumColumnWidths.self, from: JSONEncoder().encode(saved))
        let narrow = AlbumListLayout(width: 510, columns: [.title, .artist, .year], preferred: preferred)
        XCTAssertEqual(narrow.numberWidth, 60)
        XCTAssertEqual(narrow.width(for: .title), 400)
        XCTAssertEqual(narrow.width(for: .artist), 210)
        XCTAssertEqual(narrow.width(for: .year), 70)
        XCTAssertEqual(narrow.contentWidth, 740)

        let hiddenArtist = AlbumListLayout(width: 900, columns: [.title, .year], preferred: preferred)
        XCTAssertEqual(hiddenArtist.width(for: .title), 400)
        XCTAssertEqual(hiddenArtist.contentWidth, 900)
        let restoredArtist = AlbumListLayout(width: 900, columns: [.title, .artist, .year], preferred: preferred)
        XCTAssertEqual(restoredArtist.width(for: .artist), 210)
        XCTAssertEqual(restoredArtist.contentWidth, 900)
    }

    @MainActor
    func testAlbumRowSharesTrackTitleFontArtworkAndPlaybackIcon() throws {
        let width: CGFloat = 480
        let area = NSRect(x: 0, y: 0, width: width, height: LibraryTableStyle.rowHeight)
        let palette = ThemePalette(theme: .light)
        let locale = Locale(identifier: "en")
        let cache = NSCache<NSString, CGImage>()
        let track = Track(id: "track", title: "Example")
        let viewport = TrackTableViewport(tracks: [track], columns: [.title], widths: [.title: width - 48],
                                          width: width, viewport: width, offset: 0, rowHeight: area.height,
                                          compact: false, library: nil, currentID: nil, playing: false,
                                          favoritePending: [], palette: palette, locale: locale,
                                          play: { _ in }, toggleFavorite: { _ in }, open: { _ in })
        let trackRow = TrackNativeRow(frame: area)
        trackRow.positionPinnedColumns(viewport)
        trackRow.configure(viewport, track: track, index: 0, cache: cache)

        let library = LibraryService(repository: SQLiteStore(), files: NativeLibraryFiles(),
                                     extractor: TagLibMetadataExtractor(), artwork: DiskArtworkCache(directory: FileManager.default.temporaryDirectory),
                                     identity: MD5LibraryIdentity())
        let albumRow = AlbumListCell(frame: area)
        albumRow.columns = AlbumListLayout(width: width, columns: [.title])
        let album = Album(id: "album", title: "Example")
        albumRow.configure(album, index: 0, compact: false, palette: palette, locale: locale,
                           library: library, cache: cache, open: { _ in }, play: {})
        albumRow.layoutSubtreeIfNeeded()
        XCTAssertEqual(albumRow.subviews.compactMap { $0 as? NSButton }.count, 3)

        let middle = try XCTUnwrap(trackRow.subviews.first)
        let trackTitle = try XCTUnwrap(middle.subviews.compactMap { $0 as? NSTextField }.first)
        let albumTitle = try XCTUnwrap(albumRow.subviews.compactMap { $0 as? LibraryTableLinkButton }.first)
        XCTAssertEqual(albumTitle.font, trackTitle.font)
        XCTAssertEqual(albumTitle.frame.minX, trackTitle.frame.minX + middle.frame.minX)
        let trackCover = try XCTUnwrap(middle.subviews.compactMap { $0 as? NSImageView }.first)
        let albumCover = try XCTUnwrap(albumRow.subviews.compactMap { $0 as? NSImageView }.first)
        XCTAssertEqual(albumCover.frame, trackCover.frame.offsetBy(dx: middle.frame.minX, dy: 0))

        let event = try XCTUnwrap(NSEvent.enterExitEvent(with: .mouseEntered, location: .zero,
                                                        modifierFlags: [], timestamp: 0, windowNumber: 0,
                                                        context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
        trackRow.mouseEntered(with: event)
        albumRow.mouseEntered(with: event)
        let albumPlay = try XCTUnwrap(albumRow.subviews.compactMap { $0 as? GridPlayButton }.first)
        XCTAssertNotNil(albumPlay.image)
        XCTAssertTrue(albumPlay.image === trackRow.button(.number)?.image)

        albumRow.frame.size.height = LibraryTableStyle.compactRowHeight
        albumRow.configure(album, index: 0, compact: true, palette: palette, locale: locale,
                           library: library, cache: cache, open: { _ in }, play: {})
        albumRow.layoutSubtreeIfNeeded()
        XCTAssertTrue(albumCover.isHidden)
        XCTAssertEqual(albumTitle.frame.minX, trackCover.frame.minX + middle.frame.minX)
        XCTAssertEqual(albumTitle.frame.midY, albumRow.bounds.midY)

        albumRow.frame.size.height = LibraryTableStyle.rowHeight
        albumRow.configure(album, index: 0, compact: false, palette: palette, locale: locale,
                           library: library, cache: cache, open: { _ in }, play: {})
        albumRow.layoutSubtreeIfNeeded()
        XCTAssertFalse(albumCover.isHidden)
        XCTAssertEqual(albumTitle.frame.minX, trackTitle.frame.minX + middle.frame.minX)
    }

    func testFilterMatchesFoldedTitleAndEveryCreditAndSortsWithStableTies() async {
        let primary = Artist(id: "one", name: "The Band", normalizationKey: "one", sortName: "Band")
        let guest = Artist(id: "two", name: "Đặng", normalizationKey: "two", sortName: "Dang")
        let albums = [
            Album(id: "c", title: "Zebra", releaseDate: "2001-12", artists: [guest], dateAdded: Date(timeIntervalSince1970: 3)),
            Album(id: "b", title: "The Album", sortTitle: "Album", releaseDate: "2001", artists: [primary, guest],
                  dateAdded: Date(timeIntervalSince1970: 2)),
            Album(id: "a", title: "Ánh", releaseDate: "2020", artists: [primary]),
        ]
        let locale = Locale(identifier: "en")
        let byYear = await AlbumFilter(query: "dang", column: .year, descending: true, locale: locale).apply(to: albums)
        let byTitle = await AlbumFilter(query: "anh", column: .title, descending: false, locale: locale).apply(to: albums)
        let byArtist = await AlbumFilter(query: "", column: .artist, descending: false, locale: locale).apply(to: albums)
        let byDate = await AlbumFilter(query: "", column: .dateAdded, descending: true, locale: locale).apply(to: albums)
        XCTAssertEqual(byYear.map(\.id), ["b", "c"])
        XCTAssertEqual(byTitle.map(\.id), ["a"])
        XCTAssertEqual(byArtist.map(\.id), ["b", "a", "c"])
        XCTAssertEqual(byDate.map(\.id), ["c", "b", "a"])
    }
}
