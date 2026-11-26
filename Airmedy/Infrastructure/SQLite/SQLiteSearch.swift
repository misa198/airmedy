import Foundation

/// FTS5 replacement for desktop `internal/infra/bleve/bleve.go`. Documents are written inside the
/// same transactions as the rows they describe, so the index cannot drift from committed imports.
extension SQLiteStore: SearchRepository {
    func upsertSearchDocument(_ db: SQLiteConnection, _ document: SearchDocument) throws {
        try db.run("""
            INSERT INTO search_documents (doc_type,entity_id,title,name,artist_names,album_name,genres,description)
            VALUES (?,?,?,?,?,?,?,?)
            ON CONFLICT(doc_type,entity_id) DO UPDATE SET title=excluded.title, name=excluded.name,
                artist_names=excluded.artist_names, album_name=excluded.album_name, genres=excluded.genres,
                description=excluded.description
            """, values: [.text(document.type.rawValue), .text(document.id), .text(document.title), .text(document.name),
                          .text(document.artistNames.joined(separator: "\n")), .text(document.albumName),
                          .text(document.genres.joined(separator: "\n")), .text(document.description)])
    }

    /// Desktop indexes the track, its artists, album and composers after each file import.
    func indexImport(_ db: SQLiteConnection, _ value: TrackImport, track: Track) throws {
        try upsertSearchDocument(db, .track(id: track.id, title: track.title, artists: value.artists.map(\.name),
                                            album: track.albumID == nil ? "" : value.album.title,
                                            genres: value.genres.map(\.name)))
        if let albumID = track.albumID {
            let artists = value.albumArtists.isEmpty ? value.artists : value.albumArtists
            try upsertSearchDocument(db, .album(id: albumID, title: value.album.title, artists: artists.map(\.name)))
        }
        for artist in value.artists + value.albumArtists {
            try upsertSearchDocument(db, .artist(id: artist.id, name: artist.name))
        }
        for composer in value.composers {
            try upsertSearchDocument(db, .composer(id: composer.id, name: composer.name))
        }
    }

    func searchDocumentCount() throws -> Int {
        try database().integers("SELECT count(*) FROM search_documents").first ?? 0
    }

    func rebuildSearchIndex() throws {
        let db = try database()
        try db.transaction {
            try db.run("DELETE FROM search_documents")
            func names(_ sql: String) throws -> [String: [String]] {
                var result: [String: [String]] = [:]
                for row in try db.rows(sql) { result[row["owner"]!.string, default: []].append(row["name"]!.string) }
                return result
            }
            let trackArtists = try names("""
                SELECT j.track_id AS owner, a.name FROM track_artists j JOIN artists a ON a.id=j.artist_id
                ORDER BY j.track_id, j.position
                """)
            let trackGenres = try names("""
                SELECT j.track_id AS owner, g.name FROM track_genres j JOIN genres g ON g.id=j.genre_id
                ORDER BY j.track_id, j.position
                """)
            try Task.checkCancellation()
            for row in try db.rows("SELECT t.id,t.title,COALESCE(a.title,'') AS album FROM tracks t LEFT JOIN albums a ON a.id=t.album_id") {
                try Task.checkCancellation()
                let id = row["id"]!.string
                try upsertSearchDocument(db, .track(id: id, title: row["title"]!.string, artists: trackArtists[id] ?? [],
                                                    album: row["album"]!.string, genres: trackGenres[id] ?? []))
            }
            let albumArtists = try names("""
                SELECT j.album_id AS owner, a.name FROM album_artists j JOIN artists a ON a.id=j.artist_id
                ORDER BY j.album_id, j.position
                """)
            for row in try db.rows("SELECT id,title FROM albums") {
                try Task.checkCancellation()
                let id = row["id"]!.string
                try upsertSearchDocument(db, .album(id: id, title: row["title"]!.string, artists: albumArtists[id] ?? []))
            }
            for row in try db.rows("SELECT id,name FROM artists") {
                try Task.checkCancellation()
                try upsertSearchDocument(db, .artist(id: row["id"]!.string, name: row["name"]!.string))
            }
            for row in try db.rows("SELECT id,name FROM composers") {
                try Task.checkCancellation()
                try upsertSearchDocument(db, .composer(id: row["id"]!.string, name: row["name"]!.string))
            }
            for row in try db.rows("SELECT id,name,description FROM playlists") {
                try Task.checkCancellation()
                try upsertSearchDocument(db, .playlist(id: row["id"]!.string, name: row["name"]!.string,
                                                       description: row["description"]!.string))
            }
            try db.run("INSERT INTO search_index (search_index) VALUES ('optimize')")
        }
    }

