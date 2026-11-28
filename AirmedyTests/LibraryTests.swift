import XCTest
import ImageIO
import UniformTypeIdentifiers
@testable import Airmedy

final class LibraryPolicyTests: XCTestCase {
    func testDesktopNormalizationAndSortCases() {
        for (input, expected) in [("AREA21", "area21"), ("  Artist   Name  ", "artist name"), ("Ánh Nắng", "anh nang"), ("đường", "duong"), ("Björk", "bjork")] {
            XCTAssertEqual(LibraryPolicy.normalizationKey(input), expected)
        }
        for (input, expected) in [("The Beatles", "Beatles"), ("A Night at the Opera", "Night at the Opera"), ("An Awesome Wave", "Awesome Wave"), ("Ánh Nắng", "Anh Nang"), ("...Baby One More Time", "Baby One More Time"), ("Track 2", "Track 0002"), ("Track 10", "Track 0010"), ("100 tracks", "0100 tracks"), ("你好", "你好")] {
            XCTAssertEqual(LibraryPolicy.sort(input), expected)
        }
        XCTAssertEqual(MD5LibraryIdentity().id("/Music/Ánh Nắng.flac"), "ca778641-3dee-3f75-9257-6baea31540ac")
    }

    func testDesktopDelimiterCasesAndAlbumIdentity() throws {
        let defaults = LibrarySettings.defaultDelimiters
        XCTAssertEqual(LibraryPolicy.split("A; B\\\\C, D", delimiters: defaults), ["A", "B", "C", "D"])
        XCTAssertEqual(LibraryPolicy.split("A\\B", delimiters: defaults), ["A\\B"])
        XCTAssertEqual(LibraryPolicy.split("Earth, Wind & Fire", delimiters: [";"]), ["Earth, Wind & Fire"])
        XCTAssertEqual(LibraryPolicy.split("A ; a; B", delimiters: defaults), ["A", "B"])
        XCTAssertEqual(LibraryPolicy.split("  A,B  ", delimiters: []), ["A,B"])
        var settings = LibrarySettings()
        settings.artists = []
        var metadata = MetadataRead(track: Track(), album: Album())
        XCTAssertThrowsError(try LibraryPolicy.build(metadata, settings: settings, identity: MD5LibraryIdentity().id))
        metadata.track.path = "/Music/test.flac"
        metadata.track.rawArtistNames = "A; B"
        metadata.track.rawAlbumArtistNames = "Björk"
        metadata.album.title = "Album"
        let value = try LibraryPolicy.build(metadata, settings: settings, identity: MD5LibraryIdentity().id)
        XCTAssertEqual(value.artists.map(\.name), ["A", "B"])
        XCTAssertEqual(value.album.normalizationKey, "album|" + MD5LibraryIdentity().id("bjork"))
        XCTAssertEqual(value.track.albumID, value.album.id)
        settings.artists = [" "]
        XCTAssertThrowsError(try settings.validate())
        settings.artists = [";", ";"]
        XCTAssertThrowsError(try settings.validate())
    }
}

final class LibraryStorageTests: XCTestCase {
    func testMigrationFromV1AndTypedBindings() async throws {
        let url = try temporaryDatabase()
        let db = try SQLiteConnection(url: url)
        try SQLiteMigrations.apply(Array(SQLiteMigrations.current.prefix(1)), to: db)
        try db.executeScript("CREATE TABLE preserved (value TEXT); INSERT INTO preserved VALUES ('keep');")
        try SQLiteMigrations.apply(SQLiteMigrations.current, to: db)
        try SQLiteMigrations.apply(SQLiteMigrations.current, to: db)
        XCTAssertEqual(try db.integers("SELECT count(*) FROM preserved WHERE value='keep'"), [1])
        let store = SQLiteStore()
        try await store.open(url: url)
        let state = try await store.state()
        XCTAssertEqual(state.settings.artists, [";", "\\\\", ","])
        XCTAssertEqual(state.metadataVersion, 0)
        let folder = AccessibleFolder(id: "folder", path: "/Music/quotes_'%", bookmark: Data([0, 1, 255, 0]))
        try await store.addFolder(folder, replacing: [])
        let saved = try await store.state()
        XCTAssertEqual(saved.folders, [folder])
        let rows = try db.rows("SELECT ? AS nullable, ? AS big, ? AS unicode, ? AS bytes", values: [.null, .integer(Int64.max), .text("nhạc\0end"), .blob(Data())])
        XCTAssertEqual(rows[0]["nullable"], .null)
        XCTAssertEqual(rows[0]["big"], .integer(Int64.max))
        XCTAssertEqual(rows[0]["unicode"], .text("nhạc\0end"))
        XCTAssertEqual(rows[0]["bytes"], .blob(Data()))
        XCTAssertTrue(try db.integers("PRAGMA foreign_key_check").isEmpty)
        await store.close()
    }

