import AppKit
import SwiftUI
import XCTest
@testable import Airmedy

final class ArtistDetailsTests: XCTestCase {
    func testSQLiteIncludesAllDesktopCreditPathsWithoutDuplicates() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = SQLiteStore()
        try await store.open(url: directory.appendingPathComponent("test.sqlite"))
        defer { try? FileManager.default.removeItem(at: directory) }

        let artist = Artist(id: "artist", name: "Artist", normalizationKey: "artist", sortName: "Artist")
        let guest = Artist(id: "guest", name: "Guest", normalizationKey: "guest", sortName: "Guest")
        let credited = Album(id: "credited", title: "Credited", normalizationKey: "credited",
                             releaseDate: "2023-08", originalDate: "1991")
        let mixed = Album(id: "mixed", title: "Mixed", normalizationKey: "mixed", releaseDate: "2022")

        func track(_ id: String, _ creditedArtist: Artist, _ album: Album? = nil,
                   albumArtist: Artist? = nil) -> TrackImport {
            TrackImport(track: Track(id: id, path: "/fixture/\(id)", title: id, albumID: album?.id,
                                     trackNumber: 2, discNumber: 3),
                        album: album ?? Album(), artists: [creditedArtist],
                        albumArtists: albumArtist.map { [$0] } ?? [], genres: [], composers: [], lyrics: "")
        }

        try await store.persist(track("all-three", artist, credited, albumArtist: artist))
        try await store.persist(track("album-only", guest, credited, albumArtist: artist))
        try await store.persist(track("track-album-artist", guest, mixed, albumArtist: artist))
        try await store.persist(track("unrelated", guest, mixed, albumArtist: guest))
        try await store.persist(track("no-album", artist))

        // Remove the track-level album artist from a song on the artist's credited album.
        try await store.removeTestTrackAlbumCredit(trackID: "album-only")

