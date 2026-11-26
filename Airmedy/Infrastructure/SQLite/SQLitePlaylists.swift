import Foundation

/// Desktop `internal/infra/sqlite/playlist_repository.go` plus the rule query from
/// `track_repository.GetByRules`. Rank placement policy comes from `PlaylistOrdering`.
extension SQLiteStore: PlaylistRepository {
    func playlists() throws -> [Playlist] {
        try database().rows("SELECT * FROM playlists ORDER BY name, id").map(Self.playlistRow)
    }

    func playlist(id: String) throws -> Playlist? {
        try database().rows("SELECT * FROM playlists WHERE id=?", values: [.text(id)]).first.map(Self.playlistRow)
    }

    func createPlaylist(_ playlist: Playlist, trackIDs: [String] = []) throws {
        let rules = try playlist.smartConfig.map(Self.encode)
        guard playlist.isSmart == (rules != nil) else { throw PlaylistError.invalidRule }
        guard !playlist.isSmart || trackIDs.isEmpty else { throw PlaylistError.smartTracksLocked }
        try Task.checkCancellation()
        let db = try database()
        try db.transaction {
            try db.run("""
                INSERT INTO playlists (id,name,description,artwork_key,is_smart,rules,created_at,updated_at)
                VALUES (?,?,?,?,?,?,?,?)
                """, values: [.text(playlist.id), .text(playlist.name), .text(playlist.description),
                              playlist.artworkKey.map(SQLiteValue.text) ?? .null, .integer(playlist.isSmart ? 1 : 0),
                              rules.map(SQLiteValue.text) ?? .null,
                              .text(Self.timestamp(playlist.createdAt)), .text(Self.timestamp(playlist.updatedAt))])
            if let config = playlist.smartConfig { try materialize(db, playlistID: playlist.id, config: config) }
            try append(db, playlistID: playlist.id, trackIDs: trackIDs)
            try upsertSearchDocument(db, .playlist(id: playlist.id, name: playlist.name, description: playlist.description))
        }
    }

    func updateDetails(id: String, name: String, description: String, at date: Date) throws {
        let db = try database()
        try db.transaction {
            try updateOne("UPDATE playlists SET name=?, description=?, updated_at=? WHERE id=? RETURNING id",
                          [.text(name), .text(description), .text(Self.timestamp(date)), .text(id)])
            try upsertSearchDocument(db, .playlist(id: id, name: name, description: description))
        }
    }

    func playlists(ids: [String]) throws -> [Playlist] {
        try inBatches(ids) { db, placeholders, values in
            try db.rows("SELECT * FROM playlists WHERE id IN (\(placeholders))", values: values).map(Self.playlistRow)
        }
    }

    func setArtwork(id: String, key: String?, at date: Date) throws {
        try Task.checkCancellation()
        try updateOne("UPDATE playlists SET artwork_key=?, updated_at=? WHERE id=? RETURNING id",
                      [key.map(SQLiteValue.text) ?? .null, .text(Self.timestamp(date)), .text(id)])
    }

    func deletePlaylist(id: String) throws {
        // Membership cascades with the row.
        try updateOne("DELETE FROM playlists WHERE id=? RETURNING id", [.text(id)])
    }

    func togglePinned(id: String, at date: Date) throws -> Bool {
        let stamp = SQLiteValue.text(Self.timestamp(date))
        guard let row = try database().rows("""
            UPDATE playlists SET pinned_at = CASE WHEN pinned_at IS NULL THEN ? ELSE NULL END, updated_at=?
            WHERE id=? RETURNING pinned_at
            """, values: [stamp, stamp, .text(id)]).first else { throw PlaylistError.notFound }
        return row["pinned_at"] != .null
    }