    func testImportRollbackRelationshipsReimportAndFolderBoundary() async throws {
        let url = try temporaryDatabase()
        let store = SQLiteStore()
        try await store.open(url: url)
        let db = try SQLiteConnection(url: url)
        var metadata = MetadataRead(track: Track(), album: Album())
        metadata.track.path = "/Music/A/one.flac"
        metadata.track.title = "One"
        metadata.track.rawArtistNames = "Björk; Guest"
        metadata.track.rawAlbumArtistNames = "Björk"
        metadata.album.title = "Album"
        metadata.track.releaseDate = "2024-06"
        metadata.track.originalDate = "1998"
        metadata.album.releaseDate = "2024-06"
        metadata.album.originalDate = "1998"
        metadata.lyrics = "hello"
        let value = try LibraryPolicy.build(metadata, settings: LibrarySettings(), identity: MD5LibraryIdentity().id)
        try await store.persist(value)
        let imported = try await store.lyrics(for: value.track.id)
        XCTAssertEqual(imported.embedded, Lyric(content: "hello", source: "embedded"))
        let ordered = try db.rows("SELECT a.name FROM track_artists t JOIN artists a ON a.id=t.artist_id ORDER BY t.position")
        XCTAssertEqual(ordered.map { $0["name"]!.string }, ["Björk", "Guest"])
        try db.run("UPDATE tracks SET is_favorite=1,play_count=9,created_at='original' WHERE id=?", values: [.text(value.track.id)])
        metadata.track.title = "Changed"
        metadata.lyrics = "[00:01]updated"
        metadata.track.releaseDate = "2024-06-15"
        metadata.album.releaseDate = "2024-06-15"
        try await store.persist(LibraryPolicy.build(metadata, settings: LibrarySettings(), identity: MD5LibraryIdentity().id))
        let reimported = try await store.lyrics(for: value.track.id)
        XCTAssertEqual(reimported.embedded, Lyric(content: "[00:01]updated", source: "embedded"))
        let stored = try await store.tracks(root: nil)
        let albums = try await store.allAlbums()
        XCTAssertEqual(stored.first?.track.releaseDate, "2024-06-15")
        XCTAssertEqual(stored.first?.track.originalDate, "1998")
        XCTAssertEqual(stored.first?.album.releaseDate, "2024-06-15")
        XCTAssertEqual(stored.first?.album.originalDate, "1998")
        XCTAssertEqual(albums.first?.releaseDate, "2024-06-15")
        XCTAssertEqual(albums.first?.originalDate, "1998")
        let row = try XCTUnwrap(db.rows("SELECT * FROM tracks").first)
        XCTAssertEqual(row["title"], .text("Changed"))
        XCTAssertEqual(row["is_favorite"], .integer(1))
        XCTAssertEqual(row["play_count"], .integer(9))
        XCTAssertEqual(row["created_at"], .text("original"))
        var invalid = value
        invalid.track.path = "/Music/A/failed.flac"
        invalid.track.id = "failed"
        invalid.artists.append(invalid.artists[0])
        do { try await store.persist(invalid); XCTFail("Expected junction failure") } catch {}
        XCTAssertEqual(try db.integers("SELECT count(*) FROM tracks"), [1])
        metadata.track.path = "/Music/AB/two.flac"
        try await store.persist(LibraryPolicy.build(metadata, settings: LibrarySettings(), identity: MD5LibraryIdentity().id))
        let deleted = try await store.reconcile(root: "/Music/A", found: [])
        XCTAssertEqual(deleted, [value.track.id])
        let remaining = try await store.tracks(root: nil)
        XCTAssertEqual(remaining.map(\.track.path), ["/Music/AB/two.flac"])
        XCTAssertEqual(try db.integers("SELECT count(*) FROM lyrics"), [1])
        XCTAssertTrue(try db.integers("PRAGMA foreign_key_check").isEmpty)
        await store.close()
    }