        let result = try await store.artistDetails(id: artist.id)
        let details = try XCTUnwrap(result)
        XCTAssertEqual(details.name, "Artist")
        XCTAssertEqual(Set(details.albums.map(\.id)), ["credited", "mixed"])
        let album = details.albums.first { $0.id == "credited" }
        XCTAssertEqual(album?.releaseDate, "2023-08")
        XCTAssertEqual(album?.originalDate, "1991")
        XCTAssertEqual(details.tracks.map(\.id).sorted(), ["album-only", "all-three", "no-album", "track-album-artist"])
        XCTAssertEqual(details.tracks.first { $0.id == "album-only" }?.artists.map(\.id), ["guest"])
        XCTAssertEqual(details.tracks.first { $0.id == "all-three" }?.discNumber, 3)
        let missing = try await store.artistDetails(id: "missing")
        XCTAssertNil(missing)
        await store.close()
    }

    func testGroupedOrderMatchesPlaybackAndDoesNotTruncateLargeAlbums() async throws {
        let albums = [
            Album(id: "earlier", title: "A", releaseDate: "2000"),
            Album(id: "b", title: "B", releaseDate: "2020"),
            Album(id: "a", title: "A", releaseDate: "2020"),
            Album(id: "empty", title: "Empty", releaseDate: "2025"),
        ]
        let bigAlbum = (1...600).reversed().map { Track(id: "b\($0)", albumID: "b", trackNumber: $0, duration: 60) }
        let tracks = bigAlbum + [
            Track(id: "no-album", duration: 45),
            Track(id: "a2", albumID: "a", trackNumber: 1, discNumber: 2, duration: 120),
            Track(id: "a1", albumID: "a", trackNumber: 2, duration: 180),
            Track(id: "old", albumID: "earlier"),
        ]
        let grouped = try await GroupedAlbumTracks.prepare(tracks: tracks, albums: albums, locale: Locale(identifier: "en"))
        XCTAssertEqual(grouped.groups.map { $0.album?.id }, ["a", "b", "earlier", nil])
        XCTAssertEqual(grouped.groups.map(\.duration), [300, 36_000, 0, 45])
        XCTAssertEqual(grouped.duration, 36_345)
        XCTAssertEqual(grouped.trackIDs, ["a1", "a2"] + (1...600).map { "b\($0)" } + ["old", "no-album"])
        XCTAssertEqual(grouped.rows.count, 608)
        XCTAssertEqual(Set(grouped.rows.map(\.id)).count, grouped.rows.count)
    }

    func testGenreAndComposerDetailsIncludeOnlyMatchingTracks() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = SQLiteStore()
        try await store.open(url: directory.appendingPathComponent("test.sqlite"))
        defer { try? FileManager.default.removeItem(at: directory) }

        let genre = Genre(id: "shared", name: "Genre", normalizationKey: "genre")
        let composer = Composer(id: "shared", name: "Composer", normalizationKey: "composer")
        let album = Album(id: "album", title: "Album", normalizationKey: "album", releaseDate: "2020", artworkKey: "cover")
        for (id, albumID, genres, composers) in [
            ("both", album.id, [genre], [composer]),
            ("genre-only", album.id, [genre], []),
            ("composer-only", nil, [], [composer]),
            ("neither", album.id, [], []),
        ] as [(String, String?, [Genre], [Composer])] {
            try await store.persist(TrackImport(track: Track(id: id, path: "/fixture/\(id)", title: id, albumID: albumID),
                                               album: album, artists: [], albumArtists: [], genres: genres,
                                               composers: composers, lyrics: ""))
        }

        let genreResult = try await store.genreDetails(id: genre.id)
        let composerResult = try await store.composerDetails(id: composer.id)
        let genreDetails = try XCTUnwrap(genreResult)
        let composerDetails = try XCTUnwrap(composerResult)
        XCTAssertEqual(genreDetails.name, genre.name)
        XCTAssertEqual(composerDetails.name, composer.name)
        XCTAssertEqual(Set(genreDetails.tracks.map(\.id)), ["both", "genre-only"])
        XCTAssertEqual(Set(composerDetails.tracks.map(\.id)), ["both", "composer-only"])
        for details in [genreDetails, composerDetails] {
            XCTAssertEqual(details.albums.map(\.artworkKey), ["cover"])
            XCTAssertNil(details.artworkKey)
        }
        let missingGenre = try await store.genreDetails(id: "missing")
        let missingComposer = try await store.composerDetails(id: "missing")
        XCTAssertNil(missingGenre)
        XCTAssertNil(missingComposer)

        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await store.genreDetails(id: genre.id)
        }
        do {
            _ = try await cancelled.value
            XCTFail("A cancelled detail read should throw")
        } catch is CancellationError {}
        await store.close()
    }

    @MainActor
    func testBackTraversesAlbumAndArtistDetails() {
        let layout = MainLayoutState(preferences: .standard)
        let artist = SidebarDestination.artist("artist", "Artist")
        let album = SidebarDestination.album("album", "Album")

        layout.destination = .artists
        layout.destination = artist
        XCTAssertEqual(layout.destination.sidebarSelection, .artists)
        layout.destination = album
        layout.goBackFromDetail()
        XCTAssertEqual(layout.destination, artist)
        layout.goBackFromDetail()
        XCTAssertEqual(layout.destination, .artists)

        layout.destination = .albums
        layout.destination = album
        layout.destination = artist
        XCTAssertTrue(layout.keepsAlbumsBrowser)
        layout.goBackFromDetail()
        XCTAssertEqual(layout.destination, album)
        layout.goBackFromDetail()
        XCTAssertEqual(layout.destination, .albums)

        for detail in [SidebarDestination.genre("genre", "Genre"), .composer("composer", "Composer")] {
            layout.destination = detail.sidebarSelection
            layout.destination = detail
            layout.destination = album
            layout.goBackFromDetail()
            XCTAssertEqual(layout.destination, detail)
        }
    }
}

private extension SQLiteStore {
    func removeTestTrackAlbumCredit(trackID: String) throws {
        try database().run("DELETE FROM track_album_artists WHERE track_id=?", values: [.text(trackID)])
    }
}