    func search(_ query: SearchQuery) throws -> [SearchHit] {
        guard !query.isEmpty else { return [] }
        let db = try database()
        // Every term must match; an exact multi-term phrase ranks first (desktop boost 2.0).
        let phrase = query.phraseExpression.map { _ in
            "search_index.rowid IN (SELECT rowid FROM search_index WHERE search_index MATCH ?)"
        } ?? "0"
        var values: [SQLiteValue] = query.phraseExpression.map { [.text($0)] } ?? []
        values += [.text(query.expression), .integer(Int64(SearchQuery.limit))]
        let rows = try db.rows("""
            SELECT d.doc_type, d.entity_id, bm25(search_index) AS bm25_score, (\(phrase)) AS phrase
            FROM search_index JOIN search_documents d ON d.id = search_index.rowid
            WHERE search_index MATCH ? ORDER BY phrase DESC, bm25_score, d.id LIMIT ?
            """, values: values)
        return rows.compactMap { row in
            guard let type = SearchDocumentType(rawValue: row["doc_type"]!.string) else { return nil }
            let phraseBonus = row["phrase"]!.integer == 1 ? 2.0 : 1.0
            return SearchHit(id: row["entity_id"]!.string, type: type, score: -row["bm25_score"]!.double * phraseBonus)
        }
    }

    func albumSummaries(ids: [String]) throws -> [AlbumSummary] {
        var albums = try inBatches(ids) { db, placeholders, values in
            try db.rows("SELECT id,title,artwork_key FROM albums WHERE id IN (\(placeholders))", values: values).map {
                AlbumSummary(id: $0["id"]!.string, title: $0["title"]!.string, artworkKey: $0["artwork_key"]!.string, artists: [])
            }
        }
        let index = Dictionary(uniqueKeysWithValues: albums.enumerated().map { ($0.element.id, $0.offset) })
        let artists = try inBatches(albums.map(\.id)) { db, placeholders, values in
            try db.rows("""
                SELECT j.album_id,a.id,a.name FROM album_artists j JOIN artists a ON a.id=j.artist_id
                WHERE j.album_id IN (\(placeholders)) ORDER BY j.album_id,j.position
                """, values: values)
        }
        for row in artists {
            if let position = index[row["album_id"]!.string] {
                albums[position].artists.append(ArtistReference(id: row["id"]!.string, name: row["name"]!.string))
            }
        }
        return albums
    }

    func artistSummaries(ids: [String]) throws -> [ArtistSummary] {
        try inBatches(ids) { db, placeholders, values in
            try db.rows("""
                SELECT id,name,COALESCE(NULLIF(artwork_key_manual,''),NULLIF(artwork_key_local,''),
                    NULLIF(artwork_key_online,''),'') AS artwork_key
                FROM artists WHERE id IN (\(placeholders))
                """, values: values).map {
                ArtistSummary(id: $0["id"]!.string, name: $0["name"]!.string, artworkKey: $0["artwork_key"]!.string)
            }
        }
    }

    func composers(ids: [String]) throws -> [Composer] {
        try inBatches(ids) { db, placeholders, values in
            try db.rows("SELECT id,name,normalization_key FROM composers WHERE id IN (\(placeholders))", values: values).map {
                Composer(id: $0["id"]!.string, name: $0["name"]!.string, normalizationKey: $0["normalization_key"]!.string)
            }
        }
    }

    /// Runs a bound `IN (...)` query in batches below SQLite's parameter limit.
    func inBatches<T>(_ ids: [String], _ query: (SQLiteConnection, String, [SQLiteValue]) throws -> [T]) throws -> [T] {
        let db = try database()
        var result: [T] = []
        for start in stride(from: 0, to: ids.count, by: 500) {
            let batch = ids[start..<min(start + 500, ids.count)]
            result += try query(db, Array(repeating: "?", count: batch.count).joined(separator: ","), batch.map(SQLiteValue.text))
        }
        return result
    }
}