    func testReconcileDeletesAcrossBatchesAndKeepsFoundTracks() async throws {
        let url = try temporaryDatabase()
        let store = SQLiteStore()
        try await store.open(url: url)
        let db = try SQLiteConnection(url: url)
        try db.run("""
            WITH RECURSIVE numbers(n) AS (VALUES(0) UNION ALL SELECT n + 1 FROM numbers WHERE n < 501)
            INSERT INTO tracks (id,path,title,sort_title,mtime,created_at,updated_at)
            SELECT 'track-' || n, '/Music/' || n || '.mp3', 'Track', 'Track', 0, '2026-01-01', '2026-01-01' FROM numbers
            """)
        let deleted = try await store.reconcile(root: "/Music", found: ["/Music/0.mp3"])
        XCTAssertEqual(deleted, Set((1...501).map { "track-\($0)" }))
        XCTAssertEqual(try db.integers("SELECT count(*) FROM tracks WHERE id = 'track-0'"), [1])
        XCTAssertEqual(try db.integers("SELECT count(*) FROM tracks"), [1])
        await store.close()
    }

    func testLocalArtistImageUsesAlbumArtistAndSkipsAmbiguousDirectories() async throws {
        let store = SQLiteStore()
        let url = try temporaryDatabase()
        try await store.open(url: url)
        var metadata = MetadataRead(track: Track(), album: Album())
        metadata.track.path = "/Music/Album/one.flac"
        metadata.track.rawArtistNames = "Guest"
        metadata.track.rawAlbumArtistNames = "Album Artist"
        metadata.album.title = "Album"
        try await store.persist(LibraryPolicy.build(metadata, settings: LibrarySettings(), identity: MD5LibraryIdentity().id))
        try await store.setLocalArtwork(key: "first.png", directory: "/Music")
        let db = try SQLiteConnection(url: url)
        XCTAssertEqual(try db.rows("SELECT artwork_key_local AS key FROM artists WHERE name='Album Artist'")[0]["key"], .text("first.png"))
        XCTAssertEqual(try db.rows("SELECT artwork_key_local AS key FROM artists WHERE name='Guest'")[0]["key"], .null)
        metadata.track.path = "/Music/Other/two.flac"
        metadata.track.rawAlbumArtistNames = "Other Artist"
        try await store.persist(LibraryPolicy.build(metadata, settings: LibrarySettings(), identity: MD5LibraryIdentity().id))
        try await store.setLocalArtwork(key: "ambiguous.png", directory: "/Music")
        let keys = try await store.artworkKeys()
        XCTAssertTrue(keys.contains("first.png"))
        XCTAssertFalse(keys.contains("ambiguous.png"))
        await store.close()
    }

    private func temporaryDatabase() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return directory.appendingPathComponent("library.sqlite")
    }
}

