import Foundation
import SharedLogic

extension IOSLibrarySyncStore {
    @concurrent func createPlaylist(name rawName: String, artwork: Data?) async throws -> String {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.utf8.contains(0) else { throw LibraryStoreError.invalidPlaylistName }
        let id = UUID().uuidString.lowercased()
        let artworkPath = artwork.map { _ in "playlist-artwork/\(id).jpg" }
        let hash = artwork?.sha256Hex
        do {
            try database.transaction {
                try Task.checkCancellation()
                if let artwork, let artworkPath {
                    try writePlaylistArtwork(artwork, path: artworkPath)
                }
                try database.execute("""
                    INSERT INTO local_playlists(playlistId, name, createMutationId, updatedAt,
                        artworkMutationId, artworkPath, artworkHash, artworkSize)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                    """, .text(id), .text(name), .text(UUID().uuidString.lowercased()), .integer(currentMillis()),
                    SQLiteValue(artwork.map { _ in UUID().uuidString.lowercased() }), SQLiteValue(artworkPath),
                    SQLiteValue(hash), artwork.map { SQLiteValue($0.count) } ?? .null)
            }
        } catch {
            if let artworkPath { removeFile(artworkPath) }
            throw error
        }
        return id
    }

    @concurrent func updatePlaylist(id: String, name rawName: String?, artwork: Data?, clearArtwork: Bool) async throws {
        let name = rawName?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let name, name.isEmpty || name.utf8.contains(0) { throw LibraryStoreError.invalidPlaylistName }
        guard id != LibraryPlaylist.favoritesID || name == nil else { throw LibraryStoreError.playlistUnavailable }
        let artworkMutationID = UUID().uuidString.lowercased()
        let artworkPath = artwork.map { _ in "playlist-artwork/\(artworkMutationID).jpg" }
        let hash = artwork?.sha256Hex
        do {
            try database.transaction {
                try Task.checkCancellation()
                let target = try playlistEditTarget(id: id)
                guard target["syncFailed"]?.int != 1 else { throw LibraryStoreError.playlistUnavailable }
                let timestamp = try nextPlaylistTimestamp(id: id)
                if let name {
                    try database.execute("""
                        INSERT INTO playlist_edits(mutationId, playlistId, operation, updatedAt, name, description)
                        VALUES (?, ?, 'UPDATE', ?, ?, ?)
                        """, .text(UUID().uuidString.lowercased()), .text(id), .integer(timestamp), .text(name),
                        SQLiteValue(target["description"]?.string))
                }
                if let artwork, let artworkPath {
                    try writePlaylistArtwork(artwork, path: artworkPath)
                    try database.execute("""
                        INSERT INTO playlist_edits(mutationId, playlistId, operation, updatedAt, artworkPath, artworkHash, artworkSize)
                        VALUES (?, ?, 'SET_ARTWORK', ?, ?, ?, ?)
                        """, .text(artworkMutationID), .text(id), .integer(timestamp + 1), .text(artworkPath),
                        SQLiteValue(hash), SQLiteValue(artwork.count))
                } else if clearArtwork {
                    try database.execute("""
                        INSERT INTO playlist_edits(mutationId, playlistId, operation, updatedAt)
                        VALUES (?, ?, 'REMOVE_ARTWORK', ?)
                        """, .text(artworkMutationID), .text(id), .integer(timestamp + 1))
                }
            }
        } catch {
            if let artworkPath { removeFile(artworkPath) }
            throw error
        }
    }

    @concurrent func deletePlaylist(id: String) async throws {
        guard id != LibraryPlaylist.favoritesID else { throw LibraryStoreError.playlistUnavailable }
        let retiredArtwork = try database.transaction { () -> [String] in
            try Task.checkCancellation()
            let target = try playlistEditTarget(id: id)
            if target["syncFailed"]?.int == 1 {
                return try discardLocalPlaylist(id: id)
            }
            try database.execute("""
                INSERT INTO playlist_edits(mutationId, playlistId, operation, updatedAt)
                VALUES (?, ?, 'DELETE', ?)
                """, .text(UUID().uuidString.lowercased()), .text(id), .integer(try nextPlaylistTimestamp(id: id)))
            return []
        }
        retiredArtwork.forEach(removeFile)
    }

