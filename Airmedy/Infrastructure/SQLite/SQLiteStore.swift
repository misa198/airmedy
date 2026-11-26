import Foundation

actor SQLiteStore {
    private var connection: SQLiteConnection?
    private nonisolated static let productDirectoryName = "misa198.airmedy"

    nonisolated static func databaseURL(applicationSupport: URL) -> URL {
        #if DEBUG
        let directoryName = "misa198.airmedy-dev"
        #else
        let directoryName = productDirectoryName
        #endif
        return applicationSupport.appendingPathComponent(directoryName, isDirectory: true)
            .appendingPathComponent("airmedy-native.sqlite", isDirectory: false)
    }

    nonisolated static func moveExistingStorage(applicationSupport: URL) throws {
        let oldDirectory = applicationSupport.appendingPathComponent("AirmedyNative", isDirectory: true)
        guard FileManager.default.fileExists(atPath: oldDirectory.path) else { return }
        let newDirectory = applicationSupport.appendingPathComponent(productDirectoryName, isDirectory: true)
        guard !FileManager.default.fileExists(atPath: newDirectory.path) else {
            throw CocoaError(.fileWriteFileExists)
        }
        try FileManager.default.moveItem(at: oldDirectory, to: newDirectory)
    }

    func prepareDatabaseURL(_ url: URL?) throws -> URL {
        try Task.checkCancellation()
        let databaseURL = try url ?? defaultDatabaseURL()
        guard databaseURL.isFileURL else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }
        try FileManager.default.createDirectory(at: databaseURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        return databaseURL
    }

    private func defaultDatabaseURL() throws -> URL {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                  appropriateFor: nil, create: true)
        #if !DEBUG
        try Self.moveExistingStorage(applicationSupport: support)
        #endif
        return Self.databaseURL(applicationSupport: support)
    }

    func open(url: URL? = nil) throws {
        guard connection == nil else { return }
        let databaseURL = try prepareDatabaseURL(url)
        let db = try SQLiteConnection(url: databaseURL)
        try SQLiteMigrations.apply(SQLiteMigrations.current, to: db)
        // Validate identity/history before changing the database's journal mode.
        try db.executeScript("PRAGMA journal_mode = WAL;")
        guard try db.integers("SELECT count(*) FROM pragma_journal_mode WHERE journal_mode = 'wal';").first == 1 else {
            throw CocoaError(.fileWriteUnknown)
        }
        try db.executeScript("PRAGMA synchronous = NORMAL;")
        try Task.checkCancellation()
        connection = db
    }

    func close() { connection = nil }
}


extension SQLiteStore: LibraryRepository {
    func allArtists() throws -> [Artist] {
        try database().rows("SELECT id,name,sort_name,normalization_key FROM artists ORDER BY sort_name COLLATE NOCASE,id").map {
            Artist(id: $0["id"]!.string, name: $0["name"]!.string,
                   normalizationKey: $0["normalization_key"]!.string, sortName: $0["sort_name"]!.string)
        }
    }

    func allAlbums() throws -> [Album] {
        try albums(id: nil)
    }

    func album(id: String) throws -> Album? {
        try albums(id: id).first
    }

