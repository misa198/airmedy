import XCTest
@testable import Airmedy

final class SQLiteTests: XCTestCase {
    func testEntityExplorerListsUseStoredIdentityAndSortOrder() async throws {
        let url = try temporaryURL()
        let store = SQLiteStore()
        try await store.open(url: url)
        let db = try SQLiteConnection(url: url)
        for (id, name, sort) in [("z", "Zebra", "Zebra"), ("a", "Ánh", "Anh")] {
            try db.run("INSERT INTO artists (id,name,sort_name,normalization_key,created_at,updated_at) VALUES (?,?,?,?,?,?)",
                       values: [.text(id), .text(name), .text(sort), .text(id), .text("2026-01-01"), .text("2026-01-01")])
        }
        for (id, title, sort) in [("z", "The Zebra", "Zebra"), ("a", "An Album", "Album")] {
            try db.run("INSERT INTO albums (id,title,sort_title,normalization_key,created_at,updated_at) VALUES (?,?,?,?,?,?)",
                       values: [.text(id), .text(title), .text(sort), .text(id), .text("2026-01-01"), .text("2026-01-01")])
        }
        for table in ["genres", "composers"] {
            for (id, name) in [("z", "Zebra"), ("a", "Ambient")] {
                try db.run("INSERT INTO \(table) (id,name,normalization_key) VALUES (?,?,?)",
                           values: [.text(id), .text(name), .text(id)])
            }
        }
        let artists = try await store.allArtists()
        let albums = try await store.allAlbums()
        let genres = try await store.allGenres()
        let composers = try await store.allComposers()
        XCTAssertEqual(artists.map(\.id), ["a", "z"])
        XCTAssertEqual(albums.map(\.id), ["a", "z"])
        XCTAssertEqual(albums.map(\.title), ["An Album", "The Zebra"])
        XCTAssertEqual(genres.map(\.name), ["Ambient", "Zebra"])
        XCTAssertEqual(composers.map(\.name), ["Ambient", "Zebra"])
        await store.close()
    }