    func updateSmartRules(id: String, config: SmartPlaylistConfig, name: String?, at date: Date) throws {
        let rules = try Self.encode(config)
        try Task.checkCancellation()
        let db = try database()
        try db.transaction {
            guard let updated = try db.rows("""
                UPDATE playlists SET rules=?, name=COALESCE(?, name), updated_at=?
                WHERE id=? AND is_smart=1 RETURNING description
                """, values: [.text(rules), name.map(SQLiteValue.text) ?? .null,
                              .text(Self.timestamp(date)), .text(id)]).first else {
                throw PlaylistError.notFound
            }
            try materialize(db, playlistID: id, config: config)
            if let name {
                try upsertSearchDocument(db, .playlist(id: id, name: name, description: updated["description"]?.string ?? ""))
            }
        }
    }

    func playlistTracks(id: String, limit: Int?) throws -> [Track] {
        var values: [SQLiteValue] = [.text(id)]
        if let limit { values.append(.integer(Int64(limit))) }
        let rows = try database().rows("""
            SELECT \(Self.tableProjection) FROM playlist_tracks pt JOIN tracks t ON t.id=pt.track_id
            LEFT JOIN albums a ON a.id=t.album_id
            WHERE pt.playlist_id=? ORDER BY pt.position, pt.track_id
            """ + (limit == nil ? "" : " LIMIT ?"), values: values)
        return try withTrackRelationshipsInBatches(rows.map(Self.playbackTrack))
    }

    func matchingTracks(_ config: SmartPlaylistConfig, cap: Int?) throws -> [Track] {
        let rows = try matchRows(try database(), config: config, cap: cap, projection: Self.tableProjection)
        return try withTrackRelationshipsInBatches(rows.map(Self.playbackTrack))
    }

    func appendTracks(playlistID: String, trackIDs: [String]) throws {
        guard !trackIDs.isEmpty else { return }
        let db = try database()
        // Reading the last rank inside the writer transaction keeps concurrent appends unique.
        try db.transaction { try append(db, playlistID: playlistID, trackIDs: trackIDs) }
    }

    func removeTracks(playlistID: String, trackIDs: [String]) throws {
        let ids = String(decoding: try JSONEncoder().encode(trackIDs), as: UTF8.self)
        try database().run("""
            DELETE FROM playlist_tracks WHERE playlist_id=? AND track_id IN (SELECT value FROM json_each(?))
            """, values: [.text(playlistID), .text(ids)])
    }

    func moveTrack(playlistID: String, trackID: String, after previousID: String?, before nextID: String?) throws {
        let db = try database()
        try db.transaction { try move(db, playlistID: playlistID, trackID: trackID, after: previousID, before: nextID) }
    }

    /// Ranks a member between its neighbours inside the caller's writer transaction.
    func move(_ db: SQLiteConnection, playlistID: String, trackID: String,
              after previousID: String?, before nextID: String?) throws {
        func rank(_ id: String) throws -> String {
            guard let row = try db.rows("SELECT position FROM playlist_tracks WHERE playlist_id=? AND track_id=?",
                                        values: [.text(playlistID), .text(id)]).first else {
                throw PlaylistError.missingTrack
            }
            return row["position"]!.string
        }
        _ = try rank(trackID)
        let position = try PlaylistOrdering.position(after: try previousID.map(rank), before: try nextID.map(rank))
        try db.run("UPDATE playlist_tracks SET position=? WHERE playlist_id=? AND track_id=?",
                   values: [.text(position), .text(playlistID), .text(trackID)])
        guard PlaylistOrdering.needsRebalance(position) else { return }
        let ids = try db.rows("SELECT track_id FROM playlist_tracks WHERE playlist_id=? ORDER BY position, track_id",
                              values: [.text(playlistID)]).map { $0["track_id"]!.string }
        for (id, rank) in zip(ids, PlaylistOrdering.rebalanced(count: ids.count)) {
            try db.run("UPDATE playlist_tracks SET position=? WHERE playlist_id=? AND track_id=?",
                       values: [.text(rank), .text(playlistID), .text(id)])
        }
    }

    func playlistIDs(containing trackID: String) throws -> [String] {
        try database().rows("SELECT playlist_id FROM playlist_tracks WHERE track_id=? ORDER BY playlist_id",
                            values: [.text(trackID)]).map { $0["playlist_id"]!.string }
    }

    // MARK: Helpers