final class LibraryMetadataTests: XCTestCase {
    private func fixture(_ name: String) throws -> URL {
        let directory = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "LibraryFixtures", withExtension: "bundle"))
        return directory.appendingPathComponent(name)
    }

    private func scanFile(_ url: URL) throws -> ScanFile {
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        return ScanFile(path: url.path, size: Int64(try XCTUnwrap(values.fileSize)),
                        mtime: Int64(try XCTUnwrap(values.contentModificationDate).timeIntervalSince1970))
    }

    func testReadsEveryDesktopExtensionWithoutChangingFiles() async throws {
        for ext in ["mp3", "flac", "m4a", "wav", "ogg", "opus", "aiff", "aif", "ape", "wv", "dsf", "dff"] {
            let url = try fixture("sample." + ext)
            let before = try Data(contentsOf: url)
            let metadata = try await TagLibMetadataExtractor().extract(scanFile(url))
            XCTAssertGreaterThan(metadata.track.sampleRate, 0, ext)
            XCTAssertGreaterThan(metadata.track.bitrate, 0, ext)
            XCTAssertEqual(try Data(contentsOf: url), before, ext)
            if ["dsf", "dff"].contains(ext) { XCTAssertEqual(metadata.track.codec, "dsd") }
        }
        let alac = try await TagLibMetadataExtractor().extract(scanFile(fixture("lossless.m4a")))
        XCTAssertEqual(alac.track.codec, "alac")
        XCTAssertGreaterThan(alac.track.bitDepth, 0)
        let aac = try await TagLibMetadataExtractor().extract(scanFile(fixture("sample.m4a")))
        XCTAssertEqual(aac.track.codec, "aac")
        let flac = try await TagLibMetadataExtractor().extract(scanFile(fixture("sample.flac")))
        XCTAssertEqual(flac.track.title, "The Track 2")
        XCTAssertEqual(flac.track.sortTitle, "Track 0002")
        XCTAssertEqual(flac.track.trackNumber, 3)
        XCTAssertEqual(flac.track.totalTracks, 12)
        XCTAssertEqual(flac.track.rawComposerNames, "Đường")
        XCTAssertEqual(flac.lyrics, "[00:01.00]Hello")
        XCTAssertEqual(flac.track.releaseDate, "2024")
        XCTAssertEqual(flac.track.originalDate, "2024")
        XCTAssertEqual(flac.album.releaseDate, "2024")
        XCTAssertEqual(flac.album.originalDate, "2024")
    }

    func testReleaseAndOriginalDatePrecedencePreservesPartialDates() {
        let cases: [([String: [String]], String, String)] = [
            (["TDRL": ["2024-06"], "RELEASEDATE": ["2023"], "TDRC": ["2021"],
              "TDOR": ["1997"], "ORIGINALDATE": ["1980"], "TORY": ["1970"]], "2024-06", "1997"),
            (["RELEASEDATE": ["2024-02-29T13:05:00Z"], "DATE": ["2020"], "ORIGINALDATE": ["1998-05"]], "2024-02-29", "1998-05"),
            (["RELEASEDATE": ["2023-02-29"], "TDRC": ["2021-07"], "DATE": ["2020"], "TORY": ["1970"]], "2021-07", "1970"),
            (["DATE": ["2020-13", " 2020-09 "], "TYER": ["2019"], "ORIGINALDATE": [""]], "2020-09", "2020-09"),
            (["DATE": ["2020-01-32"], "TYER": ["2019"]], "2019", "2019"),
            (["YEAR": ["2018"]], "2018", "2018"),
            (["ORIGINALDATE": ["1990"]], "", "1990"),
            (["DATE": ["0000", "2020 junk"]], "", ""),
        ]
        for (tags, release, original) in cases {
            let dates = TagLibMetadataExtractor.dates(from: tags)
            XCTAssertEqual(dates.release, release, "\(tags)")
            XCTAssertEqual(dates.original, original, "\(tags)")
        }
    }

    func testMultiFrameTagsArtworkAndInvalidFile() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let result = try await TagLibMetadataExtractor().extract(scanFile(fixture("multi.flac")))
        XCTAssertEqual(result.track.rawArtistNames, "Artist A; Artist B")
        let bad = directory.appendingPathComponent("bad.mp3")
        try Data("not audio".utf8).write(to: bad)
        do { _ = try await TagLibMetadataExtractor().extract(scanFile(bad)); XCTFail("Expected corrupt file") } catch {}
        let cover = try await TagLibMetadataExtractor().extract(scanFile(fixture("cover.mp3")))
        let image = try XCTUnwrap(cover.artwork)
        let cache = DiskArtworkCache(directory: directory.appendingPathComponent("artwork"))
        let key = try await cache.save(image)
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.appendingPathComponent("artwork/" + key).path))
        let thumbnail = try await cache.artwork(for: key, size: .small)
        XCTAssertFalse(try XCTUnwrap(thumbnail).isEmpty)
        let invalidThumbnail = try await cache.artwork(for: "../cover.mp3", size: .small)
        XCTAssertNil(invalidThumbnail)
        try await cache.cleanup { [key] }
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.appendingPathComponent("artwork/" + key).path))
        try await cache.cleanup { [] }
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("artwork/" + key).path))
        let missingThumbnail = try await cache.artwork(for: key, size: .small)
        XCTAssertNil(missingThumbnail)
        do { _ = try await cache.save(Data("not an image".utf8)); XCTFail("Expected invalid artwork") } catch {}
    }
}