    private func albums(id: String?) throws -> [Album] {
        try Task.checkCancellation()
        let db = try database()
        let values: [SQLiteValue] = id.map { [.text($0)] } ?? []
        let rows = try db.rows("""
            WITH credits AS (
                SELECT album_id, artist_id, position FROM album_artists
                \(id == nil ? "" : "WHERE album_id=?1")
                UNION ALL
                SELECT t.album_id, ta.artist_id, min(ta.position)
                FROM tracks t JOIN track_artists ta ON ta.track_id=t.id
                WHERE t.album_id IS NOT NULL
                  \(id == nil ? "" : "AND t.album_id=?1")
                  AND NOT EXISTS (SELECT 1 FROM album_artists aa WHERE aa.album_id=t.album_id)
                GROUP BY t.album_id, ta.artist_id
            )
            SELECT c.album_id,a.id,a.name,a.sort_name,a.normalization_key
            FROM credits c JOIN artists a ON a.id=c.artist_id
            ORDER BY c.album_id,c.position,a.sort_name,a.id
            """, values: values)
        var artists: [String: [Artist]] = [:]
        for row in rows {
            try Task.checkCancellation()
            artists[row["album_id"]!.string, default: []].append(
                Artist(id: row["id"]!.string, name: row["name"]!.string,
                       normalizationKey: row["normalization_key"]!.string, sortName: row["sort_name"]!.string)
            )
        }
        return try db.rows("""
            SELECT id,title,sort_title,normalization_key,release_date,original_date,copyright,artwork_key,created_at
            FROM albums \(id == nil ? "" : "WHERE id=?1") ORDER BY sort_title COLLATE NOCASE,id
            """, values: values).map {
            try Task.checkCancellation()
            let date = $0["created_at"]!.string
            return Album(id: $0["id"]!.string, title: $0["title"]!.string, sortTitle: $0["sort_title"]!.string,
                  normalizationKey: $0["normalization_key"]!.string,
                  releaseDate: $0["release_date"]!.string, originalDate: $0["original_date"]!.string,
                  copyright: $0["copyright"]!.string, artworkKey: $0["artwork_key"]!.string,
                  artists: artists[$0["id"]!.string] ?? [],
                  dateAdded: (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(date))
                    ?? (try? Self.timestampFormat.parse(date)))
        }
    }

    func allGenres() throws -> [Genre] {
        try database().rows("SELECT id,name,normalization_key FROM genres ORDER BY name COLLATE NOCASE,id").map {
            Genre(id: $0["id"]!.string, name: $0["name"]!.string, normalizationKey: $0["normalization_key"]!.string)
        }
    }

    func allComposers() throws -> [Composer] {
        try database().rows("SELECT id,name,normalization_key FROM composers ORDER BY name COLLATE NOCASE,id").map {
            Composer(id: $0["id"]!.string, name: $0["name"]!.string, normalizationKey: $0["normalization_key"]!.string)
        }
    }

    func database() throws -> SQLiteConnection {
        guard let connection else { throw LibraryError.storageClosed }
        return connection
    }

    func state() throws -> LibraryState {
        let db = try database()
        guard let row = try db.rows("SELECT * FROM app_settings WHERE id = 1").first,
              let sync = try db.rows("SELECT * FROM library_sync_state WHERE id = 1").first else {
            throw LibraryError.invalidSettings
        }
        func list(_ key: String) throws -> [String] {
            try JSONDecoder().decode([String].self, from: Data(row[key]!.string.utf8))
        }
        let settings = try LibrarySettings(interval: row["library_sync_interval"]!.string,
                                           artists: list("artist_delimiters"), albumArtists: list("album_artist_delimiters"),
                                           genres: list("genre_delimiters"), composers: list("composer_delimiters"))
        try settings.validate()
        let folders = try db.rows("SELECT * FROM watched_folders ORDER BY created_at, id").map {
            AccessibleFolder(id: $0["id"]!.string, path: $0["path"]!.string, bookmark: $0["bookmark_data"]!.data)
        }
        return LibraryState(folders: folders, settings: settings,
                            count: try db.integers("SELECT count(*) FROM tracks").first!,
                            appliedSignature: sync["delimiters_signature"]!.string,
                            metadataVersion: Int(sync["metadata_schema_version"]!.integer))
    }

    func saveSettings(_ settings: LibrarySettings) throws {
        try settings.validate()
        let lists = try [settings.artists, settings.albumArtists, settings.genres, settings.composers].map {
            SQLiteValue.text(String(decoding: try JSONEncoder().encode($0), as: UTF8.self))
        }
        try database().run("""
            UPDATE app_settings SET library_sync_interval = ?, artist_delimiters = ?,
                album_artist_delimiters = ?, genre_delimiters = ?, composer_delimiters = ? WHERE id = 1
            """, values: [.text(settings.interval)] + lists)
    }

