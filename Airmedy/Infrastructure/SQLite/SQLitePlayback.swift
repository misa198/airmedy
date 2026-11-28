import Foundation

extension SQLiteStore: PlaybackRepository {
    func samplePlaybackTracks(limit: Int) throws -> [Track] {
        guard limit > 0 else { throw LibraryError.invalidSettings }
        let ids = try database().rows("""
            SELECT id FROM (
                SELECT id,sort_title FROM tracks ORDER BY random() LIMIT ?
            ) ORDER BY sort_title,id
            """, values: [.integer(Int64(limit))]).map { $0["id"]!.string }
        return try playbackTracks(ids: ids)
    }

    func recentlyAddedTracks(limit: Int) throws -> [Track] {
        guard (1...500).contains(limit) else { throw LibraryError.invalidSettings }
        let tracks = try database().rows("""
            SELECT t.id,t.path,t.title,t.sort_title,t.album_id,t.duration,t.isrc,t.artwork_key,t.raw_artist_names,t.is_favorite,
                   COALESCE(a.title,'') AS album_title, COALESCE(a.artwork_key,'') AS album_artwork_key
            FROM tracks t LEFT JOIN albums a ON a.id=t.album_id
            ORDER BY t.created_at DESC,t.id LIMIT ?
            """, values: [.integer(Int64(limit))]).map { row in
                var track = Self.playbackTrack(row)
                if track.artworkKey.isEmpty { track.artworkKey = row["album_artwork_key"]!.string }
                return track
            }
        return try withTrackRelationships(tracks)
    }

    func albumTracks(id: String, offset: Int, limit: Int?) throws -> [Track] {
        guard !id.isEmpty, offset >= 0, limit.map({ $0 > 0 }) ?? true else { throw LibraryError.invalidSettings }
        try Task.checkCancellation()
        let tracks = try database().rows("""
            SELECT \(Self.tableProjection)
            FROM tracks t JOIN albums a ON a.id=t.album_id
            WHERE t.album_id=? ORDER BY t.disc_number,t.track_number,t.sort_title,t.id LIMIT ? OFFSET ?
            """, values: [.text(id), .integer(Int64(limit ?? -1)), .integer(Int64(offset))]).map(Self.playbackTrack)
        var result: [Track] = []
        for offset in stride(from: 0, to: tracks.count, by: 500) {
            try Task.checkCancellation()
            result += try withTrackRelationships(Array(tracks[offset..<min(offset + 500, tracks.count)]))
        }
        return result
    }

    func withTrackRelationships(_ tracks: [Track]) throws -> [Track] {
        guard !tracks.isEmpty else { return tracks }
        var tracks = tracks
        let index = Dictionary(uniqueKeysWithValues: tracks.enumerated().map { ($0.element.id, $0.offset) })
        let placeholders = Array(repeating: "?", count: tracks.count).joined(separator: ",")
        let rows = try database().rows("""
            WITH selected AS (SELECT id FROM tracks WHERE id IN (\(placeholders)))
            SELECT r.track_id,a.id,a.name,r.position,'artist' AS kind,'' AS normalization_key
            FROM selected s JOIN track_artists r ON r.track_id=s.id JOIN artists a ON a.id=r.artist_id
            UNION ALL
            SELECT r.track_id,a.id,a.name,r.position,'albumArtist',''
            FROM selected s JOIN track_album_artists r ON r.track_id=s.id JOIN artists a ON a.id=r.artist_id
            UNION ALL
            SELECT r.track_id,g.id,g.name,r.position,'genre',g.normalization_key
            FROM selected s JOIN track_genres r ON r.track_id=s.id JOIN genres g ON g.id=r.genre_id
            UNION ALL
            SELECT r.track_id,c.id,c.name,r.position,'composer',c.normalization_key
            FROM selected s JOIN track_composers r ON r.track_id=s.id JOIN composers c ON c.id=r.composer_id
            ORDER BY track_id,kind,position
            """, values: tracks.map { .text($0.id) })
        for row in rows {
            guard let position = index[row["track_id"]!.string] else { continue }
            let id = row["id"]!.string
            let name = row["name"]!.string
            switch row["kind"]!.string {
            case "artist": tracks[position].artists.append(ArtistReference(id: id, name: name))
            case "albumArtist": tracks[position].albumArtists.append(ArtistReference(id: id, name: name))
            case "genre":
                tracks[position].genres.append(Genre(id: id, name: name, normalizationKey: row["normalization_key"]!.string))
            case "composer":
                tracks[position].composers.append(Composer(id: id, name: name, normalizationKey: row["normalization_key"]!.string))
            default: break
            }
        }
        return tracks
    }

