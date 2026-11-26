import Foundation

extension SQLiteStore {
    func artistDetails(id: String) throws -> LibraryEntityDetails? {
        try Task.checkCancellation()
        let db = try database()
        let values: [SQLiteValue] = [.text(id)]
        guard let artist = try db.rows("""
            SELECT name,COALESCE(NULLIF(artwork_key_manual,''),NULLIF(artwork_key_local,''),
                NULLIF(artwork_key_online,''),'') AS artwork_key
            FROM artists WHERE id=?1
            """, values: values).first else { return nil }

        let creditedAlbums = "SELECT album_id FROM album_artists WHERE artist_id=?1"
        let matchingTracks = """
            SELECT track_id FROM track_artists WHERE artist_id=?1
            UNION SELECT track_id FROM track_album_artists WHERE artist_id=?1
            UNION SELECT id FROM tracks WHERE album_id IN (\(creditedAlbums))
            """
        return try entityDetails(name: artist["name"]!.string, artworkKey: artist["artwork_key"]!.string,
                                 matchingTracks: matchingTracks, creditedAlbums: "UNION \(creditedAlbums)", values: values)
    }

    func genreDetails(id: String) throws -> LibraryEntityDetails? {
        try entityDetails(id: id, table: "genres",
                          matchingTracks: "SELECT track_id FROM track_genres WHERE genre_id=?1")
    }

    func composerDetails(id: String) throws -> LibraryEntityDetails? {
        try entityDetails(id: id, table: "composers",
                          matchingTracks: "SELECT track_id FROM track_composers WHERE composer_id=?1")
    }

    private func entityDetails(id: String, table: String, matchingTracks: String) throws -> LibraryEntityDetails? {
        try Task.checkCancellation()
        let values: [SQLiteValue] = [.text(id)]
        guard let row = try database().rows("SELECT name FROM \(table) WHERE id=?1", values: values).first else {
            return nil
        }
        return try entityDetails(name: row["name"]!.string, matchingTracks: matchingTracks, values: values)
    }

    private func entityDetails(name: String, artworkKey: String? = nil, matchingTracks: String,
                               creditedAlbums: String = "", values: [SQLiteValue]) throws -> LibraryEntityDetails {
        let db = try database()
        let albums = try db.rows("""
            WITH matching_tracks AS (\(matchingTracks))
            SELECT id,title,release_date,original_date,artwork_key FROM albums WHERE id IN (
                SELECT t.album_id FROM matching_tracks m JOIN tracks t ON t.id=m.track_id
                \(creditedAlbums)
            )
            """, values: values).map {
                Album(id: $0["id"]!.string, title: $0["title"]!.string,
                      releaseDate: $0["release_date"]!.string, originalDate: $0["original_date"]!.string,
                      artworkKey: $0["artwork_key"]!.string)
            }

        let rows = try db.rows("""
            WITH matching_tracks AS (\(matchingTracks))
            SELECT \(Self.tableProjection)
            FROM matching_tracks m JOIN tracks t ON t.id=m.track_id LEFT JOIN albums a ON a.id=t.album_id
            """, values: values)
        var tracks: [Track] = []
        tracks.reserveCapacity(rows.count)
        for batch in stride(from: 0, to: rows.count, by: 500) {
            try Task.checkCancellation()
            tracks += try withTrackRelationships(rows[batch..<min(batch + 500, rows.count)].map(Self.playbackTrack))
        }
        try Task.checkCancellation()
        return LibraryEntityDetails(name: name, albums: albums, tracks: tracks, artworkKey: artworkKey)
    }
}