    func addFolder(_ folder: AccessibleFolder, replacing ids: [String]) throws {
        let db = try database()
        try db.transaction {
            // Revalidate inside the writer transaction, including other windows' changes.
            for row in try db.rows("SELECT id, path FROM watched_folders") {
                let path = row["path"]!.string
                if path == folder.path { throw LibraryError.duplicateFolder }
                if LibraryPolicy.contains(root: path, path: folder.path) { throw LibraryError.coveredFolder }
            }
            try db.run("INSERT INTO watched_folders (id,path,bookmark_data,created_at) VALUES (?,?,?,?)",
                       values: [.text(folder.id), .text(folder.path), .blob(folder.bookmark), .text(Self.timestamp())])
            for id in ids { try db.run("DELETE FROM watched_folders WHERE id = ?", values: [.text(id)]) }
        }
    }

    func updateBookmark(id: String, bookmark: Data) throws {
        try database().run("UPDATE watched_folders SET bookmark_data = ? WHERE id = ?", values: [.blob(bookmark), .text(id)])
    }

    func removeFolder(_ folder: WatchedFolder) throws -> Set<String> {
        let db = try database()
        var deleted = Set<String>()
        try db.transaction {
            deleted = Set(try db.rows("""
                DELETE FROM tracks WHERE path = ? OR substr(path,1,length(?)) = ? RETURNING id
                """, values: Self.pathValues(folder.path)).map { $0["id"]!.string })
            try db.run("DELETE FROM watched_folders WHERE id = ?", values: [.text(folder.id)])
            try cleanupEntities(db)
        }
        return deleted
    }

    private static func pathValues(_ root: String) -> [SQLiteValue] {
        let prefix = root == "/" ? root : root + "/"
        return [.text(root), .text(prefix), .text(prefix)]
    }

    func trackID(path: String) throws -> String? {
        try database().rows("SELECT id FROM tracks WHERE path = ?", values: [.text(path)]).first?["id"]?.string
    }

    func tracks(root: String?) throws -> [MetadataRead] {
        let sql = """
            SELECT t.*, a.title AS album_title, a.sort_title AS album_sort_title,
                a.normalization_key AS album_key,
                a.release_date AS album_release_date, a.original_date AS album_original_date,
                a.copyright AS album_copyright, a.artwork_key AS album_artwork
            FROM tracks t LEFT JOIN albums a ON a.id = t.album_id
            """ + (root == nil ? "" : " WHERE t.path = ? OR substr(t.path,1,length(?)) = ?")
        return try database().rows(sql, values: root.map(Self.pathValues) ?? []).map { row in
            var track = Track()
            track.id = row["id"]!.string
            track.path = row["path"]!.string
            track.title = row["title"]!.string
            track.sortTitle = row["sort_title"]!.string
            track.format = row["format"]!.string
            track.codec = row["codec"]!.string
            track.artworkKey = row["artwork_key"]!.string
            track.rawArtistNames = row["raw_artist_names"]!.string
            track.rawAlbumArtistNames = row["raw_album_artist_names"]!.string
            track.rawGenreNames = row["raw_genre_names"]!.string
            track.rawComposerNames = row["raw_composer_names"]!.string
            track.copyright = row["copyright"]!.string
            track.label = row["label"]!.string
            track.isrc = row["isrc"]!.string
            track.otherMetadata = row["other_metadata"]!.string
            track.releaseDate = row["release_date"]!.string
            track.originalDate = row["original_date"]!.string
            track.trackNumber = Int(row["track_number"]!.integer)
            track.totalTracks = Int(row["total_tracks"]!.integer)
            track.discNumber = Int(row["disc_number"]!.integer)
            track.totalDiscs = Int(row["total_discs"]!.integer)
            track.duration = Int(row["duration"]!.integer)
            track.bitrate = Int(row["bitrate"]!.integer)
            track.sampleRate = Int(row["sample_rate"]!.integer)
            track.bitDepth = Int(row["bit_depth"]!.integer)
            track.bpm = Int(row["bpm"]!.integer)
            track.fileSize = row["file_size"]!.integer
            track.mtime = row["mtime"]!.integer
            if case .text(let id) = row["album_id"] { track.albumID = id }
            let album = Album(id: track.albumID ?? "", title: row["album_title"]!.string,
                              sortTitle: row["album_sort_title"]!.string, normalizationKey: row["album_key"]!.string,
                              releaseDate: row["album_release_date"]!.string, originalDate: row["album_original_date"]!.string,
                              copyright: row["album_copyright"]!.string,
                              artworkKey: row["album_artwork"]!.string)
            return MetadataRead(track: track, album: album)
        }
    }