    func stagedPlaylistArtwork(sha256: String) async throws -> StagedPlaylistArtwork? {
        let row = try database.query("""
            SELECT artworkPath, artworkSize FROM local_playlists
            WHERE artworkHash = ?1 AND artworkMutationId IS NOT NULL
            UNION ALL
            SELECT artworkPath, artworkSize FROM playlist_edits WHERE artworkHash = ?1 AND acknowledged = 0
            LIMIT 1
            """, .text(sha256)).first
        guard let path = cachedPath(row?["artworkPath"]?.string), let size = row?["artworkSize"]?.int64 else { return nil }
        return StagedPlaylistArtwork(sha256: sha256, mime: "image/jpeg", size: size, relativePath: path)
    }

    @concurrent func addTracksToPlaylist(_ trackIDs: [String], playlistID: String) async throws {
        try database.transaction {
            guard let planID = try database.query("SELECT planId FROM sync_plans WHERE active = 1").first?["planId"]?.string else {
                throw LibraryStoreError.playlistUnavailable
            }
            let favorites = playlistID == LibraryPlaylist.favoritesID
            if !favorites {
                let target = try playlistEditTarget(id: playlistID)
                guard target["syncFailed"]?.int != 1 else { throw LibraryStoreError.playlistUnavailable }
            }
            let timestamp = try nextPlaylistTimestamp(id: playlistID)
            for (offset, trackID) in trackIDs.enumerated() {
                try Task.checkCancellation()
                try database.execute("""
                    INSERT INTO playlist_additions(playlistId, trackId, mutationId, updatedAt)
                    SELECT ?1, trackId, ?2, ?3 FROM sync_tracks
                    WHERE planId = ?4 AND trackId = ?5 AND CASE WHEN ?6 THEN
                        COALESCE(json_extract(rawJson, '$.is_favorite'), 0) = 0
                    ELSE NOT EXISTS (
                        SELECT 1 FROM sync_playlists s JOIN json_each(s.trackIdsJson) member
                        WHERE s.planId = ?4 AND s.playlistId = ?1 AND member.value = ?5
                    ) END
                    ON CONFLICT(playlistId, trackId) DO NOTHING
                    """, .text(playlistID), .text(UUID().uuidString.lowercased()), .integer(timestamp + Int64(offset)),
                    .text(planID), .text(trackID), SQLiteValue(favorites))
            }
        }
    }

    func pendingPlaylistMutations() async throws -> [PlaylistMutation] {
        try database.query("""
            SELECT playlistId, trackId, mutationId, updatedAt, NULL AS name, NULL AS artworkHash,
                NULL AS description, CASE WHEN playlistId = 'favorites' THEN 'SET_FAVORITE' ELSE 'ADD_TRACK' END AS operation
            FROM playlist_additions WHERE acknowledged = 0
            UNION ALL
            SELECT playlistId, NULL, createMutationId, updatedAt, name, NULL, NULL, 'CREATE' FROM local_playlists
            WHERE createMutationId IS NOT NULL
            UNION ALL
            SELECT playlistId, NULL, artworkMutationId, updatedAt + 1, NULL, artworkHash, NULL, 'SET_ARTWORK' FROM local_playlists
            WHERE artworkMutationId IS NOT NULL
            UNION ALL
            SELECT playlistId, NULL, mutationId, updatedAt, name, artworkHash, description, operation
            FROM playlist_edits WHERE acknowledged = 0
            ORDER BY updatedAt, mutationId
            """).compactMap { row in
            guard let playlistID = row["playlistId"]?.string,
                  let mutationID = row["mutationId"]?.string, let updatedAt = row["updatedAt"]?.int64,
                  let operation = PlaylistMutationOperation.entries.first(where: { $0.name == row["operation"]?.string })
            else { return nil }
            return PlaylistMutation(mutationId: mutationID, playlistId: playlistID,
                                    operation: operation, updatedAt: updatedAt,
                                    payload: PlaylistMutationPayload(name: row["name"]?.string, description: row["description"]?.string,
                                                                     trackId: row["trackId"]?.string, previousTrackId: nil, nextTrackId: nil,
                                                                     artworkSha256: row["artworkHash"]?.string,
                                                                     isFavorite: operation == .setFavorite ? KotlinBoolean(bool: true) : nil))
        }
    }