    func playbackTracks(offset: Int, limit: Int) throws -> [Track] {
        guard offset >= 0, (1...500).contains(limit) else { throw LibraryError.invalidSettings }
        let rows = try database().rows("""
            SELECT \(Self.tableProjection) FROM tracks t LEFT JOIN albums a ON a.id=t.album_id
            ORDER BY t.sort_title,t.id LIMIT ? OFFSET ?
            """, values: [.integer(Int64(limit)), .integer(Int64(offset))])
        return try withTrackRelationships(rows.map(Self.playbackTrack))
    }

    static let tableProjection = """
        t.id,t.path,t.title,t.sort_title,t.album_id,t.duration,t.isrc,t.raw_artist_names,t.is_favorite,
        t.release_date,t.original_date,t.play_count,t.disc_number,t.track_number,
        t.raw_genre_names,t.raw_album_artist_names,t.raw_composer_names,t.created_at,
        COALESCE(NULLIF(t.artwork_key,''),a.artwork_key,'') AS artwork_key,
        COALESCE(a.title,'') AS album_title, COALESCE(a.sort_title,'') AS album_sort_title,
        COALESCE(a.release_date,'') AS album_release_date, COALESCE(a.original_date,'') AS album_original_date
        """

    func playbackTracks(ids: [String]) throws -> [Track] {
        var tracks: [String: Track] = [:]
        for batch in stride(from: 0, to: ids.count, by: 500) {
            let part = Array(ids[batch..<min(batch + 500, ids.count)])
            let sql = """
                SELECT \(Self.tableProjection) FROM tracks t LEFT JOIN albums a ON a.id=t.album_id WHERE t.id IN (
                """ + Array(repeating: "?", count: part.count).joined(separator: ",") + ")"
            let rows = try database().rows(sql, values: part.map(SQLiteValue.text))
            for track in try withTrackRelationships(rows.map(Self.playbackTrack)) { tracks[track.id] = track }
        }
        return ids.compactMap { tracks[$0] }
    }

    func similarTracks(seedID: String, excluding ids: [String], limit: Int) throws -> [Track] {
        guard limit > 0 else { return [] }
        let excluded = String(decoding: try JSONEncoder().encode(ids), as: UTF8.self)
        let rows = try database().rows("""
            WITH differences AS (
                SELECT candidate.track_id AS id,
                       candidate.energy - seed.energy AS energy,
                       candidate.danceability - seed.danceability AS danceability,
                       candidate.brightness - seed.brightness AS brightness,
                       (candidate.tempo - seed.tempo) / 200.0 AS tempo
                FROM track_features seed CROSS JOIN track_features candidate
                WHERE seed.track_id = ? AND candidate.track_id != seed.track_id
                  AND seed.energy IS NOT NULL AND candidate.energy IS NOT NULL
                  AND seed.danceability IS NOT NULL AND candidate.danceability IS NOT NULL
                  AND seed.brightness IS NOT NULL AND candidate.brightness IS NOT NULL
                  AND seed.tempo IS NOT NULL AND candidate.tempo IS NOT NULL
                  AND candidate.track_id NOT IN (SELECT value FROM json_each(?))
            )
            SELECT id FROM differences
            ORDER BY energy * energy + danceability * danceability + brightness * brightness + tempo * tempo, id
            LIMIT ?
            """, values: [.text(seedID), .text(excluded), .integer(Int64(limit))])
        return try playbackTracks(ids: rows.compactMap { $0["id"]?.string })
    }

    func trackInfo(id: String) throws -> Track? {
        try Task.checkCancellation()
        guard let row = try database().rows("""
            SELECT \(Self.tableProjection), t.total_tracks,t.total_discs,
                   t.label,t.copyright,t.format,t.bitrate,t.sample_rate,t.bit_depth,t.codec,t.bpm,t.file_size
            FROM tracks t LEFT JOIN albums a ON a.id=t.album_id WHERE t.id=?
            """, values: [.text(id)]).first else { return nil }
        var track = Self.playbackTrack(row)
        track.totalTracks = Int(row["total_tracks"]!.integer)
        track.totalDiscs = Int(row["total_discs"]!.integer)
        track.label = row["label"]!.string
        track.copyright = row["copyright"]!.string
        track.format = row["format"]!.string
        track.bitrate = Int(row["bitrate"]!.integer)
        track.sampleRate = Int(row["sample_rate"]!.integer)
        track.bitDepth = Int(row["bit_depth"]!.integer)
        track.codec = row["codec"]!.string
        track.bpm = Int(row["bpm"]!.integer)
        track.fileSize = row["file_size"]!.integer
        return track
    }