    private func updateOne(_ sql: String, _ values: [SQLiteValue]) throws {
        guard try !database().rows(sql, values: values).isEmpty else { throw PlaylistError.notFound }
    }

    /// Clears any snapshot; a frozen playlist then stores the current match in rank order.
    private func materialize(_ db: SQLiteConnection, playlistID: String, config: SmartPlaylistConfig) throws {
        try db.run("DELETE FROM playlist_tracks WHERE playlist_id=?", values: [.text(playlistID)])
        guard !config.liveUpdating else { return }
        let ids = try matchRows(db, config: config, cap: nil, projection: "t.id").map { $0["id"]!.string }
        try append(db, playlistID: playlistID, trackIDs: ids)
    }

    func append(_ db: SQLiteConnection, playlistID: String, trackIDs: [String]) throws {
        guard !trackIDs.isEmpty else { return }
        let last = try db.rows("SELECT MAX(position) AS position FROM playlist_tracks WHERE playlist_id=?",
                               values: [.text(playlistID)]).first?["position"]?.string
        let ranks = try PlaylistOrdering.appended(after: last, count: trackIDs.count)
        // One JSON parameter avoids SQLite's bound-variable cap on large batches.
        let rows = zip(trackIDs, ranks).map { ["t": $0, "p": $1] }
        let json = String(decoding: try JSONEncoder().encode(rows), as: UTF8.self)
        try db.run("""
            INSERT OR IGNORE INTO playlist_tracks (playlist_id,track_id,position)
            SELECT ?, json_extract(value,'$.t'), json_extract(value,'$.p') FROM json_each(?)
            """, values: [.text(playlistID), .text(json)])
    }

    private func matchRows(_ db: SQLiteConnection, config: SmartPlaylistConfig, cap: Int?,
                           projection: String) throws -> [[String: SQLiteValue]] {
        let (filter, values) = try SQLiteSmartRules.whereClause(config.root, now: Date())
        var bound = values
        var sql = """
            SELECT \(projection) FROM tracks t LEFT JOIN albums a ON a.id=t.album_id
            LEFT JOIN track_features tf ON tf.track_id=t.id
            WHERE \(filter) ORDER BY \(SQLiteSmartRules.orderBy(config.order)), t.id
            """
        if let limit = config.effectiveLimit(cap: cap) {
            sql += " LIMIT ?"
            bound.append(.integer(Int64(limit)))
        }
        return try db.rows(sql, values: bound)
    }

    private func withTrackRelationshipsInBatches(_ tracks: [Track]) throws -> [Track] {
        var result: [Track] = []
        result.reserveCapacity(tracks.count)
        for start in stride(from: 0, to: tracks.count, by: 500) {
            result += try withTrackRelationships(Array(tracks[start..<min(start + 500, tracks.count)]))
        }
        return result
    }

    private static func encode(_ config: SmartPlaylistConfig) throws -> String {
        String(decoding: try JSONEncoder().encode(config), as: UTF8.self)
    }

    private static func parseDate(_ value: SQLiteValue?) -> Date? {
        guard case .text(let text)? = value else { return nil }
        return (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text))
            ?? (try? timestampFormat.parse(text))
    }

    private static func playlistRow(_ row: [String: SQLiteValue]) -> Playlist {
        let isSmart = row["is_smart"]!.integer == 1
        var config: SmartPlaylistConfig?
        if isSmart, case .text(let json) = row["rules"] {
            // Unreadable rules keep the playlist listed; evaluating it reports `invalidRule`.
            config = try? JSONDecoder().decode(SmartPlaylistConfig.self, from: Data(json.utf8))
        }
        let created = parseDate(row["created_at"]) ?? .distantPast
        var artwork: String?
        if case .text(let key) = row["artwork_key"], !key.isEmpty { artwork = key }
        return Playlist(id: row["id"]!.string, name: row["name"]!.string, description: row["description"]!.string,
                        artworkKey: artwork, pinnedAt: parseDate(row["pinned_at"]), isSmart: isSmart,
                        smartConfig: config, createdAt: created, updatedAt: parseDate(row["updated_at"]) ?? created)
    }
}

