import Foundation
import SharedLogic

/// The iOS library mirror: staged and active sync plans, their downloaded assets and catalog
/// documents, plus listening history exchanged during reconciliation.
///
/// It implements the shared store ports; the transfer state machine stays in
/// `LibrarySyncCoordinator`. A plan is staged beside the active one and replaces it only after
/// every asset is committed, so an interrupted transfer keeps the previous library playable.
final class IOSLibrarySyncStore: NSObject, SharedLogic.LibrarySyncStore, PlaylistMutationStore,
    PlaylistArtworkStagingStore, ListeningSyncStore, @unchecked Sendable {
    let filesDirectory: URL
    let database: SQLiteDatabase

    static let schemaVersion = 7
    static let assetsDirectory = "library-sync/assets"

    init(filesDirectory: URL) throws {
        self.filesDirectory = filesDirectory
        try FileManager.default.createDirectory(at: filesDirectory, withIntermediateDirectories: true)
        database = try SQLiteDatabase(url: filesDirectory.appendingPathComponent("library-sync.sqlite"))
        super.init()
        try migrate()
    }

    static func defaultFilesDirectory() throws -> URL {
        try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("Airmedy", isDirectory: true)
    }

    // MARK: LibrarySyncStore

    func prepare(request: LibrarySyncRequest, manifest: LibrarySyncManifest) async throws {
        let wire = SyncWireJson.shared
        let tracks = wire.manifestTracks(manifest: manifest).enumerated().compactMap { index, json in
            TrackRow(json: json, syncOrder: index)
        }
        let playlists = wire.manifestPlaylists(manifest: manifest).compactMap(PlaylistRow.init(json:))
        let lyrics = wire.manifestLyrics(manifest: manifest)
        let analysis = wire.manifestAnalysis(manifest: manifest)
        let manifestJSON = wire.encodeManifest(manifest: manifest)
        let planID = request.planId
        try database.transaction {
            let cached = Dictionary(try committedAssets().map { ("\($0.sha256):\($0.size)", $0.relativePath) },
                                    uniquingKeysWith: { first, _ in first })
            try database.execute(
                "INSERT OR REPLACE INTO sync_plans(planId, desktopId, manifestJson, state, active) VALUES(?, ?, ?, 'staging', 0)",
                .text(planID), .text(request.desktopId), .text(manifestJSON))
            for asset in manifest.assets ?? [] {
                try database.execute(
                    "INSERT OR REPLACE INTO sync_assets(planId, assetId, kind, sha256, size, relativePath) VALUES(?, ?, ?, ?, ?, ?)",
                    .text(planID), .text(asset.id), .text(asset.kind), .text(asset.sha256), .integer(asset.size),
                    SQLiteValue(cached["\(asset.sha256):\(asset.size)"]))
            }
            for track in tracks {
                try database.execute("""
                    INSERT OR REPLACE INTO sync_tracks(planId, trackId, title, artists, album, albumId, artworkKey, playCount,
                        createdAt, discNumber, trackNumber, syncOrder, rawJson)
                    VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    .text(planID), .text(track.id), .text(track.title), .text(track.artists), .text(track.album),
                    .text(track.albumID), SQLiteValue(track.artworkKey), SQLiteValue(track.playCount),
                    .text(track.createdAt), SQLiteValue(track.discNumber), SQLiteValue(track.trackNumber),
                    SQLiteValue(track.syncOrder), .text(track.rawJSON))
            }
            // Local play counts survive a snapshot that has not caught up with them yet.
            try database.execute("""
                UPDATE sync_tracks SET playCount = MAX(playCount, COALESCE((
                    SELECT activeTrack.playCount FROM sync_tracks activeTrack
                    INNER JOIN sync_plans activePlan ON activePlan.planId = activeTrack.planId
                    WHERE activePlan.active = 1 AND activeTrack.trackId = sync_tracks.trackId), 0))
                WHERE planId = ?
                """, .text(planID))
            for playlist in playlists {
                try database.execute(
                    "INSERT OR REPLACE INTO sync_playlists(planId, playlistId, name, trackIdsJson, rawJson) VALUES(?, ?, ?, ?, ?)",
                    .text(planID), .text(playlist.id), .text(playlist.name), .text(playlist.trackIDsJSON), .text(playlist.rawJSON))
            }
            for (kind, documents) in [("lyric", lyrics), ("analysis", analysis)] {
                for (key, json) in documents {
                    try database.execute(
                        "INSERT OR REPLACE INTO sync_documents(planId, kind, documentKey, rawJson) VALUES(?, ?, ?, ?)",
                        .text(planID), .text(kind), .text(key), .text(json))
                }
            }
        }
    }

    func isAssetCommitted(planId: String, asset: LibrarySyncAsset) async throws -> KotlinBoolean {
        let row = try database.query("SELECT sha256, size, relativePath FROM sync_assets WHERE planId = ? AND assetId = ? LIMIT 1",
                                     .text(planId), .text(asset.id)).first
        let committed = row.map {
            $0["sha256"]?.string == asset.sha256 && $0["size"]?.int64 == asset.size &&
                cachedPath($0["relativePath"]?.string) != nil
        } ?? false
        return KotlinBoolean(bool: committed)
    }

    func cachedAssetContents() async throws -> Set<LibrarySyncAssetContent> {
        Set(try committedAssets().map { LibrarySyncAssetContent(sha256: $0.sha256, size: $0.size) })
    }

    func stageAsset(planId: String, asset: LibrarySyncAsset, pulled: PulledAsset) async throws {
        guard pulled.sha256.caseInsensitiveCompare(asset.sha256) == .orderedSame, pulled.size == asset.size,
              cachedPath(pulled.relativePath) != nil else { throw LibraryStoreError.invalidAsset }
        try database.execute("UPDATE sync_assets SET relativePath = ? WHERE planId = ? AND sha256 = ? AND size = ?",
                             .text(pulled.relativePath), .text(planId), .text(asset.sha256), .integer(asset.size))
    }

    func activate(planId: String) async throws -> [String] {
        let (assets, retiredArtwork) = try database.transaction {
            let missing = try database.query("SELECT COUNT(*) AS count FROM sync_assets WHERE planId = ? AND relativePath IS NULL",
                                             .text(planId)).first?["count"]?.int ?? 0
            guard missing == 0 else { throw LibraryStoreError.missingAssets }
            try database.execute("UPDATE sync_plans SET active = 0 WHERE active = 1")
            try database.execute("UPDATE sync_plans SET active = 1, state = 'active' WHERE planId = ?", .text(planId))
            let localArtwork = try database.query("""
                DELETE FROM local_playlists WHERE (createMutationId IS NULL AND artworkMutationId IS NULL
                    AND playlistId IN (SELECT playlistId FROM sync_playlists WHERE planId = ?))
                    OR playlistId IN (SELECT playlistId FROM playlist_edits WHERE operation = 'DELETE' AND acknowledged = 1)
                RETURNING artworkPath
                """, .text(planId)).compactMap { $0["artworkPath"]?.string }
            let editArtwork = try database.query("""
                DELETE FROM playlist_edits WHERE acknowledged = 1 RETURNING artworkPath
                """).compactMap { $0["artworkPath"]?.string }
            let assets = try database.query("SELECT assetId FROM sync_assets WHERE planId = ? ORDER BY assetId", .text(planId))
                .compactMap { $0["assetId"]?.string }
            return (assets, localArtwork + editArtwork)
        }
        retiredArtwork.forEach(removeFile)
        return assets
    }

    func finalize(planId: String) async throws {
        let (stale, active) = try database.transaction {
            let active = Set(try paths("SELECT relativePath FROM sync_assets WHERE planId = ? AND relativePath IS NOT NULL", planId))
            let stale = try paths("SELECT relativePath FROM sync_assets WHERE planId != ? AND relativePath IS NOT NULL", planId)
            for table in ["sync_assets", "sync_tracks", "sync_playlists", "sync_documents", "sync_plans"] {
                try database.execute("DELETE FROM \(table) WHERE planId != ?", .text(planId))
            }
            // Provider lyrics follow their track out of the library, as on Android.
            try database.execute("DELETE FROM provider_lyrics WHERE trackId NOT IN (SELECT trackId FROM sync_tracks WHERE planId = ?)",
                                 .text(planId))
            return (stale, active)
        }
        stale.filter { !active.contains($0) }.forEach(removeFile)
    }

    func discard(planId: String) async throws {
        let (owned, referenced) = try database.transaction {
            let owned = try paths("SELECT relativePath FROM sync_assets WHERE planId = ? AND relativePath IS NOT NULL", planId)
            let referenced = Set(try paths("SELECT relativePath FROM sync_assets WHERE planId != ? AND relativePath IS NOT NULL", planId))
            for table in ["sync_assets", "sync_tracks", "sync_playlists", "sync_documents"] {
                try database.execute("DELETE FROM \(table) WHERE planId = ?", .text(planId))
            }
            try database.execute("DELETE FROM sync_plans WHERE planId = ? AND active = 0", .text(planId))
            return (owned, referenced)
        }
        owned.filter { !referenced.contains($0) }.forEach(removeFile)
    }

    // MARK: ListeningSyncStore

    /// Raw rows outside a plausible span (for example, recorded while the device clock was set
    /// ahead) stay local: the desktop rejects a whole snapshot that contains one.
    func listeningSnapshot(reconciliationId: String, sinceMs: Int64) async throws -> ListeningSyncSnapshot {
        let nowMs = Int64((Date().timeIntervalSince1970 * 1000).rounded())
        let span = "startedAt > 0 AND endedAt >= startedAt AND endedAt <= ?"
        let sessions = try database.query("SELECT * FROM listening_sessions WHERE endedAt >= ? AND \(span)",
                                          .integer(sinceMs), .integer(nowMs)).compactMap { row -> ListeningSession? in
            guard let id = row["id"]?.string, let source = row["sourceDeviceId"]?.string, let track = row["trackId"]?.string else { return nil }
            return ListeningSession(id: id, sourceDeviceId: source, trackId: track, startedAt: row["startedAt"]?.int64 ?? 0,
                                    endedAt: row["endedAt"]?.int64 ?? 0, listenedSeconds: Int32(row["listenedSeconds"]?.int ?? 0),
                                    qualifiedPlay: row["qualifiedPlay"]?.int == 1)
        }
        let attempts = try database.query("SELECT * FROM playback_attempts WHERE endedAt >= ? AND endReason IS NOT NULL AND \(span)",
                                          .integer(sinceMs), .integer(nowMs)).compactMap { row -> PlaybackAttempt? in
            guard let id = row["id"]?.string, let source = row["sourceDeviceId"]?.string, let track = row["trackId"]?.string else { return nil }
            return PlaybackAttempt(id: id, sourceDeviceId: source, trackId: track, startedAt: row["startedAt"]?.int64 ?? 0,
                                   endedAt: row["endedAt"]?.int64 ?? 0, startPositionMs: row["startPositionMs"]?.int64 ?? 0,
                                   listenedSeconds: Int32(row["listenedSeconds"]?.int ?? 0),
                                   endReason: endReason(row["endReason"]?.string))
        }
        let dailyTracks = try database.query("SELECT * FROM daily_track_listening_stats").compactMap { row -> DailyTrackListeningStat? in
            guard let source = row["sourceDeviceId"]?.string, let date = row["localDate"]?.string, let track = row["trackId"]?.string else { return nil }
            return DailyTrackListeningStat(sourceDeviceId: source, localDate: date, trackId: track,
                                           listenedSeconds: Int32(row["listenedSeconds"]?.int ?? 0),
                                           playCount: Int32(row["playCount"]?.int ?? 0))
        }
        let dailyAttempts = try database.query("SELECT * FROM daily_playback_attempt_stats").compactMap { row -> DailyPlaybackAttemptStat? in
            guard let source = row["sourceDeviceId"]?.string, let date = row["localDate"]?.string else { return nil }
            return DailyPlaybackAttemptStat(sourceDeviceId: source, localDate: date, attempts: Int32(row["attempts"]?.int ?? 0),
                                            completed: Int32(row["completed"]?.int ?? 0), skipped: Int32(row["skipped"]?.int ?? 0),
                                            stopped: Int32(row["stopped"]?.int ?? 0),
                                            listenedSeconds: Int32(row["listenedSeconds"]?.int ?? 0))
        }
        return ListeningSyncSnapshot(version: 1, reconciliationId: reconciliationId, sessions: sessions, attempts: attempts,
                                     dailyTracks: dailyTracks, dailyAttempts: dailyAttempts, signature: "")
    }

    /// Merges the desktop's union of all devices; repeated merges are idempotent.
    func mergeListeningSnapshot(snapshot: ListeningSyncSnapshot) async throws {
        try database.transaction {
            for session in snapshot.sessions {
                try database.execute("""
                    INSERT OR IGNORE INTO listening_sessions(id, sourceDeviceId, trackId, startedAt, endedAt, listenedSeconds, qualifiedPlay)
                    VALUES(?, ?, ?, ?, ?, ?, ?)
                    """, .text(session.id), .text(session.sourceDeviceId), .text(session.trackId), .integer(session.startedAt),
                    .integer(session.endedAt), SQLiteValue(session.listenedSeconds), SQLiteValue(session.qualifiedPlay))
            }
            for attempt in snapshot.attempts {
                guard let reason = attempt.endReason else { continue }
                try database.execute("""
                    INSERT OR IGNORE INTO playback_attempts(id, sourceDeviceId, trackId, startedAt, endedAt, startPositionMs, listenedSeconds, endReason)
                    VALUES(?, ?, ?, ?, ?, ?, ?, ?)
                    """, .text(attempt.id), .text(attempt.sourceDeviceId), .text(attempt.trackId), .integer(attempt.startedAt),
                    .integer(attempt.endedAt), .integer(attempt.startPositionMs), SQLiteValue(attempt.listenedSeconds),
                    .text(reason.name.lowercased()))
            }
            for stat in snapshot.dailyTracks {
                try database.execute("""
                    INSERT INTO daily_track_listening_stats(sourceDeviceId, localDate, trackId, listenedSeconds, playCount) VALUES(?, ?, ?, ?, ?)
                    ON CONFLICT(sourceDeviceId, localDate, trackId) DO UPDATE SET
                        listenedSeconds = max(listenedSeconds, excluded.listenedSeconds), playCount = max(playCount, excluded.playCount)
                    """, .text(stat.sourceDeviceId), .text(stat.localDate), .text(stat.trackId),
                    SQLiteValue(stat.listenedSeconds), SQLiteValue(stat.playCount))
            }
            for stat in snapshot.dailyAttempts {
                try database.execute("""
                    INSERT INTO daily_playback_attempt_stats(sourceDeviceId, localDate, attempts, completed, skipped, stopped, listenedSeconds)
                    VALUES(?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(sourceDeviceId, localDate) DO UPDATE SET
                        attempts = max(attempts, excluded.attempts), completed = max(completed, excluded.completed),
                        skipped = max(skipped, excluded.skipped), stopped = max(stopped, excluded.stopped),
                        listenedSeconds = max(listenedSeconds, excluded.listenedSeconds)
                    """, .text(stat.sourceDeviceId), .text(stat.localDate), SQLiteValue(stat.attempts), SQLiteValue(stat.completed),
                    SQLiteValue(stat.skipped), SQLiteValue(stat.stopped), SQLiteValue(stat.listenedSeconds))
            }
        }
    }

    // MARK: Library queries

    static let detailTrackColumns = """
        t.trackId, t.title, t.artists, t.albumId, t.rawJson,
        COALESCE(artwork.relativePath, legacy.relativePath) AS artworkPath
        """

    static let activeDetailTrackSource = """
        FROM sync_tracks t
        INNER JOIN sync_plans p ON p.planId = t.planId AND p.active = 1
        LEFT JOIN sync_assets artwork ON artwork.planId = t.planId
            AND artwork.assetId = ('artwork:' || t.artworkKey)
        LEFT JOIN sync_assets legacy ON legacy.planId = t.planId AND legacy.assetId = t.artworkKey
        """

    @concurrent func recentlyAddedTracks() async throws -> [LibraryDetailTrack] {
        try database.query("""
            SELECT \(Self.detailTrackColumns)
            \(Self.activeDetailTrackSource)
            ORDER BY t.createdAt DESC, COALESCE(json_extract(t.rawJson, '$.sort_title'), '') COLLATE NOCASE, t.trackId
            LIMIT 50
            """).compactMap(detailTrack)
    }

    @concurrent func homeTracks() async throws -> HomeTracks {
        try Task.checkCancellation()
        let rows = try database.query("""
            WITH last_listened AS (
                SELECT trackId, MAX(endedAt) AS endedAt FROM listening_sessions GROUP BY trackId
            )
            SELECT \(Self.detailTrackColumns), last_listened.endedAt, t.playCount,
                CASE WHEN json_valid(t.rawJson) THEN t.rawJson ->> 'sort_title' END AS sortTitle,
                CASE WHEN json_valid(t.rawJson) THEN t.rawJson ->> 'updated_at' END AS updatedAt
            \(Self.activeDetailTrackSource)
            LEFT JOIN last_listened ON last_listened.trackId = t.trackId
            """)
        let ranked = try rows.map { row in
            try Task.checkCancellation()
            return (row: row, id: row["trackId"]?.string ?? "",
                    title: LibraryText.AlphabeticalKey(row["sortTitle"]?.string ?? ""),
                    playCount: row["playCount"]?.int ?? 0, updatedAt: row["updatedAt"]?.string ?? "",
                    lastListenedAt: row["endedAt"]?.int64 ?? Int64.min)
        }
        let keepListening = ranked.filter { $0.lastListenedAt != .min }.sorted {
            if $0.lastListenedAt != $1.lastListenedAt { return $0.lastListenedAt > $1.lastListenedAt }
            return ($0.title, $0.id) < ($1.title, $1.id)
        }
        let mostPlayed = ranked.filter { $0.playCount > 0 }.sorted {
            if $0.playCount != $1.playCount { return $0.playCount > $1.playCount }
            return ($0.title, $0.id) < ($1.title, $1.id)
        }
        let forgotten = ranked.sorted {
            ($0.playCount, $0.updatedAt, $0.title, $0.id) < ($1.playCount, $1.updatedAt, $1.title, $1.id)
        }
        let sectionLimit = 28
        return try HomeTracks(keepListening: keepListening.prefix(sectionLimit).compactMap { try detailTrack($0.row) },
                              mostPlayed: mostPlayed.prefix(sectionLimit).compactMap { try detailTrack($0.row) },
                              forgotten: forgotten.prefix(sectionLimit).compactMap { try detailTrack($0.row) })
    }

    func detailTrack(_ row: SQLiteDatabase.Row) throws -> LibraryDetailTrack? {
        try Task.checkCancellation()
        guard let id = row["trackId"]?.string, let title = row["title"]?.string,
              let artists = row["artists"]?.string else { return nil }
        let metadata = row["rawJson"]?.string.flatMap(jsonObject) ?? [:]
        let artworkURL = cachedPath(row["artworkPath"]?.string).map { filesDirectory.appendingPathComponent($0) }
        return LibraryDetailTrack(id: id, title: title, artists: artists,
                                  duration: max(0, jsonInt(metadata["duration"])),
                                  lyricsArtist: Self.lyricsArtist(artists, metadata: metadata),
                                  artworkURL: artworkURL, links: trackLinks(row: row, metadata: metadata))
    }

    @concurrent func favoriteTrackIDs() async throws -> Set<String> {
        Set(try database.query("SELECT trackId FROM favorite_tracks").compactMap { $0["trackId"]?.string })
    }

    @concurrent func trackMenuContext(trackID: String) async throws -> (track: LibraryDetailTrack, isFavorite: Bool)? {
        let row = try database.query("""
            SELECT t.title, t.artists, t.albumId, t.rawJson, favorite.trackId IS NOT NULL AS isFavorite
            FROM sync_tracks t
            INNER JOIN sync_plans p ON p.planId = t.planId AND p.active = 1
            LEFT JOIN favorite_tracks favorite ON favorite.trackId = t.trackId
            WHERE t.trackId = ? LIMIT 1
            """, .text(trackID)).first
        guard let row, let title = row["title"]?.string, let artists = row["artists"]?.string else { return nil }
        let metadata = row["rawJson"]?.string.flatMap(jsonObject) ?? [:]
        var links = trackLinks(row: row, metadata: metadata)
        if nonBlankText(artists) == nil { links.artists = [] }
        let track = LibraryDetailTrack(id: trackID, title: title, artists: artists,
                                       duration: max(0, jsonInt(metadata["duration"])),
                                       lyricsArtist: Self.lyricsArtist(artists, metadata: metadata), links: links)
        return (track, row["isFavorite"]?.int == 1)
    }

    @concurrent func libraryEntities(_ kind: LibraryEntityKind, id: String? = nil) async throws -> [LibraryEntity] {
        let rows = try database.query("""
            WITH metadata AS (
                SELECT t.planId, t.trackId, t.syncOrder, t.createdAt, entry.key AS position,
                    CASE WHEN entry.type = 'object' THEN entry.value END AS entity
                FROM sync_tracks t
                INNER JOIN sync_plans p ON p.planId = t.planId AND p.active = 1
                JOIN json_each(CASE WHEN json_valid(t.rawJson) THEN t.rawJson END, ?1) entry
            ), entities AS (
                SELECT *, COALESCE(NULLIF(trim(entity ->> 'artwork_key'), ''),
                    NULLIF(trim(entity ->> 'artwork_key_manual'), ''),
                    NULLIF(trim(entity ->> 'artwork_key_local'), ''),
                    NULLIF(trim(entity ->> 'artwork_key_online'), '')) AS artworkKey
                FROM metadata WHERE entity IS NOT NULL AND (?2 IS NULL OR trim(entity ->> 'id') = ?2)
            )
            SELECT e.trackId, e.createdAt, e.entity, artwork.relativePath AS artworkPath,
                legacy.relativePath AS legacyArtworkPath
            FROM entities e
            LEFT JOIN sync_assets artwork ON artwork.planId = e.planId
                AND artwork.assetId = ('artwork:' || e.artworkKey) AND artwork.kind = 'artwork'
            LEFT JOIN sync_assets legacy ON legacy.planId = e.planId
                AND legacy.assetId = e.artworkKey AND legacy.kind = 'artwork'
            ORDER BY e.syncOrder, e.trackId, e.position
            """, .text(kind.metadataPath), SQLiteValue(id))

        var entities: [String: LibraryEntity] = [:]
        for row in rows {
            try Task.checkCancellation()
            guard let trackID = row["trackId"]?.string, let metadata = row["entity"]?.string.flatMap(jsonObject),
                  let id = nonBlankText(metadata["id"]),
                  let name = nonBlankText(metadata["name"]) ?? nonBlankText(metadata["title"]) else { continue }
            let sortName = nonBlankText(metadata[kind == .artists ? "sort_name" : "normalization_key"])
            let date = nonBlankText(metadata["created_at"]) ?? (kind == .artists ? nil : nonBlankText(row["createdAt"]?.string))
            var entity = entities.removeValue(forKey: id) ?? LibraryEntity(id: id, name: name)
            entity.sortName = entity.sortName ?? sortName
            if let date, entity.dateAdded.map({ date < $0 }) ?? true {
                entity.dateAdded = date
            }
            if entity.artworkURL == nil,
               let path = cachedPath(row["artworkPath"]?.string) ?? cachedPath(row["legacyArtworkPath"]?.string) {
                entity.artworkURL = filesDirectory.appendingPathComponent(path)
            }
            if entity.trackIDs.last != trackID {
                entity.trackIDs.append(trackID)
            }
            entities[id] = entity
        }
        return Array(entities.values)
    }

    @concurrent func libraryTracks(kind: LibraryEntityKind = .artists, entityID: String? = nil,
                                   includeSearchMetadata: Bool = false) async throws -> [LibraryTrack] {
        try database.query("""
            SELECT t.trackId, t.title, t.artists, t.album, t.albumId, t.playCount, t.createdAt, t.discNumber, t.trackNumber, t.rawJson,
                COALESCE(artwork.relativePath, legacy.relativePath) AS artworkPath
            FROM sync_tracks t
            INNER JOIN sync_plans p ON p.planId = t.planId AND p.active = 1
            LEFT JOIN sync_assets artwork ON artwork.planId = t.planId
                AND artwork.assetId = ('artwork:' || t.artworkKey)
            LEFT JOIN sync_assets legacy ON legacy.planId = t.planId AND legacy.assetId = t.artworkKey
            WHERE ?1 IS NULL OR EXISTS (
                SELECT 1 FROM json_each(CASE WHEN json_valid(t.rawJson) THEN t.rawJson END, ?2) entry
                WHERE CASE WHEN entry.type = 'object' THEN trim(entry.value ->> 'id') END = ?1
            )
            """, SQLiteValue(entityID), .text(kind.metadataPath)).compactMap { row in
                try Task.checkCancellation()
                guard let id = row["trackId"]?.string, let title = row["title"]?.string,
                      let artists = row["artists"]?.string else { return nil }
                let metadata = row["rawJson"]?.string.flatMap(jsonObject) ?? [:]
                let album = metadata["album"] as? [String: Any] ?? [:]
                let artistSortNames = (metadata["artists"] as? [[String: Any]] ?? [])
                    .compactMap { nonBlankText($0["sort_name"]) }.joined(separator: ", ")
                let artworkURL = cachedPath(row["artworkPath"]?.string).map { filesDirectory.appendingPathComponent($0) }
                let releaseDate = nonBlankText(metadata["release_date"])
                let originalDate = nonBlankText(metadata["original_date"])
                let albumReleaseDate = nonBlankText(album["release_date"])
                let effectiveReleaseDate = releaseDate ?? originalDate ?? albumReleaseDate
                return LibraryTrack(id: id, title: title, artists: artists, artworkURL: artworkURL,
                                    sortTitle: nonBlankText(metadata["sort_title"]) ?? title,
                                    sortArtists: nonBlankText(artistSortNames) ?? artists,
                                    duration: jsonInt(metadata["duration"]),
                                    album: nonBlankText(album["sort_title"]) ?? row["album"]?.string ?? "",
                                    year: effectiveReleaseDate.map { String($0.prefix(4)) } ?? "",
                                    releaseDate: effectiveReleaseDate ?? "",
                                    originalDate: originalDate ?? releaseDate ?? nonBlankText(album["original_date"]) ?? albumReleaseDate ?? "",
                                    playCount: row["playCount"]?.int ?? 0, discNumber: row["discNumber"]?.int ?? 0,
                                    trackNumber: row["trackNumber"]?.int ?? 0,
                                    albumArtist: nonBlankText(metadata["raw_album_artist_names"]) ?? "",
                                    composer: nonBlankText(metadata["raw_composer_names"]) ?? "",
                                    dateAdded: row["createdAt"]?.string ?? "",
                                    lyricsArtist: Self.lyricsArtist(artists, metadata: metadata),
                                    links: trackLinks(row: row, metadata: metadata),
                                    searchMetadata: includeSearchMetadata ? [row["album"]?.string ?? ""]
                                        + Self.searchGenreNames(metadata) : [])
            }
    }

    private static func searchGenreNames(_ metadata: [String: Any]) -> [String] {
        func names(_ value: Any?) -> [String] {
            switch value {
            case let text as String: [text]
            case let values as [Any]: values.flatMap { names($0) }
            case let object as [String: Any]: ["name", "title", "description"].compactMap { object[$0] as? String }
            default: []
            }
        }
        return ["genres", "genre", "raw_genre_names", "raw_genres", "genre_names"].flatMap { names(metadata[$0]) }
    }

    @concurrent func libraryEntityDetails(kind: LibraryEntityKind, id: String) async throws -> LibraryEntityDetails? {
        guard let entity = try await libraryEntities(kind, id: id).first else { return nil }
        let albums = try await libraryAlbums(entity: (kind, id))
        return try await LibraryEntityDetails.make(entity: entity, albums: albums)
    }

    @concurrent func libraryAlbums(albumID: String? = nil,
                                   entity: (kind: LibraryEntityKind, id: String)? = nil) async throws -> [LibraryAlbum] {
        let rows = try database.query("""
            SELECT t.albumId, t.trackId, t.title, t.artists, t.createdAt, t.discNumber, t.trackNumber, t.rawJson,
                artwork.relativePath AS artworkPath, legacy.relativePath AS legacyArtworkPath
            FROM sync_tracks t
            INNER JOIN sync_plans p ON p.planId = t.planId AND p.active = 1
            LEFT JOIN sync_assets artwork ON artwork.planId = t.planId
                AND artwork.assetId = ('artwork:' || json_extract(t.rawJson, '$.album.artwork_key'))
            LEFT JOIN sync_assets legacy ON legacy.planId = t.planId
                AND legacy.assetId = json_extract(t.rawJson, '$.album.artwork_key')
            WHERE t.albumId <> '' AND (?1 IS NULL OR t.albumId = ?1)
                AND (?2 IS NULL OR t.albumId IN (
                    SELECT member.albumId FROM sync_tracks member
                    INNER JOIN sync_plans active ON active.planId = member.planId AND active.active = 1
                    JOIN json_each(CASE WHEN json_valid(member.rawJson) THEN member.rawJson END, ?3) entry
                    WHERE member.albumId <> ''
                        AND CASE WHEN entry.type = 'object' THEN trim(entry.value ->> 'id') END = ?2
                ))
            ORDER BY t.syncOrder, t.trackId
            """, SQLiteValue(albumID), SQLiteValue(entity?.id), SQLiteValue(entity?.kind.metadataPath))
        var albums: [String: AlbumProjection] = [:]
        for (offset, row) in rows.enumerated() {
            try Task.checkCancellation()
            guard let albumID = row["albumId"]?.string, let trackID = row["trackId"]?.string,
                  let title = row["title"]?.string, let artists = row["artists"]?.string else { continue }
            let metadata = row["rawJson"]?.string.flatMap(jsonObject) ?? [:]
            let disc = row["discNumber"]?.int ?? 0
            let number = row["trackNumber"]?.int ?? 0
            let track = LibraryDetailTrack(id: trackID, title: title, artists: artists, number: number,
                                           duration: max(0, jsonInt(metadata["duration"])),
                                           lyricsArtist: Self.lyricsArtist(artists, metadata: metadata),
                                           links: trackLinks(row: row, metadata: metadata))
            var album = albums.removeValue(forKey: albumID) ?? AlbumProjection()
            album.tracks.append((track, disc > 0 ? disc : .max, number > 0 ? number : .max, offset))

            if let document = metadata["album"] as? [String: Any], let title = nonBlankText(document["title"]) {
                let albumArtists = metadata["album_artists"] as? [[String: Any]] ?? []
                let trackArtists = metadata["artists"] as? [[String: Any]] ?? []
                let dateAdded = nonBlankText(document["created_at"]) ?? nonBlankText(row["createdAt"]?.string)
                album.title = album.title ?? title
                album.artist = album.artist ?? artistNames(albumArtists, key: "name") ?? artistNames(trackArtists, key: "name")
                album.sortTitle = album.sortTitle ?? nonBlankText(document["sort_title"])
                album.sortArtist = album.sortArtist ?? artistNames(albumArtists, key: "sort_name")
                    ?? artistNames(trackArtists, key: "sort_name")
                album.releaseDate = album.releaseDate ?? nonBlankText(document["release_date"])
                album.copyright = album.copyright ?? nonBlankText(document["copyright"])
                if let dateAdded, album.dateAdded.map({ dateAdded < $0 }) ?? true {
                    album.dateAdded = dateAdded
                }
                if album.artworkURL == nil,
                   let path = cachedPath(row["artworkPath"]?.string) ?? cachedPath(row["legacyArtworkPath"]?.string) {
                    album.artworkURL = filesDirectory.appendingPathComponent(path)
                }
            }
            albums[albumID] = album
        }

        return try albums.compactMap { id, album in
            try Task.checkCancellation()
            guard let title = album.title else { return nil }
            let tracks = album.tracks.sorted {
                ($0.disc, $0.number, $0.offset) < ($1.disc, $1.number, $1.offset)
            }.map(\.track)
            let artist = album.artist ?? ""
            let year = album.releaseDate.map { String($0.prefix(4)) } ?? ""
            return LibraryAlbum(id: id, title: title, artist: artist, sortTitle: album.sortTitle ?? title,
                                sortArtist: album.sortArtist ?? artist,
                                year: year.count == 4 ? Int(year) ?? 0 : 0, dateAdded: album.dateAdded ?? "",
                                artworkURL: album.artworkURL, tracks: tracks, copyright: album.copyright)
        }
    }

    @concurrent func libraryPlaylists() async throws -> [LibraryPlaylist] {
        let (playlists, tracks, membershipEdits) = try database.transaction {
            let playlists = try database.query("""
                WITH synced AS (
                SELECT s.playlistId, s.name, s.trackIdsJson, 0 AS syncFailed,
                    COALESCE(json_extract(s.rawJson, '$.playlist.is_smart'), json_extract(s.rawJson, '$.is_smart'), 0) AS isSmart,
                    COALESCE(local.artworkPath, artwork.relativePath) AS artworkPath, legacy.relativePath AS legacyArtworkPath,
                    COALESCE(json_extract(s.rawJson, '$.playlist.description'), json_extract(s.rawJson, '$.description')) AS description
                FROM sync_playlists s
                INNER JOIN sync_plans p ON p.planId = s.planId AND p.active = 1
                LEFT JOIN local_playlists local ON local.playlistId = s.playlistId AND local.artworkMutationId IS NOT NULL
                LEFT JOIN sync_assets artwork ON artwork.planId = s.planId
                    AND artwork.assetId = ('artwork:' || json_extract(s.rawJson, '$.playlist.artwork_key'))
                LEFT JOIN sync_assets legacy ON legacy.planId = s.planId
                    AND legacy.assetId = json_extract(s.rawJson, '$.playlist.artwork_key')
                ), base AS (
                    SELECT * FROM synced
                    UNION ALL
                    SELECT playlistId, name, '[]', syncFailed, 0, artworkPath, NULL, NULL FROM local_playlists
                    WHERE playlistId NOT IN (SELECT playlistId FROM synced)
                    UNION ALL
                    SELECT 'favorites', '', '[]', 0, 0, NULL, NULL, NULL
                    WHERE NOT EXISTS (SELECT 1 FROM synced WHERE playlistId = 'favorites')
                )
                SELECT b.playlistId, COALESCE(rename.name, b.name) AS name, b.trackIdsJson, b.syncFailed, b.isSmart,
                    COALESCE(rename.description, b.description) AS description,
                    CASE WHEN cover.mutationId IS NULL THEN b.artworkPath ELSE cover.artworkPath END AS artworkPath,
                    CASE WHEN cover.mutationId IS NULL THEN b.legacyArtworkPath END AS legacyArtworkPath
                FROM base b
                LEFT JOIN playlist_edits rename ON rename.mutationId = (
                    SELECT mutationId FROM playlist_edits WHERE playlistId = b.playlistId AND operation = 'UPDATE'
                    ORDER BY updatedAt DESC LIMIT 1
                )
                LEFT JOIN playlist_edits cover ON cover.mutationId = (
                    SELECT mutationId FROM playlist_edits WHERE playlistId = b.playlistId
                        AND operation IN ('SET_ARTWORK', 'REMOVE_ARTWORK')
                    ORDER BY updatedAt DESC LIMIT 1
                )
                WHERE NOT EXISTS (SELECT 1 FROM playlist_edits WHERE playlistId = b.playlistId AND operation = 'DELETE')
                ORDER BY COALESCE(rename.name, b.name) COLLATE NOCASE, b.playlistId
                """)
            let tracks = try database.query("""
                SELECT t.trackId, t.title, t.artists, t.albumId, t.rawJson,
                    favorite.trackId IS NOT NULL AS isFavorite,
                    artwork.relativePath AS artworkPath, legacy.relativePath AS legacyArtworkPath
                FROM sync_tracks t
                INNER JOIN sync_plans p ON p.planId = t.planId AND p.active = 1
                LEFT JOIN sync_assets artwork ON artwork.planId = t.planId
                    AND artwork.assetId = ('artwork:' || t.artworkKey)
                LEFT JOIN sync_assets legacy ON legacy.planId = t.planId AND legacy.assetId = t.artworkKey
                LEFT JOIN favorite_tracks favorite ON favorite.trackId = t.trackId
                WHERE isFavorite = 1 OR t.trackId IN (SELECT trackId FROM playlist_edits WHERE isMember = 1) OR t.trackId IN (
                    SELECT member.value
                    FROM sync_playlists s
                    INNER JOIN sync_plans p ON p.planId = s.planId AND p.active = 1
                    JOIN json_each(s.trackIdsJson) member
                    WHERE s.playlistId <> ?
                )
                ORDER BY t.syncOrder, t.trackId
                """, .text(LibraryPlaylist.favoritesID))
            let edits = try database.query("""
                SELECT playlistId, trackId, isMember, operation, previousTrackId, nextTrackId FROM playlist_edits
                WHERE trackId IS NOT NULL AND playlistId <> ? ORDER BY updatedAt, mutationId
                """, .text(LibraryPlaylist.favoritesID))
            return (playlists, tracks, edits)
        }
        let editsByPlaylist = Dictionary(grouping: membershipEdits) { $0["playlistId"]?.string ?? "" }

        func artworkURL(_ row: SQLiteDatabase.Row) -> URL? {
            let path = cachedPath(row["artworkPath"]?.string) ?? cachedPath(row["legacyArtworkPath"]?.string)
            return path.map { filesDirectory.appendingPathComponent($0) }
        }

        var tracksByID: [String: LibraryDetailTrack] = [:]
        var favorites: [LibraryDetailTrack] = []
        for row in tracks {
            try Task.checkCancellation()
            guard let id = row["trackId"]?.string, let title = row["title"]?.string,
                  let artists = row["artists"]?.string else { continue }
            let metadata = row["rawJson"]?.string.flatMap(jsonObject) ?? [:]
            let track = LibraryDetailTrack(id: id, title: title, artists: artists,
                                           duration: max(0, jsonInt(metadata["duration"])),
                                           lyricsArtist: Self.lyricsArtist(artists, metadata: metadata),
                                           artworkURL: artworkURL(row), links: trackLinks(row: row, metadata: metadata))
            tracksByID[id] = track
            if row["isFavorite"]?.int == 1 { favorites.append(track) }
        }

        let favoritesID = LibraryPlaylist.favoritesID
        let favoritesRow = playlists.first { $0["playlistId"]?.string == favoritesID }
        let favoritesPlaylist = LibraryPlaylist(id: favoritesID, name: "", tracks: favorites,
                                                customArtworkURL: favoritesRow.flatMap(artworkURL))
        let synced = try playlists.compactMap { row -> LibraryPlaylist? in
            try Task.checkCancellation()
            guard let id = row["playlistId"]?.string, id != favoritesID else { return nil }
            let json = row["trackIdsJson"]?.string ?? "[]"
            let members = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [Any] ?? []
            var seen: Set<String> = []
            var memberIDs = members.compactMap { $0 as? String }.filter { seen.insert($0).inserted }
            for edit in editsByPlaylist[id] ?? [] {
                try Task.checkCancellation()
                guard let trackID = edit["trackId"]?.string else { continue }
                if edit["operation"]?.string == "MOVE_TRACK" {
                    if seen.contains(trackID) {
                        memberIDs = LibraryPlaylist.moving(trackID, in: memberIDs, previousTrackID: edit["previousTrackId"]?.string,
                                                           nextTrackID: edit["nextTrackId"]?.string)
                    }
                } else if edit["isMember"]?.int == 1 {
                    if seen.insert(trackID).inserted { memberIDs.append(trackID) }
                } else if seen.remove(trackID) != nil {
                    memberIDs.removeAll { $0 == trackID }
                }
            }
            let ordered = memberIDs.compactMap { tracksByID[$0] }
            return LibraryPlaylist(id: id, name: row["name"]?.string ?? "", tracks: ordered,
                                   customArtworkURL: artworkURL(row), isSmart: row["isSmart"]?.int == 1,
                                   syncFailed: row["syncFailed"]?.int == 1,
                                   searchDescription: row["description"]?.string ?? "")
        }
        return [favoritesPlaylist] + synced
    }

    @concurrent func libraryTrackInfo(trackID: String) async throws -> LibraryTrackInfo? {
        let rows = try database.query("""
            SELECT t.title, t.artists, t.album, t.discNumber, t.trackNumber, t.playCount, t.rawJson,
                COALESCE(artwork.relativePath, legacy.relativePath) AS artworkPath
            FROM sync_tracks t
            INNER JOIN sync_plans p ON p.planId = t.planId AND p.active = 1
            LEFT JOIN sync_assets artwork ON artwork.planId = t.planId
                AND artwork.assetId = ('artwork:' || t.artworkKey)
            LEFT JOIN sync_assets legacy ON legacy.planId = t.planId AND legacy.assetId = t.artworkKey
            WHERE t.trackId = ? LIMIT 1
            """, .text(trackID))
        guard let row = rows.first, let title = row["title"]?.string else { return nil }
        let metadata = row["rawJson"]?.string.flatMap(jsonObject) ?? [:]
        func text(_ key: String) -> String? { nonBlankText(metadata[key]) }
        func number(_ key: String) -> Int { jsonInt(metadata[key]) }
        let releaseDate = text("release_date")
        let year = releaseDate.flatMap { Int($0.prefix(4)) } ?? 0
        let duration = number("duration")
        let disc = row["discNumber"]?.int ?? 0
        let track = row["trackNumber"]?.int ?? 0
        let playCount = row["playCount"]?.int ?? 0
        let bitrate = number("bitrate")
        let sampleRate = number("sample_rate")
        let bitDepth = number("bit_depth")
        let tempo = number("bpm")
        let fields: [(LocalizedStringResource, LibraryTrackInfo.Value?)] = [
            ("track_info_artist", (text("raw_artist_names") ?? nonBlankText(row["artists"]?.string)).map(LibraryTrackInfo.Value.text)),
            ("track_info_genre", text("raw_genre_names").map(LibraryTrackInfo.Value.text)),
            ("track_info_year", year > 0 ? .text(String(year)) : nil),
            ("track_info_composer", text("raw_composer_names").map(LibraryTrackInfo.Value.text)),
            ("track_info_disc", disc > 0 ? .position(disc, total: number("total_discs")) : nil),
            ("track_info_track", track > 0 ? .position(track, total: number("total_tracks")) : nil),
            ("track_info_play_count", playCount > 0 ? .number(playCount) : nil),
            ("track_info_label", text("label").map(LibraryTrackInfo.Value.text)),
            ("sort_release_date", releaseDate.map(LibraryTrackInfo.Value.text)),
            ("sort_original_date", text("original_date").map(LibraryTrackInfo.Value.text)),
            ("track_info_copyright", text("copyright").map(LibraryTrackInfo.Value.text)),
            ("track_info_isrc", text("isrc").map(LibraryTrackInfo.Value.text)),
            ("track_info_duration", duration > 0 ? .duration(duration) : nil),
            ("track_info_format", text("format").map { .text($0.uppercased()) }),
            ("track_info_bitrate", bitrate > 0 ? .bitrate(bitrate) : nil),
            ("track_info_sample_rate", sampleRate > 0 ? .sampleRate(sampleRate) : nil),
            ("track_info_bit_depth", bitDepth > 0 ? .bitDepth(bitDepth) : nil),
            ("track_info_codec", text("codec").map { .text($0.uppercased()) }),
            ("track_info_bpm", tempo > 0 ? .tempo(tempo) : nil),
            ("track_info_file_size", number("file_size") > 0 ? .bytes(number("file_size")) : nil),
        ]
        let artworkURL = cachedPath(row["artworkPath"]?.string).map { filesDirectory.appendingPathComponent($0) }
        let artist = text("raw_album_artist_names") ?? nonBlankText(row["artists"]?.string)
        let subtitle = [artist, nonBlankText(row["album"]?.string)].compactMap { $0 }.joined(separator: " · ")
        return LibraryTrackInfo(title: title, subtitle: subtitle, artworkURL: artworkURL,
                                quality: PlaybackItem.AudioQuality(document: metadata)?.tier,
                                fields: fields.compactMap { label, value in
            value.map { LibraryTrackInfo.Field(label: label, value: $0) }
        })
    }

    /// Track IDs in the active library snapshot.
    func activeTrackCount() throws -> Int {
        try database.query("""
            SELECT COUNT(*) AS count FROM sync_tracks t INNER JOIN sync_plans p ON p.planId = t.planId WHERE p.active = 1
            """).first?["count"]?.int ?? 0
    }

    /// Analysis coverage of the active snapshot. The snapshot's `library_analysis_enabled` flag is
    /// the source of truth; existing analysis documents never enable it by themselves.
    func libraryAnalysis() throws -> LibraryAnalysisProgress {
        let enabled = try database.query("""
            SELECT COALESCE(json_extract(manifestJson, '$.library_analysis_enabled'), 0) AS enabled
            FROM sync_plans WHERE active = 1 LIMIT 1
            """).first?["enabled"]?.int == 1
        let counts = try database.query("""
            SELECT COUNT(*) AS total, COUNT(d.documentKey) AS analyzed
            FROM sync_tracks t
            INNER JOIN sync_plans p ON p.planId = t.planId AND p.active = 1
            LEFT JOIN sync_documents d ON d.planId = t.planId AND d.kind = 'analysis' AND d.documentKey = t.trackId
            """).first
        return LibraryAnalysisProgress(isEnabled: enabled, analyzedTracks: counts?["analyzed"]?.int ?? 0,
                                       totalTracks: counts?["total"]?.int ?? 0)
    }

    /// Removes the mirror and its files, as when the user unpairs.
    func clearAll() throws {
        let owned = try database.transaction {
            let owned = try database.query("""
                SELECT relativePath FROM sync_assets WHERE relativePath IS NOT NULL
                UNION ALL SELECT artworkPath FROM local_playlists WHERE artworkPath IS NOT NULL
                UNION ALL SELECT artworkPath FROM playlist_edits WHERE artworkPath IS NOT NULL
                """)
                .compactMap { $0["relativePath"]?.string }
            for table in ["sync_assets", "sync_tracks", "sync_playlists", "sync_documents", "sync_plans", "listening_sessions",
                          "playback_attempts", "daily_track_listening_stats", "daily_playback_attempt_stats", "provider_lyrics",
                          "local_playlists", "playlist_edits"] {
                try database.execute("DELETE FROM \(table)")
            }
            return owned
        }
        owned.forEach(removeFile)
    }

    /// Bytes the device can still allocate for downloads, counting purgeable space iOS can reclaim.
    func availableBytes() -> Int64 {
        let values = try? filesDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage ?? 0
    }

    // MARK: Private

    private struct CommittedAsset {
        var sha256: String
        var size: Int64
        var relativePath: String
    }

    private func committedAssets() throws -> [CommittedAsset] {
        try database.query("SELECT sha256, size, relativePath FROM sync_assets WHERE relativePath IS NOT NULL").compactMap { row in
            guard let sha = row["sha256"]?.string, let size = row["size"]?.int64,
                  let path = cachedPath(row["relativePath"]?.string) else { return nil }
            return CommittedAsset(sha256: sha, size: size, relativePath: path)
        }
    }

    /// A relative asset path that stays inside the files directory and still exists.
    func cachedPath(_ relativePath: String?) -> String? {
        guard let relativePath, !relativePath.hasPrefix("/"), !relativePath.split(separator: "/").contains("..") else { return nil }
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: filesDirectory.appendingPathComponent(relativePath).path,
                                                    isDirectory: &isDirectory)
        return exists && !isDirectory.boolValue ? relativePath : nil
    }

    private func paths(_ sql: String, _ planID: String) throws -> [String] {
        try database.query(sql, .text(planID)).compactMap { $0["relativePath"]?.string }
    }

    func removeFile(_ relativePath: String) {
        guard !relativePath.hasPrefix("/"), !relativePath.split(separator: "/").contains("..") else { return }
        try? FileManager.default.removeItem(at: filesDirectory.appendingPathComponent(relativePath))
    }

    private func endReason(_ value: String?) -> PlaybackEndReason? {
        switch value {
        case "completed": .completed
        case "skipped": .skipped
        case "stopped": .stopped
        default: nil
        }
    }

    private func migrate() throws {
        guard database.userVersion < Self.schemaVersion else { return }
        try database.transaction {
            guard database.userVersion < Self.schemaVersion else { return }
            try database.execute("""
                CREATE TABLE IF NOT EXISTS sync_plans(planId TEXT NOT NULL PRIMARY KEY, desktopId TEXT NOT NULL,
                    manifestJson TEXT NOT NULL, state TEXT NOT NULL, active INTEGER NOT NULL)
                """)
            try database.execute("""
                CREATE TABLE IF NOT EXISTS sync_assets(planId TEXT NOT NULL, assetId TEXT NOT NULL, kind TEXT NOT NULL,
                    sha256 TEXT NOT NULL, size INTEGER NOT NULL, relativePath TEXT, PRIMARY KEY(planId, assetId))
                """)
            try database.execute("""
                CREATE TABLE IF NOT EXISTS sync_tracks(planId TEXT NOT NULL, trackId TEXT NOT NULL, title TEXT NOT NULL,
                    artists TEXT NOT NULL, album TEXT NOT NULL, albumId TEXT NOT NULL, artworkKey TEXT,
                    playCount INTEGER NOT NULL DEFAULT 0, createdAt TEXT NOT NULL, discNumber INTEGER NOT NULL,
                    trackNumber INTEGER NOT NULL, syncOrder INTEGER NOT NULL, rawJson TEXT NOT NULL,
                    PRIMARY KEY(planId, trackId))
                """)
            try database.execute("""
                CREATE TABLE IF NOT EXISTS sync_playlists(planId TEXT NOT NULL, playlistId TEXT NOT NULL, name TEXT NOT NULL,
                    trackIdsJson TEXT NOT NULL, rawJson TEXT NOT NULL, PRIMARY KEY(planId, playlistId))
                """)
            try database.execute("""
                CREATE TABLE IF NOT EXISTS sync_documents(planId TEXT NOT NULL, kind TEXT NOT NULL, documentKey TEXT NOT NULL,
                    rawJson TEXT NOT NULL, PRIMARY KEY(planId, kind, documentKey))
                """)
            try database.execute("""
                CREATE TABLE IF NOT EXISTS listening_sessions(id TEXT NOT NULL PRIMARY KEY, sourceDeviceId TEXT NOT NULL,
                    trackId TEXT NOT NULL, startedAt INTEGER NOT NULL, endedAt INTEGER NOT NULL,
                    listenedSeconds INTEGER NOT NULL, qualifiedPlay INTEGER NOT NULL)
                """)
            try database.execute("""
                CREATE TABLE IF NOT EXISTS playback_attempts(id TEXT NOT NULL PRIMARY KEY, sourceDeviceId TEXT NOT NULL,
                    trackId TEXT NOT NULL, startedAt INTEGER NOT NULL, endedAt INTEGER NOT NULL,
                    startPositionMs INTEGER NOT NULL, listenedSeconds INTEGER NOT NULL, endReason TEXT)
                """)
            try database.execute("""
                CREATE TABLE IF NOT EXISTS daily_track_listening_stats(sourceDeviceId TEXT NOT NULL, localDate TEXT NOT NULL,
                    trackId TEXT NOT NULL, listenedSeconds INTEGER NOT NULL, playCount INTEGER NOT NULL,
                    PRIMARY KEY(sourceDeviceId, localDate, trackId))
                """)
            try database.execute("""
                CREATE TABLE IF NOT EXISTS daily_playback_attempt_stats(sourceDeviceId TEXT NOT NULL, localDate TEXT NOT NULL,
                    attempts INTEGER NOT NULL, completed INTEGER NOT NULL, skipped INTEGER NOT NULL, stopped INTEGER NOT NULL,
                    listenedSeconds INTEGER NOT NULL, PRIMARY KEY(sourceDeviceId, localDate))
                """)
            try database.execute("""
                CREATE TABLE IF NOT EXISTS provider_lyrics(trackId TEXT NOT NULL PRIMARY KEY, content TEXT NOT NULL,
                    source TEXT NOT NULL, format TEXT, credit TEXT)
                """)
            try database.execute("""
                CREATE TABLE IF NOT EXISTS playlist_additions(playlistId TEXT NOT NULL, trackId TEXT NOT NULL,
                    mutationId TEXT NOT NULL UNIQUE, updatedAt INTEGER NOT NULL, acknowledged INTEGER NOT NULL DEFAULT 0,
                    PRIMARY KEY(playlistId, trackId))
                """)
            try database.execute("""
                CREATE TABLE IF NOT EXISTS local_playlists(playlistId TEXT NOT NULL PRIMARY KEY, name TEXT NOT NULL,
                    createMutationId TEXT UNIQUE, updatedAt INTEGER NOT NULL, syncFailed INTEGER NOT NULL DEFAULT 0,
                    artworkMutationId TEXT UNIQUE, artworkPath TEXT, artworkHash TEXT, artworkSize INTEGER)
                """)
            try database.execute("""
                CREATE TABLE IF NOT EXISTS playlist_edits(mutationId TEXT NOT NULL PRIMARY KEY, playlistId TEXT NOT NULL,
                    operation TEXT NOT NULL, updatedAt INTEGER NOT NULL, name TEXT, description TEXT,
                    artworkPath TEXT, artworkHash TEXT, artworkSize INTEGER, acknowledged INTEGER NOT NULL DEFAULT 0)
                """)
            try database.execute("""
                CREATE INDEX IF NOT EXISTS playlist_edits_order ON playlist_edits(playlistId, updatedAt)
                """)
            // Each step tolerates objects left by an earlier run, so any older version upgrades in place.
            let editColumns = Set(try database.query("PRAGMA table_info(playlist_edits)").compactMap { $0["name"]?.string })
            if !editColumns.contains("trackId") {
                try database.execute("ALTER TABLE playlist_edits ADD COLUMN trackId TEXT")
            }
            if !editColumns.contains("isMember") {
                try database.execute("ALTER TABLE playlist_edits ADD COLUMN isMember INTEGER")
            }
            // Version 7: `MOVE_TRACK` edits name the neighbors around the dropped track.
            for column in ["previousTrackId", "nextTrackId"] where !editColumns.contains(column) {
                try database.execute("ALTER TABLE playlist_edits ADD COLUMN \(column) TEXT")
            }
            try database.execute("""
                INSERT OR IGNORE INTO playlist_edits(mutationId, playlistId, trackId, operation, updatedAt, acknowledged, isMember)
                SELECT mutationId, playlistId, trackId,
                    CASE WHEN playlistId = 'favorites' THEN 'SET_FAVORITE' ELSE 'ADD_TRACK' END,
                    updatedAt, acknowledged, 1
                FROM playlist_additions
                """)
            try database.execute("DROP TABLE playlist_additions")
            try database.execute("""
                CREATE INDEX IF NOT EXISTS playlist_edits_membership ON playlist_edits(playlistId, trackId, updatedAt)
                WHERE trackId IS NOT NULL
                """)
            try database.execute("DROP VIEW IF EXISTS favorite_tracks")
            try database.execute("""
                CREATE VIEW favorite_tracks AS
                SELECT t.trackId FROM sync_tracks t JOIN sync_plans p ON p.planId = t.planId AND p.active = 1
                WHERE COALESCE(
                    (SELECT isMember FROM playlist_edits WHERE playlistId = 'favorites' AND trackId = t.trackId
                     ORDER BY updatedAt DESC LIMIT 1),
                    json_extract(t.rawJson, '$.is_favorite'), 0
                ) = 1
                """)
            try database.setUserVersion(Self.schemaVersion)
        }
    }
}

private struct AlbumProjection {
    var title: String?
    var artist: String?
    var sortTitle: String?
    var sortArtist: String?
    var releaseDate: String?
    var dateAdded: String?
    var artworkURL: URL?
    var copyright: String?
    var tracks: [(track: LibraryDetailTrack, disc: Int, number: Int, offset: Int)] = []
}

private func trackLinks(row: SQLiteDatabase.Row, metadata: [String: Any]) -> LibraryTrackLinks {
    let album = metadata["album"] as? [String: Any]
    let albumID = nonBlankText(album?["title"]).flatMap { _ in nonBlankText(row["albumId"]?.string) }
    var seen: Set<String> = []
    let artists = (metadata["artists"] as? [Any] ?? []).compactMap { value -> LibraryTrackArtist? in
        guard let artist = value as? [String: Any], let id = nonBlankText(artist["id"]),
              let name = nonBlankText(artist["name"]), seen.insert(id).inserted else { return nil }
        return LibraryTrackArtist(id: id, name: name)
    }
    return LibraryTrackLinks(albumID: albumID, artists: artists)
}

private func artistNames(_ artists: [[String: Any]], key: String) -> String? {
    nonBlankText(artists.compactMap { nonBlankText($0[key]) }.joined(separator: ", "))
}

struct LibraryAnalysisProgress: Equatable {
    var isEnabled = false
    var analyzedTracks = 0
    var totalTracks = 0

    /// Whole percent analyzed, rounded down like Android.
    var percent: Int { totalTracks == 0 ? 0 : analyzedTracks * 100 / totalTracks }
}

enum LibraryStoreError: Error {
    case invalidAsset
    case missingAssets
    case playlistUnavailable
    case invalidPlaylistName
}

/// The catalog columns read from a desktop track document; the full document is kept as JSON.
struct TrackRow {
    var id: String
    var title: String
    var artists: String
    var album: String
    var albumID: String
    var artworkKey: String?
    var playCount: Int
    var createdAt: String
    var discNumber: Int
    var trackNumber: Int
    var syncOrder: Int
    var rawJSON: String

    init?(json: String, syncOrder: Int) {
        guard let object = jsonObject(json), let id = object["id"] as? String else { return nil }
        let album = object["album"] as? [String: Any]
        let title = object["title"] as? String ?? ""
        let artists = (object["artists"] as? [Any] ?? []).compactMap { ($0 as? [String: Any])?["name"] as? String }
            .joined(separator: ", ")
        self.id = id
        self.title = title.trimmingCharacters(in: .whitespaces).isEmpty ? "Unknown song" : title
        self.artists = artists.trimmingCharacters(in: .whitespaces).isEmpty ? "Unknown artist" : artists
        self.album = album?["title"] as? String ?? ""
        albumID = album?["id"] as? String ?? ""
        artworkKey = object["artwork_key"] as? String
        playCount = jsonInt(object["play_count"])
        createdAt = object["created_at"] as? String ?? object["mtime"] as? String ?? ""
        discNumber = jsonInt(object["disc_number"])
        trackNumber = jsonInt(object["track_number"])
        self.syncOrder = syncOrder
        rawJSON = json
    }
}

struct PlaylistRow {
    var id: String
    var name: String
    var trackIDsJSON: String
    var rawJSON: String

    init?(json: String) {
        guard let object = jsonObject(json), let playlist = object["playlist"] as? [String: Any],
              let id = playlist["id"] as? String else { return nil }
        self.id = id
        name = playlist["name"] as? String ?? ""
        let trackIDs = object["track_ids"] as? [Any] ?? []
        trackIDsJSON = (try? JSONSerialization.data(withJSONObject: trackIDs)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        rawJSON = json
    }
}

func jsonObject(_ json: String) -> [String: Any]? {
    (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
}

func nonBlankText(_ value: Any?) -> String? {
    guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
    return text
}

/// Desktop numbers may arrive as JSON numbers or numeric strings; anything else counts as zero.
private func jsonInt(_ value: Any?) -> Int {
    switch value {
    case let number as NSNumber: number.intValue
    case let text as String: Int(text) ?? 0
    default: 0
    }
}