    func accessibleFolder(for path: String) throws -> AccessibleFolder? {
        try database().rows("SELECT id,path,bookmark_data FROM watched_folders").compactMap { row -> AccessibleFolder? in
            let root = row["path"]!.string
            guard LibraryPolicy.contains(root: root, path: path) else { return nil }
            return AccessibleFolder(id: row["id"]!.string, path: root, bookmark: row["bookmark_data"]!.data)
        }.max { $0.path.count < $1.path.count }
    }

    func loadPlayback() throws -> SavedPlayback {
        guard let json = try database().rows("SELECT state FROM playback_state WHERE id=1").first?["state"]?.string else {
            return SavedPlayback()
        }
        return try JSONDecoder().decode(SavedPlayback.self, from: Data(json.utf8))
    }

    func savePlayback(_ state: SavedPlayback) throws {
        var state = state
        if try !analysisEnabled() { state.normalizationEnabled = false }
        let json = String(decoding: try JSONEncoder().encode(state), as: UTF8.self)
        try database().run("UPDATE playback_state SET state=? WHERE id=1", values: [.text(json)])
    }

    func analysisEnabled() throws -> Bool {
        try database().integers("SELECT library_analysis_enabled FROM app_settings WHERE id=1").first == 1
    }

    func gainMetrics(trackID: String, albumID: String?) throws -> GainMetrics? {
        guard let row = try database().rows("SELECT loudness_lufs,true_peak FROM track_features WHERE track_id=?",
                                            values: [.text(trackID)]).first,
              case .real(let loudness) = row["loudness_lufs"] else { return nil }
        let peak: Double?
        if case .real(let value) = row["true_peak"] { peak = value } else { peak = nil }
        var albumAverage: Double?
        if let albumID, !albumID.isEmpty,
           let value = try database().rows("""
               SELECT AVG(f.loudness_lufs) AS loudness FROM track_features f
               JOIN tracks t ON t.id=f.track_id WHERE t.album_id=? AND f.loudness_lufs IS NOT NULL
               """, values: [.text(albumID)]).first?["loudness"], case .real(let average) = value {
            albumAverage = average
        }
        return GainMetrics(loudnessLUFS: loudness, truePeak: peak, albumAverageLUFS: albumAverage)
    }

    static func playbackTrack(_ row: [String: SQLiteValue]) -> Track {
        var track = Track()
        track.id = row["id"]!.string
        track.path = row["path"]!.string
        track.title = row["title"]!.string
        track.sortTitle = row["sort_title"]!.string
        track.duration = Int(row["duration"]!.integer)
        track.isrc = row["isrc"]!.string
        track.artworkKey = row["artwork_key"]!.string
        track.rawArtistNames = row["raw_artist_names"]!.string
        track.albumTitle = row["album_title"]!.string
        track.isFavorite = row["is_favorite"]!.integer == 1
        if case .text(let id) = row["album_id"] { track.albumID = id }
        track.albumSortTitle = row["album_sort_title"]?.string ?? ""
        track.releaseDate = row["release_date"]?.string ?? ""
        track.originalDate = row["original_date"]?.string ?? ""
        track.albumReleaseDate = row["album_release_date"]?.string ?? ""
        track.albumOriginalDate = row["album_original_date"]?.string ?? ""
        track.playCount = Int(row["play_count"]?.integer ?? 0)
        track.discNumber = Int(row["disc_number"]?.integer ?? 0)
        track.trackNumber = Int(row["track_number"]?.integer ?? 0)
        track.rawGenreNames = row["raw_genre_names"]?.string ?? ""
        track.rawAlbumArtistNames = row["raw_album_artist_names"]?.string ?? ""
        track.rawComposerNames = row["raw_composer_names"]?.string ?? ""
        if let date = row["created_at"]?.string {
            track.dateAdded = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(date)
            // Native imports also store UTC timestamps without a zone suffix.
            if track.dateAdded == nil { track.dateAdded = try? timestampFormat.parse(date) }
        }
        return track
    }
}