    func testTrackTableProjectionAndPageOrder() async throws {
        let url = try temporaryURL()
        let store = SQLiteStore()
        try await store.open(url: url)
        let db = try SQLiteConnection(url: url)
        let dateAdded = Date(timeIntervalSince1970: 1_767_225_600.125)
        XCTAssertEqual(try db.integers("SELECT count(*) FROM pragma_table_info('tracks') WHERE name='year'"), [0])
        XCTAssertEqual(try db.integers("SELECT count(*) FROM pragma_table_info('albums') WHERE name='year'"), [0])
        try db.run("""
            INSERT INTO albums (id,title,sort_title,normalization_key,artwork_key,release_date,original_date,created_at,updated_at)
            VALUES ('album','The Album','Album','album','cover','2024-06','1998','2026-01-01','2026-01-01')
            """)
        try db.run("""
            INSERT INTO tracks (id,path,title,sort_title,album_id,isrc,release_date,original_date,play_count,disc_number,
                track_number,raw_genre_names,raw_album_artist_names,raw_composer_names,mtime,created_at,updated_at)
            VALUES ('b','/b','B','B','album','GBAYE9200070','2026-01','1998-06-15',12,2,4,'Pop','Artist','Composer',0,
                ?,'2026-01-01'),
                ('a','/a','A','A',NULL,'','','',0,0,0,'','','',0,'2026-01-01T02:00:00.125+02:00','2026-01-01')
            """, values: [.text(SQLiteStore.timestamp(dateAdded))])
        try db.run("INSERT INTO genres (id,name,normalization_key) VALUES ('pop','Pop','pop'),('jazz','Jazz','jazz')")
        try db.run("INSERT INTO track_genres (track_id,genre_id,position) VALUES ('b','pop',1),('b','jazz',0)")
        try db.run("""
            INSERT INTO artists (id,name,sort_name,normalization_key,created_at,updated_at)
            VALUES ('credit','Album Credit','Album Credit','credit','2026-01-01','2026-01-01'),
                   ('performer','Performer','Performer','performer','2026-01-01','2026-01-01')
            """)
        try db.run("INSERT INTO track_artists (track_id,artist_id,position) VALUES ('b','performer',0)")
        try db.run("INSERT INTO track_album_artists (track_id,artist_id,position) VALUES ('b','credit',0)")
        try db.run("INSERT INTO composers (id,name,normalization_key) VALUES ('bach','Bach','bach'),('satie','Satie','satie')")
        try db.run("INSERT INTO track_composers (track_id,composer_id,position) VALUES ('b','bach',1),('b','satie',0)")
        let page = try await store.playbackTracks(offset: 1, limit: 1)
        let row = try XCTUnwrap(page.first)
        XCTAssertEqual(row.id, "b")
        XCTAssertEqual(row.isrc, "GBAYE9200070")
        XCTAssertEqual(LyricsTrackQuery(track: row).isrc, "GBAYE9200070")
        XCTAssertEqual(row.albumSortTitle, "Album")
        XCTAssertEqual(row.artworkKey, "cover")
        XCTAssertEqual(row.releaseDate, "2026-01")
        XCTAssertEqual(row.originalDate, "1998-06-15")
        XCTAssertEqual(row.albumReleaseDate, "2024-06")
        XCTAssertEqual(row.albumOriginalDate, "1998")
        XCTAssertEqual([row.playCount, row.discNumber, row.trackNumber], [12, 2, 4])
        XCTAssertEqual(row.rawGenreNames, "Pop")
        XCTAssertEqual(row.rawAlbumArtistNames, "Artist")
        XCTAssertEqual(row.rawComposerNames, "Composer")
        XCTAssertEqual(row.genres.map(\.id), ["jazz", "pop"])
        XCTAssertEqual(row.artists.map(\.id), ["performer"])
        XCTAssertEqual(row.albumArtists.map(\.id), ["credit"])
        XCTAssertEqual(row.composers.map(\.id), ["satie", "bach"])
        XCTAssertEqual(row.dateAdded, dateAdded)
        let queue = try await store.playbackTracks(ids: ["b", "a"])
        XCTAssertEqual(queue.map(\.id), ["b", "a"])
        XCTAssertEqual(queue.map(\.albumReleaseDate), ["2024-06", ""])
        XCTAssertEqual(queue.map(\.albumOriginalDate), ["1998", ""])
        XCTAssertEqual(queue.map(\.isrc), ["GBAYE9200070", ""])
        XCTAssertEqual(queue.map(\.dateAdded), [dateAdded, dateAdded])
        XCTAssertEqual(queue.first, row)
        XCTAssertTrue(queue.last?.genres.isEmpty == true)
        let album = try await store.albumTracks(id: "album", offset: 0, limit: nil)
        XCTAssertEqual(album, page)
        let recent = try await store.recentlyAddedTracks(limit: 2)
        XCTAssertEqual(recent.first { $0.id == "b" }?.isrc, "GBAYE9200070")
        let info = try await store.trackInfo(id: "b")
        XCTAssertEqual(info?.isrc, row.isrc)
        await store.close()
    }