final class ArtworkCacheVariantTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: directory) }

    private func png(width: Int, height: Int) throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.8, green: 0.2, blue: 0.1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try XCTUnwrap(context.makeImage())
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    private func dimensions(_ data: Data?) throws -> (Int, Int, String) {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(try XCTUnwrap(data) as CFData, nil))
        let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        return (try XCTUnwrap(properties[kCGImagePropertyPixelWidth] as? Int),
                try XCTUnwrap(properties[kCGImagePropertyPixelHeight] as? Int),
                try XCTUnwrap(CGImageSourceGetType(source)) as String)
    }

    private func url(_ name: String) -> URL { directory.appendingPathComponent(name) }
    private func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: url(name).path) }

    func testSaveCreatesSmallAndMediumJPEGVariantsPreservingAspectRatio() async throws {
        let cache = DiskArtworkCache(directory: directory)
        let key = try await cache.save(try png(width: 1000, height: 800))
        XCTAssertTrue(key.hasSuffix(".png"))
        let hash = String(key.dropLast(4))
        XCTAssertTrue(exists(key))
        XCTAssertTrue(exists(hash + "_sm.jpg"))
        XCTAssertTrue(exists(hash + "_md.jpg"))
        let small = try dimensions(try Data(contentsOf: url(hash + "_sm.jpg")))
        XCTAssertEqual(small.0, 64); XCTAssertEqual(small.1, 51, accuracy: 1); XCTAssertEqual(small.2, UTType.jpeg.identifier)
        let medium = try dimensions(try await cache.artwork(for: key, size: .medium))
        XCTAssertEqual(medium.0, 640); XCTAssertEqual(medium.1, 512); XCTAssertEqual(medium.2, UTType.jpeg.identifier)
    }

    func testVariantsNeverUpscaleSmallArtwork() async throws {
        let cache = DiskArtworkCache(directory: directory)
        let key = try await cache.save(try png(width: 40, height: 20))
        let medium = try dimensions(try await cache.artwork(for: key, size: .medium))
        XCTAssertEqual(medium.0, 40); XCTAssertEqual(medium.1, 20)
    }

    func testMissingVariantIsRegeneratedFromOriginal() async throws {
        let cache = DiskArtworkCache(directory: directory)
        let key = try await cache.save(try png(width: 800, height: 800))
        let hash = String(key.dropLast(4))
        try FileManager.default.removeItem(at: url(hash + "_md.jpg"))
        let medium = try dimensions(try await cache.artwork(for: key, size: .medium))
        XCTAssertEqual(medium.0, 640)
        XCTAssertTrue(exists(hash + "_md.jpg"))
        try FileManager.default.removeItem(at: url(key))
        try FileManager.default.removeItem(at: url(hash + "_sm.jpg"))
        let missing = try await cache.artwork(for: key, size: .small)
        XCTAssertNil(missing)
    }

    func testCleanupKeepsActiveVariantsAndRemovesOrphans() async throws {
        let cache = DiskArtworkCache(directory: directory)
        let active = try await cache.save(try png(width: 200, height: 200))
        let orphan = try await cache.save(try png(width: 300, height: 100))
        // A webp original's variants must survive too (desktop only kept jpg/png).
        let webpHash = String(repeating: "a", count: 64)
        for name in [webpHash + ".webp", webpHash + "_sm.jpg", webpHash + "_md.jpg", "stray_sm.jpg"] {
            try Data([1]).write(to: url(name))
        }
        try await cache.cleanup { [active, webpHash + ".webp"] }
        let activeHash = String(active.dropLast(4)), orphanHash = String(orphan.dropLast(4))
        for name in [active, activeHash + "_sm.jpg", activeHash + "_md.jpg", webpHash + ".webp", webpHash + "_sm.jpg", webpHash + "_md.jpg"] {
            XCTAssertTrue(exists(name), name)
        }
        for name in [orphan, orphanHash + "_sm.jpg", orphanHash + "_md.jpg", "stray_sm.jpg"] {
            XCTAssertFalse(exists(name), name)
        }
    }
}