    func persist(_ value: TrackImport) throws { try persist(value, editing: false) }

    func persistMetadataEdit(_ value: TrackImport) throws { try persist(value, editing: true) }

    private func persist(_ value: TrackImport, editing: Bool) throws {
        let db = try database()
        let now = Self.timestamp()
        try db.transaction {
            try Task.checkCancellation()
            for entity in value.artists + value.albumArtists {
                try db.run("""
                    INSERT INTO artists (id,name,sort_name,normalization_key,created_at,updated_at) VALUES (?,?,?,?,?,?)
                    ON CONFLICT(id) DO UPDATE SET name=excluded.name, sort_name=excluded.sort_name, updated_at=excluded.updated_at
                    """, values: [.text(entity.id), .text(entity.name), .text(entity.sortName), .text(entity.normalizationKey), .text(now), .text(now)])
            }
            let namedEntities = [("genres", value.genres.map { ($0.id, $0.name, $0.normalizationKey) }),
                                 ("composers", value.composers.map { ($0.id, $0.name, $0.normalizationKey) })]
            for (table, entities) in namedEntities {
                for (id, name, key) in entities {
                    try db.run("INSERT INTO \(table) (id,name,normalization_key) VALUES (?,?,?) ON CONFLICT(id) DO UPDATE SET name=excluded.name",
                               values: [.text(id), .text(name), .text(key)])
                }
            }
            var track = value.track
            let previousStamp = try db.rows("SELECT file_size,mtime FROM tracks WHERE path = ?", values: [.text(track.path)]).first
            if let albumID = track.albumID {
                var album = value.album
                if track.artworkKey.isEmpty,
                   let existing = try db.rows("SELECT artwork_key FROM albums WHERE id = ?", values: [.text(albumID)]).first {
                    album.artworkKey = existing["artwork_key"]!.string
                    track.artworkKey = album.artworkKey
                }
                try db.run("""
                    INSERT INTO albums (id,title,sort_title,normalization_key,release_date,original_date,copyright,artwork_key,created_at,updated_at)
                    VALUES (?,?,?,?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET title=excluded.title, sort_title=excluded.sort_title,
                    release_date=excluded.release_date, original_date=excluded.original_date,
                    copyright=excluded.copyright, artwork_key=excluded.artwork_key, updated_at=excluded.updated_at
                    """, values: [.text(albumID), .text(album.title), .text(album.sortTitle), .text(album.normalizationKey),
                                  .text(album.releaseDate), .text(album.originalDate),
                                  .text(album.copyright), .text(album.artworkKey), .text(now), .text(now)])
                try junction(db, table: "album_artists", owner: "album", entity: "artist", id: albumID,
                             values: (value.albumArtists.isEmpty ? value.artists : value.albumArtists).map(\.id))
            }
            let columns = [
                "id", "path", "title", "sort_title", "format", "codec", "artwork_key", "raw_artist_names", "raw_album_artist_names", "raw_genre_names", "raw_composer_names", "copyright", "label", "isrc", "other_metadata", "release_date", "original_date", "track_number", "total_tracks", "disc_number", "total_discs", "duration", "bitrate", "sample_rate", "bit_depth", "bpm", "file_size", "mtime", "album_id", "created_at", "updated_at"
            ]
            let values: [SQLiteValue] = [
                .text(track.id), .text(track.path), .text(track.title), .text(track.sortTitle), .text(track.format), .text(track.codec), .text(track.artworkKey), .text(track.rawArtistNames), .text(track.rawAlbumArtistNames), .text(track.rawGenreNames), .text(track.rawComposerNames), .text(track.copyright), .text(track.label), .text(track.isrc), .text(track.otherMetadata) ,
                .text(track.releaseDate), .text(track.originalDate), .integer(Int64(track.trackNumber)), .integer(Int64(track.totalTracks)), .integer(Int64(track.discNumber)), .integer(Int64(track.totalDiscs)), .integer(Int64(track.duration)), .integer(Int64(track.bitrate)), .integer(Int64(track.sampleRate)), .integer(Int64(track.bitDepth)), .integer(Int64(track.bpm)) ,
                .integer(track.fileSize), .integer(track.mtime), track.albumID.map(SQLiteValue.text) ?? .null, .text(now), .text(now)
            ]
            let updates = columns.filter { !["id", "path", "created_at"].contains($0) }.map { "\($0)=excluded.\($0)" }.joined(separator: ",")
            try db.run("INSERT INTO tracks (\(columns.joined(separator: ","))) VALUES (\(Array(repeating: "?", count: columns.count).joined(separator: ","))) ON CONFLICT(path) DO UPDATE SET \(updates)", values: values)
            if let previousStamp,
               previousStamp["file_size"]!.integer != track.fileSize || previousStamp["mtime"]!.integer != track.mtime {
                try db.run("UPDATE tracks SET analysis_pending_mask = 3 WHERE id = ?", values: [.text(track.id)])
                try db.run("DELETE FROM track_analysis_components WHERE track_id = ?", values: [.text(track.id)])
                try db.run("DELETE FROM track_features WHERE track_id = ?", values: [.text(track.id)])
            }
            for (table, entity, entities) in [("track_artists", "artist", value.artists.map(\.id)), ("track_album_artists", "artist", value.albumArtists.map(\.id)),
                                               ("track_genres", "genre", value.genres.map(\.id)), ("track_composers", "composer", value.composers.map(\.id))] {
                try junction(db, table: table, owner: "track", entity: entity, id: track.id, values: entities)
            }
            if editing || !value.lyrics.isEmpty {
                try db.run("""
                    INSERT INTO lyrics (track_id,meta_content,created_at,updated_at) VALUES (?,?,?,?)
                    ON CONFLICT(track_id) DO UPDATE SET meta_content=excluded.meta_content, updated_at=excluded.updated_at
                    """, values: [.text(track.id), .text(value.lyrics), .text(now), .text(now)])
            }
            try indexImport(db, value, track: track)
            if editing { try cleanupEntities(db) }
            try Task.checkCancellation()
        }
    }