    func testTrackInfoLoadsFullMetadataForOnePersistedID() async throws {
        let url = try temporaryURL()
        let store = SQLiteStore()
        try await store.open(url: url)
        let db = try SQLiteConnection(url: url)
        try db.run("""
            INSERT INTO albums (id,title,sort_title,normalization_key,artwork_key,created_at,updated_at)
            VALUES ('album','Album','Album','album','album-cover','2026-01-01','2026-01-01')
            """)
        try db.run("""
            INSERT INTO tracks (id,path,title,sort_title,album_id,format,codec,bit_depth,sample_rate,
                raw_composer_names,copyright,total_tracks,total_discs,file_size,play_count,mtime,created_at,updated_at)
            VALUES ('song','/song.m4a','Song','Song','album','m4a','alac',24,96000,
                'Composer','© Example',9,2,4096,3,0,'2026-01-01','2026-01-01'),
                ('other','/other.m4a','Other','Other',NULL,'m4a','',0,0,
                '','',0,0,0,0,0,'2026-01-01','2026-01-01')
            """)
        let result = try await store.trackInfo(id: "song")
        let track = try XCTUnwrap(result)
        XCTAssertEqual(track.id, "song")
        XCTAssertEqual(track.albumTitle, "Album")
        XCTAssertEqual(track.artworkKey, "album-cover")
        XCTAssertEqual(track.rawComposerNames, "Composer")
        XCTAssertEqual(track.copyright, "© Example")
        XCTAssertEqual([track.totalTracks, track.totalDiscs, track.playCount], [9, 2, 3])
        XCTAssertEqual(track.fileSize, 4096)
        XCTAssertEqual(AudioQuality(track: track), .hiRes)
        let legacy = try await store.trackInfo(id: "other")
        XCTAssertNil(legacy.flatMap { AudioQuality(track: $0) })
        let missing = try await store.trackInfo(id: "missing")
        XCTAssertNil(missing)
        await store.close()
    }

    func testAlbumsUseOrderedAlbumCreditsOrDeduplicatedTrackCreditsAndCreationDate() async throws {
        let url = try temporaryURL()
        let store = SQLiteStore()
        try await store.open(url: url)
        let db = try SQLiteConnection(url: url)
        let date = Date(timeIntervalSince1970: 1_767_225_600.125)
        try db.run("""
            INSERT INTO albums (id,title,sort_title,normalization_key,created_at,updated_at)
            VALUES ('a','A','A','a',?,'2070-01-01'),
                   ('b','B','B','b','2026-01-01T02:00:00.125+02:00','2070-01-01')
            """, values: [.text(SQLiteStore.timestamp(date))])
        try db.run("""
            INSERT INTO artists (id,name,sort_name,normalization_key,created_at,updated_at)
            VALUES ('primary','The Band','Band','primary','2026-01-01','2026-01-01'),
                   ('guest','Guest','Guest','guest','2026-01-01','2026-01-01'),
                   ('track','Track Artist','Track Artist','track','2026-01-01','2026-01-01');
            """)
        try db.run("""
            INSERT INTO tracks (id,path,title,sort_title,album_id,mtime,created_at,updated_at)
            VALUES ('t1','/1','T1','T1','a',0,'2026-01-01','2026-01-01'),
                   ('t2','/2','T2','T2','b',0,'2026-01-01','2026-01-01'),
                   ('t3','/3','T3','T3','b',0,'2026-01-01','2026-01-01')
            """)
        try db.run("INSERT INTO album_artists (album_id,artist_id,position) VALUES ('a','guest',1),('a','primary',0)")
        try db.run("INSERT INTO track_artists (track_id,artist_id,position) VALUES ('t1','track',0),('t2','track',0),('t3','track',0)")
        let albums = try await store.allAlbums()
        XCTAssertEqual(albums.map { $0.artists.map(\.id) }, [["primary", "guest"], ["track"]])
        XCTAssertEqual(albums.first?.artists.first?.sortName, "Band")
        XCTAssertEqual(albums.map(\.dateAdded), [date, date])
        let detail = try await store.album(id: "b")
        let missing = try await store.album(id: "unknown")
        XCTAssertEqual(detail, albums.last)
        XCTAssertNil(missing)
        await store.close()
    }

