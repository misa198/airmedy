import Foundation
import SharedLogic

extension IOSLibrarySyncStore {
    @concurrent func addTracksToPlaylist(_ trackIDs: [String], playlistID: String) async throws {
        try database.transaction {
            guard let planID = try database.query("SELECT planId FROM sync_plans WHERE active = 1").first?["planId"]?.string else {
                throw LibraryStoreError.playlistUnavailable
            }
            let favorites = playlistID == LibraryPlaylist.favoritesID
            if !favorites {
                let editable = try database.query("""
                    SELECT 1 FROM sync_playlists WHERE planId = ? AND playlistId = ?
                        AND COALESCE(json_extract(rawJson, '$.playlist.is_smart'), json_extract(rawJson, '$.is_smart'), 0) = 0
                    """, .text(planID), .text(playlistID))
                guard !editable.isEmpty else { throw LibraryStoreError.playlistUnavailable }
            }
            let latest = try database.query("SELECT MAX(updatedAt) AS latest FROM playlist_additions")
                .first?["latest"]?.int64 ?? 0
            let timestamp = max(currentMillis(), latest + 1)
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
            SELECT playlistId, trackId, mutationId, updatedAt FROM playlist_additions
            WHERE acknowledged = 0 ORDER BY updatedAt
            """).compactMap { row in
            guard let playlistID = row["playlistId"]?.string, let trackID = row["trackId"]?.string,
                  let mutationID = row["mutationId"]?.string, let updatedAt = row["updatedAt"]?.int64 else { return nil }
            let favorites = playlistID == LibraryPlaylist.favoritesID
            return PlaylistMutation(mutationId: mutationID, playlistId: playlistID,
                                    operation: favorites ? .setFavorite : .addTrack, updatedAt: updatedAt,
                                    payload: PlaylistMutationPayload(name: nil, description: nil, trackId: trackID,
                                                                     previousTrackId: nil, nextTrackId: nil, artworkSha256: nil,
                                                                     isFavorite: favorites ? KotlinBoolean(bool: true) : nil))
        }
    }

    func acknowledgePlaylistMutations(results: [PlaylistMutationResult]) async throws {
        try database.transaction {
            for result in results {
                if result.status == .applied || result.status == .duplicate {
                    // Keep the local addition visible until the replacement snapshot activates.
                    try database.execute("UPDATE playlist_additions SET acknowledged = 1 WHERE mutationId = ?",
                                         .text(result.mutationId))
                } else {
                    try database.execute("DELETE FROM playlist_additions WHERE mutationId = ?", .text(result.mutationId))
                }
            }
        }
    }
}