    private func junction(_ db: SQLiteConnection, table: String, owner: String, entity: String, id: String, values: [String]) throws {
        try db.run("DELETE FROM \(table) WHERE \(owner)_id = ?", values: [.text(id)])
        for (position, value) in values.enumerated() {
            try db.run("INSERT INTO \(table) (\(owner)_id,\(entity)_id,position) VALUES (?,?,?)",
                       values: [.text(id), .text(value), .integer(Int64(position))])
        }
    }

    func reconcile(root: String, found: Set<String>) throws -> Set<String> {
        let db = try database()
        var missing: [String] = []
        try db.transaction {
            for row in try db.rows("SELECT id,path FROM tracks WHERE path = ? OR substr(path,1,length(?)) = ?", values: Self.pathValues(root)) {
                try Task.checkCancellation()
                if !found.contains(row["path"]!.string) {
                    missing.append(row["id"]!.string)
                }
            }
            for start in stride(from: 0, to: missing.count, by: 500) {
                try Task.checkCancellation()
                let batch = missing[start..<min(start + 500, missing.count)]
                let parameters = Array(repeating: "?", count: batch.count).joined(separator: ",")
                try db.run("DELETE FROM tracks WHERE id IN (\(parameters))", values: batch.map(SQLiteValue.text))
            }
            try cleanupEntities(db)
        }
        return Set(missing)
    }