    func testRecentlyAddedUsesCreationOrderLimitAndAlbumArtworkFallback() async throws {
        let url = try temporaryURL()
        let store = SQLiteStore()
        try await store.open(url: url)
        let db = try SQLiteConnection(url: url)
        try db.run("""
            INSERT INTO albums (id,title,sort_title,normalization_key,artwork_key,created_at,updated_at)
            VALUES ('album','Album','Album','album','cover','2026-01-01','2026-01-01')
            """)
        for index in 0..<55 {
            try db.run("""
                INSERT INTO tracks (id,path,title,sort_title,album_id,mtime,created_at,updated_at)
                VALUES (?,?,?,?,?,?,?,?)
                """, values: [.text("t\(index)"), .text("/Music/\(index).mp3"), .text("Song \(index)"),
                            .text("Song \(index)"), .text("album"), .integer(0),
                            .text(String(format: "%04d-01-01", 2000 + index)), .text("2070-01-01")])
        }
        try db.run("""
            INSERT INTO artists (id,name,sort_name,normalization_key,created_at,updated_at)
            VALUES ('artist','Artist','Artist','artist','2026-01-01','2026-01-01')
            """)
        try db.run("INSERT INTO track_artists (track_id,artist_id,position) VALUES ('t54','artist',0)")
        let recent = try await store.recentlyAddedTracks(limit: 50)
        XCTAssertEqual(recent.count, 50)
        XCTAssertEqual(recent.first?.id, "t54")
        XCTAssertEqual(recent.last?.id, "t5")
        XCTAssertEqual(recent.first?.albumTitle, "Album")
        XCTAssertEqual(recent.first?.artworkKey, "cover")
        XCTAssertEqual(recent.first?.artists, [ArtistReference(id: "artist", name: "Artist")])
        let artist = try await store.artistDetails(id: "artist")
        XCTAssertEqual(artist?.tracks.map(\.id), ["t54"])
        XCTAssertEqual(artist?.tracks.first?.artworkKey, "cover")
        let albumTracks = try await store.albumTracks(id: "album", offset: 0, limit: 10)
        XCTAssertEqual(albumTracks.count, 10)
        XCTAssertTrue(albumTracks.allSatisfy { $0.albumID == "album" && $0.artworkKey == "cover" })
        do {
            _ = try await store.recentlyAddedTracks(limit: 0)
            XCTFail("Invalid limit must be rejected")
        } catch LibraryError.invalidSettings {
        }
        await store.close()
    }