    func acknowledgePlaylistMutations(results: [PlaylistMutationResult]) async throws {
        let retiredArtwork = try database.transaction {
            var retiredArtwork: [String] = []
            for result in results {
                let mutation = SQLiteValue.text(result.mutationId)
                let accepted = result.status == .applied || result.status == .duplicate
                if !accepted {
                    try database.execute("""
                        DELETE FROM playlist_additions WHERE playlistId IN (
                            SELECT playlistId FROM local_playlists WHERE createMutationId = ?
                        )
                        """, mutation)
                }
                if result.status == .scopeConflict {
                    let local = try database.query("SELECT playlistId FROM local_playlists WHERE createMutationId = ?", mutation).first
                    if let id = local?["playlistId"]?.string {
                        retiredArtwork.append(contentsOf: try discardLocalPlaylist(id: id))
                    }
                } else if accepted {
                    try database.execute("UPDATE local_playlists SET createMutationId = NULL WHERE createMutationId = ?", mutation)
                } else {
                    try database.execute("""
                        UPDATE local_playlists SET createMutationId = NULL, artworkMutationId = NULL, syncFailed = 1
                        WHERE createMutationId = ?
                        """, mutation)
                }
                try database.execute("UPDATE local_playlists SET artworkMutationId = NULL WHERE artworkMutationId = ?", mutation)
                if accepted {
                    // Keep the local projection until the replacement snapshot activates.
                    try database.execute("UPDATE playlist_additions SET acknowledged = 1 WHERE mutationId = ?",
                                         .text(result.mutationId))
                    try database.execute("UPDATE playlist_edits SET acknowledged = 1 WHERE mutationId = ?", mutation)
                } else {
                    try database.execute("DELETE FROM playlist_additions WHERE mutationId = ?", .text(result.mutationId))
                    let discarded = try database.query("DELETE FROM playlist_edits WHERE mutationId = ? RETURNING artworkPath", mutation)
                    retiredArtwork.append(contentsOf: discarded.compactMap { $0["artworkPath"]?.string })
                }
            }
            return retiredArtwork
        }
        retiredArtwork.forEach(removeFile)
    }

    private func playlistEditTarget(id: String) throws -> SQLiteDatabase.Row {
        if id == LibraryPlaylist.favoritesID { return [:] }
        let row = try database.query("""
            SELECT * FROM (
                SELECT COALESCE(json_extract(s.rawJson, '$.playlist.is_smart'), json_extract(s.rawJson, '$.is_smart'), 0) AS isSmart,
                    COALESCE(json_extract(s.rawJson, '$.playlist.description'), json_extract(s.rawJson, '$.description')) AS description,
                    0 AS syncFailed
                FROM sync_playlists s JOIN sync_plans p ON p.planId = s.planId AND p.active = 1
                WHERE s.playlistId = ?1
                UNION ALL SELECT 0, NULL, syncFailed FROM local_playlists WHERE playlistId = ?1
            )
            WHERE NOT EXISTS (SELECT 1 FROM playlist_edits WHERE playlistId = ?1 AND operation = 'DELETE')
            LIMIT 1
            """, .text(id)).first
        guard let row, row["isSmart"]?.int != 1 else { throw LibraryStoreError.playlistUnavailable }
        return row
    }

    private func nextPlaylistTimestamp(id: String) throws -> Int64 {
        let local = try database.query("""
            SELECT MAX(updatedAt) AS latest FROM (
                SELECT updatedAt FROM playlist_additions
                UNION ALL SELECT updatedAt + 1 FROM local_playlists WHERE playlistId = ?1
                UNION ALL SELECT updatedAt FROM playlist_edits WHERE playlistId = ?1
            )
            """, .text(id)).first?["latest"]?.int64 ?? 0
        return max(currentMillis(), local + 1)
    }

    private func writePlaylistArtwork(_ artwork: Data, path: String) throws {
        let url = filesDirectory.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try artwork.write(to: url, options: .atomic)
    }

    private func discardLocalPlaylist(id: String) throws -> [String] {
        try database.execute("DELETE FROM playlist_additions WHERE playlistId = ?", .text(id))
        let local = try database.query("DELETE FROM local_playlists WHERE playlistId = ? RETURNING artworkPath", .text(id))
        let edits = try database.query("DELETE FROM playlist_edits WHERE playlistId = ? RETURNING artworkPath", .text(id))
        return (local + edits).compactMap { $0["artworkPath"]?.string }
    }
}