/// Translates a validated rule tree into a bound WHERE clause. Field and operator names only
/// select fixed SQL fragments here; they are never interpolated.
nonisolated enum SQLiteSmartRules {
    static func whereClause(_ group: SmartRuleGroup, now: Date) throws -> (String, [SQLiteValue]) {
        var parts: [String] = []
        var values: [SQLiteValue] = []
        for rule in group.rules {
            let (sql, bound) = try fragment(rule, now: now)
            parts.append(sql)
            values += bound
        }
        for child in group.groups {
            let (sql, bound) = try whereClause(child, now: now)
            parts.append(sql)
            values += bound
        }
        guard !parts.isEmpty else { return ("1=1", []) }
        return ("(" + parts.joined(separator: group.match == .all ? " AND " : " OR ") + ")", values)
    }

    static func orderBy(_ order: SmartPlaylistOrder) -> String {
        switch order {
        case .title: "t.sort_title"
        case .random: "RANDOM()"
        case .album: "a.title, t.disc_number, t.track_number"
        case .artist: "t.raw_artist_names"
        case .genre: "t.raw_genre_names"
        case .mostPlayed: "t.play_count DESC"
        }
    }

    private static func fragment(_ rule: SmartRule, now: Date) throws -> (String, [SQLiteValue]) {
        let operand = try rule.operand()
        switch rule.field {
        case .genre: return try relation("track_genres", "genre_id", "genres", rule.op, operand)
        case .artist: return try relation("track_artists", "artist_id", "artists", rule.op, operand)
        case .isFavorite:
            guard case .bool(let flag) = operand else { throw PlaylistError.invalidRule }
            return ("t.is_favorite = ?", [.integer(flag ? 1 : 0)])
        case .addedAt:
            // Sargable: compare the column to a precomputed cutoff (idx_tracks_created_at).
            guard case .number(let days) = operand else { throw PlaylistError.invalidRule }
            return ("t.created_at >= ?", [.text(SQLiteStore.timestamp(now.addingTimeInterval(-days * 86_400)))])
        case .year: return try number("CAST(substr(t.release_date,1,4) AS INTEGER)", rule.op, operand)
        case .bpm: return try number("t.bpm", rule.op, operand)
        case .playCount: return try number("t.play_count", rule.op, operand)
        case .duration: return try number("t.duration", rule.op, operand)
        case .bitrate: return try number("t.bitrate", rule.op, operand)
        case .energy: return try number("tf.energy", rule.op, operand)
        case .danceability: return try number("tf.danceability", rule.op, operand)
        case .brightness: return try number("tf.brightness", rule.op, operand)
        }
    }

    private static func number(_ column: String, _ op: SmartRuleOperator,
                               _ operand: SmartRuleOperand) throws -> (String, [SQLiteValue]) {
        switch (op, operand) {
        case (.between, .range(let low, let high)): return ("\(column) BETWEEN ? AND ?", [.real(low), .real(high)])
        case (.gt, .number(let value)): return ("\(column) > ?", [.real(value)])
        case (.lt, .number(let value)): return ("\(column) < ?", [.real(value)])
        case (.gte, .number(let value)): return ("\(column) >= ?", [.real(value)])
        case (.lte, .number(let value)): return ("\(column) <= ?", [.real(value)])
        default: throw PlaylistError.invalidRule
        }
    }

    private static func relation(_ join: String, _ key: String, _ names: String, _ op: SmartRuleOperator,
                                 _ operand: SmartRuleOperand) throws -> (String, [SQLiteValue]) {
        guard case .text(let text) = operand else { throw PlaylistError.invalidRule }
        let subquery = "SELECT 1 FROM \(join) j JOIN \(names) n ON j.\(key) = n.id WHERE j.track_id = t.id AND"
        switch op {
        case .is: return ("EXISTS (\(subquery) n.name = ?)", [.text(text)])
        case .contains: return ("EXISTS (\(subquery) n.name LIKE ?)", [.text("%" + text + "%")])
        case .isNot: return ("NOT EXISTS (\(subquery) n.name = ?)", [.text(text)])
        default: throw PlaylistError.invalidRule
        }
    }
}