    private func temporaryURL() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return directory.appendingPathComponent("test.sqlite")
    }

    private var fixtureMigrations: [SQLiteMigration] {
        Array(SQLiteMigrations.current.prefix(1)) + [
            SQLiteMigration(version: 2, name: "fixture", sql: """
                CREATE TABLE parent (id INTEGER PRIMARY KEY, name TEXT NOT NULL UNIQUE);
                CREATE TABLE child (id INTEGER PRIMARY KEY, parent_id INTEGER NOT NULL REFERENCES parent(id) ON DELETE CASCADE);
                INSERT INTO parent VALUES (1, 'existing');
                INSERT INTO child VALUES (1, 1);
                """)
        ]
    }

    func testFreshStoreAndReopenHaveOneMigrationAndRequiredPragmas() async throws {
        let url = try temporaryURL()
        let store = SQLiteStore()
        try await store.open(url: url)
        await store.close()
        try await store.open(url: url)
        await store.close()
        let db = try SQLiteConnection(url: url)
        XCTAssertEqual(try db.integers("SELECT version FROM schema_migrations ORDER BY version;"), SQLiteMigrations.current.map(\.version))
        XCTAssertEqual(try db.integers("PRAGMA application_id;"), [SQLiteMigrations.applicationID])
        XCTAssertEqual(try db.integers("PRAGMA foreign_keys;"), [1])
        XCTAssertEqual(try db.integers("SELECT count(*) FROM pragma_journal_mode WHERE journal_mode = 'wal';"), [1])
    }

    func testUpgradePreservesRecordsAndIsIdempotent() throws {
        let url = try temporaryURL()
        let db = try SQLiteConnection(url: url)
        try SQLiteMigrations.apply(fixtureMigrations, to: db)
        let upgrade = fixtureMigrations + [SQLiteMigration(version: 3, name: "add_column", sql:
            "ALTER TABLE parent ADD COLUMN favorite INTEGER NOT NULL DEFAULT 0;")]
        try SQLiteMigrations.apply(upgrade, to: db)
        try SQLiteMigrations.apply(upgrade, to: db)
        XCTAssertEqual(try db.integers("SELECT count(*) FROM parent WHERE name = 'existing' AND favorite = 0;"), [1])
        XCTAssertEqual(try db.integers("SELECT parent_id FROM child;"), [1])
        XCTAssertEqual(try db.integers("SELECT version FROM schema_migrations ORDER BY version;"), [1, 2, 3])
    }

    func testFailedUpgradeRollsBackAllPendingChangesAndCanRetry() throws {
        let db = try SQLiteConnection(url: temporaryURL())
        try SQLiteMigrations.apply(fixtureMigrations, to: db)
        let step = SQLiteMigration(version: 3, name: "add_column", sql:
            "ALTER TABLE parent ADD COLUMN favorite INTEGER NOT NULL DEFAULT 0; UPDATE parent SET name = 'changed';")
        let broken = SQLiteMigration(version: 4, name: "broken", sql: "CREATE TABLE partial (id INTEGER); INSERT INTO missing VALUES (1);")
        XCTAssertThrowsError(try SQLiteMigrations.apply(fixtureMigrations + [step, broken], to: db))
        XCTAssertEqual(try db.integers("SELECT count(*) FROM parent WHERE name = 'existing';"), [1])
        XCTAssertEqual(try db.integers("SELECT count(*) FROM pragma_table_info('parent') WHERE name = 'favorite';"), [0])
        XCTAssertEqual(try db.integers("SELECT count(*) FROM sqlite_schema WHERE name = 'partial';"), [0])
        XCTAssertEqual(try db.integers("SELECT version FROM schema_migrations ORDER BY version;"), [1, 2])
        let fixed = SQLiteMigration(version: 4, name: "fixed", sql: "CREATE TABLE partial (id INTEGER);")
        try SQLiteMigrations.apply(fixtureMigrations + [step, fixed], to: db)
        XCTAssertEqual(try db.integers("SELECT favorite FROM parent WHERE name = 'changed';"), [0])
    }

    func testFailedFirstMigrationLeavesDatabaseUnclaimed() throws {
        let db = try SQLiteConnection(url: temporaryURL())
        let broken = SQLiteMigration(version: 2, name: "broken", sql: "INVALID SQL;")
        XCTAssertThrowsError(try SQLiteMigrations.apply(Array(SQLiteMigrations.current.prefix(1)) + [broken], to: db))
        XCTAssertEqual(try db.integers("PRAGMA application_id;"), [0])
        XCTAssertEqual(try db.integers("SELECT count(*) FROM sqlite_schema;"), [0])
        try SQLiteMigrations.apply(SQLiteMigrations.current, to: db)
    }

    func testFutureOrGappedHistoryAndInvalidMigrationOrderAreRejected() throws {
        let db = try SQLiteConnection(url: temporaryURL())
        try SQLiteMigrations.apply(fixtureMigrations, to: db)
        XCTAssertThrowsError(try SQLiteMigrations.apply(Array(SQLiteMigrations.current.prefix(1)), to: db))
        try db.executeScript("DELETE FROM schema_migrations WHERE version = 1;")
        XCTAssertThrowsError(try SQLiteMigrations.apply(fixtureMigrations, to: db))
        XCTAssertEqual(try db.integers("SELECT version FROM schema_migrations;"), [2])
        XCTAssertThrowsError(try SQLiteMigrations.apply([], to: db))
        XCTAssertThrowsError(try SQLiteMigrations.apply(fixtureMigrations.reversed(), to: db))
    }

    func testUnmarkedDesktopDatabaseIsRejectedWithoutChanges() async throws {
        let url = try temporaryURL()
        let db = try SQLiteConnection(url: url)
        try db.executeScript("CREATE TABLE tracks (id TEXT PRIMARY KEY); INSERT INTO tracks VALUES ('keep');")
        let before = try Data(contentsOf: url)
        let store = SQLiteStore()
        do {
            try await store.open(url: url)
            XCTFail("Expected rejection")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("not an Airmedy native database"))
        }
        XCTAssertEqual(try Data(contentsOf: url), before)
        XCTAssertEqual(try db.integers("PRAGMA application_id;"), [0])
        XCTAssertEqual(try db.integers("SELECT count(*) FROM tracks WHERE id = 'keep';"), [1])
    }

    func testForeignKeysUniqueConstraintsAndTransactionRollback() throws {
        let db = try SQLiteConnection(url: temporaryURL())
        try SQLiteMigrations.apply(fixtureMigrations, to: db)
        XCTAssertThrowsError(try db.transaction {
            try db.executeScript("INSERT INTO parent VALUES (2, 'temporary');")
            try db.executeScript("INSERT INTO child VALUES (2, 999);")
        })
        XCTAssertEqual(try db.integers("SELECT id FROM parent;"), [1])
        XCTAssertThrowsError(try db.executeScript("INSERT INTO parent VALUES (3, 'existing');"))
        try db.transaction { try db.executeScript("DELETE FROM parent WHERE id = 1;") }
        XCTAssertEqual(try db.integers("SELECT count(*) FROM child;"), [0])
    }

    func testBoundTextPreservesQuotesUnicodeAndNullBytes() throws {
        let db = try SQLiteConnection(url: temporaryURL())
        try SQLiteMigrations.apply(fixtureMigrations, to: db)
        let name = "nhạc '); DROP TABLE parent; --\0end"
        try db.execute("INSERT INTO parent (id, name) VALUES (?, ?);", parameters: ["2", name])
        let hex = name.utf8.map { String(format: "%02X", $0) }.joined()
        XCTAssertEqual(try db.integers("SELECT count(*) FROM parent WHERE hex(name) = '\(hex)';"), [1])
        XCTAssertEqual(try db.integers("SELECT count(*) FROM parent;"), [2])
        XCTAssertThrowsError(try db.execute("INSERT INTO parent (name) VALUES (?);", parameters: []))
    }

    func testCorruptFileIsNotReset() async throws {
        let url = try temporaryURL()
        let bytes = Data("This is not SQLite".utf8)
        try bytes.write(to: url)
        let store = SQLiteStore()
        do {
            try await store.open(url: url)
            XCTFail("Expected corrupt database error")
        } catch {}
        XCTAssertEqual(try Data(contentsOf: url), bytes)
    }

    func testCancelledMigrationDoesNotCreateSchema() async throws {
        let url = try temporaryURL()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            let db = try SQLiteConnection(url: url)
            try SQLiteMigrations.apply(SQLiteMigrations.current, to: db)
        }
        do {
            try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {}
        let db = try SQLiteConnection(url: url)
        XCTAssertEqual(try db.integers("SELECT count(*) FROM sqlite_schema;"), [0])
    }

    func testCancellationBeforeCommitRollsBackWrites() async throws {
        let url = try temporaryURL()
        let result = try await Task {
            let db = try SQLiteConnection(url: url)
            try SQLiteMigrations.apply(SQLiteMigrations.current, to: db)
            do {
                try db.transaction {
                    try db.executeScript("INSERT INTO genres (id,name,normalization_key) VALUES ('new','New','new');")
                    withUnsafeCurrentTask { $0?.cancel() }
                }
                XCTFail("Expected cancelled commit")
            } catch is CancellationError {}
            return try db.integers("SELECT count(*) FROM genres;")
        }.value
        XCTAssertEqual(result, [0])
    }

    func testNativePathUsesBuildConfiguration() {
        let support = URL(fileURLWithPath: "/isolated/support", isDirectory: true)
        #if DEBUG
        let directory = "misa198.airmedy-dev"
        #else
        let directory = "misa198.airmedy"
        #endif
        XCTAssertEqual(SQLiteStore.databaseURL(applicationSupport: support).path,
                       "/isolated/support/\(directory)/airmedy-native.sqlite")
    }

    func testMovingExistingStoragePreservesDatabaseAndArtwork() throws {
        let support = try temporaryURL().deletingLastPathComponent()
        let oldDirectory = support.appendingPathComponent("AirmedyNative", isDirectory: true)
        try FileManager.default.createDirectory(at: oldDirectory.appendingPathComponent("artwork"), withIntermediateDirectories: true)
        let oldDatabase = oldDirectory.appendingPathComponent("airmedy-native.sqlite")
        let oldArtwork = oldDirectory.appendingPathComponent("artwork/cover.png")
        try Data("database".utf8).write(to: oldDatabase)
        try Data("artwork".utf8).write(to: oldArtwork)

        try SQLiteStore.moveExistingStorage(applicationSupport: support)
        let newDirectory = support.appendingPathComponent("misa198.airmedy", isDirectory: true)
        XCTAssertEqual(try Data(contentsOf: newDirectory.appendingPathComponent("airmedy-native.sqlite")), Data("database".utf8))
        XCTAssertEqual(try Data(contentsOf: newDirectory.appendingPathComponent("artwork/cover.png")), Data("artwork".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldDirectory.path))
    }

    func testExistingDestinationDoesNotOverwriteOldStorage() throws {
        let support = try temporaryURL().deletingLastPathComponent()
        let oldDirectory = support.appendingPathComponent("AirmedyNative", isDirectory: true)
        let newDirectory = support.appendingPathComponent("misa198.airmedy", isDirectory: true)
        try FileManager.default.createDirectory(at: oldDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: newDirectory, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: oldDirectory.appendingPathComponent("airmedy-native.sqlite"))
        try Data("new".utf8).write(to: newDirectory.appendingPathComponent("airmedy-native.sqlite"))

        XCTAssertThrowsError(try SQLiteStore.moveExistingStorage(applicationSupport: support))
        XCTAssertEqual(try Data(contentsOf: oldDirectory.appendingPathComponent("airmedy-native.sqlite")), Data("old".utf8))
        XCTAssertEqual(try Data(contentsOf: newDirectory.appendingPathComponent("airmedy-native.sqlite")), Data("new".utf8))
    }

    func testProductMigrationLeavesDevelopmentStorageUntouched() throws {
        let support = try temporaryURL().deletingLastPathComponent()
        let oldDirectory = support.appendingPathComponent("AirmedyNative", isDirectory: true)
        let devDirectory = support.appendingPathComponent("misa198.airmedy-dev", isDirectory: true)
        try FileManager.default.createDirectory(at: oldDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: devDirectory, withIntermediateDirectories: true)
        try Data("product".utf8).write(to: oldDirectory.appendingPathComponent("airmedy-native.sqlite"))
        try Data("dev".utf8).write(to: devDirectory.appendingPathComponent("airmedy-native.sqlite"))

        try SQLiteStore.moveExistingStorage(applicationSupport: support)
        let product = support.appendingPathComponent("misa198.airmedy/airmedy-native.sqlite")
        XCTAssertEqual(try Data(contentsOf: product), Data("product".utf8))
        XCTAssertEqual(try Data(contentsOf: devDirectory.appendingPathComponent("airmedy-native.sqlite")), Data("dev".utf8))
    }

    func testOpenFailureCanBeRepairedAndRetriedWithSameStore() async throws {
        let url = try temporaryURL()
        try Data("broken".utf8).write(to: url)
        let store = SQLiteStore()
        do {
            try await store.open(url: url)
            XCTFail("Expected failure")
        } catch {}
        try FileManager.default.removeItem(at: url)
        try await store.open(url: url)
        await store.close()
        let db = try SQLiteConnection(url: url)
        XCTAssertEqual(try db.integers("SELECT version FROM schema_migrations ORDER BY version;"), SQLiteMigrations.current.map(\.version))
    }
}