    private func cleanupEntities(_ db: SQLiteConnection) throws {
        try db.executeScript("""
            DELETE FROM albums WHERE NOT EXISTS (SELECT 1 FROM tracks WHERE album_id = albums.id);
            DELETE FROM artists WHERE NOT EXISTS (SELECT 1 FROM track_artists WHERE artist_id = artists.id)
                AND NOT EXISTS (SELECT 1 FROM track_album_artists WHERE artist_id = artists.id)
                AND NOT EXISTS (SELECT 1 FROM album_artists WHERE artist_id = artists.id);
            DELETE FROM genres WHERE NOT EXISTS (SELECT 1 FROM track_genres WHERE genre_id = genres.id);
            DELETE FROM composers WHERE NOT EXISTS (SELECT 1 FROM track_composers WHERE composer_id = composers.id);
            """)
    }

    func applySyncState(signature: String?, metadataVersion: Int?) throws {
        let db = try database()
        try db.transaction {
            try cleanupEntities(db)
            if let signature { try db.run("UPDATE library_sync_state SET delimiters_signature = ? WHERE id = 1", values: [.text(signature)]) }
            if let metadataVersion { try db.run("UPDATE library_sync_state SET metadata_schema_version = ? WHERE id = 1", values: [.integer(Int64(metadataVersion))]) }
            try db.run("UPDATE library_sync_state SET updated_at = ? WHERE id = 1", values: [.text(Self.timestamp())])
        }
    }

    func setLocalArtwork(key: String, directory: String) throws {
        let db = try database()
        var ids = try db.rows("""
            SELECT DISTINCT ta.artist_id AS id FROM track_album_artists ta JOIN tracks t ON t.id = ta.track_id
            WHERE t.path = ? OR substr(t.path,1,length(?)) = ?
            """, values: Self.pathValues(directory)).map { $0["id"]!.string }
        if ids.isEmpty {
            ids = try db.rows("SELECT id FROM artists WHERE normalization_key = ?",
                              values: [.text(LibraryPolicy.normalizationKey(URL(fileURLWithPath: directory).lastPathComponent))]).map { $0["id"]!.string }
        }
        guard ids.count == 1 else { return }
        try db.run("UPDATE artists SET artwork_key_local = ?, updated_at = ? WHERE id = ?", values: [.text(key), .text(Self.timestamp()), .text(ids[0])])
    }

    func artworkKeys() throws -> Set<String> {
        let rows = try database().rows("""
            SELECT artwork_key AS key FROM tracks UNION SELECT artwork_key FROM albums
            UNION SELECT artwork_key_manual FROM artists UNION SELECT artwork_key_local FROM artists
            UNION SELECT artwork_key_online FROM artists UNION SELECT artwork_key FROM playlists
            UNION SELECT artwork_key FROM mobile_playlist_artwork_staging WHERE expires_at > ?
            """, values: [.text(Self.timestamp())])
        return Set(rows.map { $0["key"]!.string }.filter { !$0.isEmpty })
    }

    func updateFavorite(id: String, setTo: Bool?) throws -> Bool {
        let value: SQLiteValue = setTo.map { .integer($0 ? 1 : 0) } ?? .null
        guard let row = try database().rows(
            "UPDATE tracks SET is_favorite = COALESCE(?, 1 - is_favorite) WHERE id = ? RETURNING is_favorite",
            values: [value, .text(id)]
        ).first else { throw LibraryError.missingTrack }
        return row["is_favorite"]!.integer == 1
    }

    static let timestampFormat = Date.ISO8601FormatStyle.iso8601(timeZone: .gmt, includingFractionalSeconds: true)

    static func timestamp(_ date: Date = Date()) -> String { date.ISO8601Format(timestampFormat) }
}
