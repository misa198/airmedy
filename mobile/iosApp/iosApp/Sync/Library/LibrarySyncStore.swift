import Foundation
import SharedLogic

/// The iOS library mirror: staged and active sync plans, their downloaded assets and catalog
/// documents, plus listening history exchanged during reconciliation.
///
/// It implements the shared store ports; the transfer state machine stays in
/// `LibrarySyncCoordinator`. A plan is staged beside the active one and replaces it only after
/// every asset is committed, so an interrupted transfer keeps the previous library playable.
/// iOS does not author playlist edits yet, so it has no pending mutations to upload.
final class IOSLibrarySyncStore: NSObject, SharedLogic.LibrarySyncStore, PlaylistMutationStore,
    PlaylistArtworkStagingStore, ListeningSyncStore, @unchecked Sendable {
    let filesDirectory: URL
    let database: SQLiteDatabase

    /// 2 adds `provider_lyrics`, lyrics chosen on this device from plugin providers.
    static let schemaVersion = 2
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
        try database.transaction {
            let missing = try database.query("SELECT COUNT(*) AS count FROM sync_assets WHERE planId = ? AND relativePath IS NULL",
                                             .text(planId)).first?["count"]?.int ?? 0
            guard missing == 0 else { throw LibraryStoreError.missingAssets }
            try database.execute("UPDATE sync_plans SET active = 0 WHERE active = 1")
            try database.execute("UPDATE sync_plans SET active = 1, state = 'active' WHERE planId = ?", .text(planId))
            return try database.query("SELECT assetId FROM sync_assets WHERE planId = ? ORDER BY assetId", .text(planId))
                .compactMap { $0["assetId"]?.string }
        }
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

    // MARK: Playlist reconciliation

    func pendingPlaylistMutations() async throws -> [PlaylistMutation] { [] }

    func acknowledgePlaylistMutations(results: [PlaylistMutationResult]) async throws {}

    func stagedPlaylistArtwork(sha256: String) async throws -> StagedPlaylistArtwork? { nil }

    // MARK: ListeningSyncStore

    func listeningSnapshot(reconciliationId: String, sinceMs: Int64) async throws -> ListeningSyncSnapshot {
        let sessions = try database.query("SELECT * FROM listening_sessions WHERE endedAt >= ?", .integer(sinceMs)).compactMap { row -> ListeningSession? in
            guard let id = row["id"]?.string, let source = row["sourceDeviceId"]?.string, let track = row["trackId"]?.string else { return nil }
            return ListeningSession(id: id, sourceDeviceId: source, trackId: track, startedAt: row["startedAt"]?.int64 ?? 0,
                                    endedAt: row["endedAt"]?.int64 ?? 0, listenedSeconds: Int32(row["listenedSeconds"]?.int ?? 0),
                                    qualifiedPlay: row["qualifiedPlay"]?.int == 1)
        }
        let attempts = try database.query("SELECT * FROM playback_attempts WHERE endedAt >= ? AND endReason IS NOT NULL",
                                          .integer(sinceMs)).compactMap { row -> PlaybackAttempt? in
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

    func recentlyAddedTracks() throws -> [RecentlyAddedTrack] {
        try database.query("""
            SELECT t.trackId, t.title, t.artists,
                COALESCE(artwork.relativePath, legacy.relativePath) AS artworkPath
            FROM sync_tracks t
            INNER JOIN sync_plans p ON p.planId = t.planId AND p.active = 1
            LEFT JOIN sync_assets artwork ON artwork.planId = t.planId
                AND artwork.assetId = ('artwork:' || t.artworkKey)
            LEFT JOIN sync_assets legacy ON legacy.planId = t.planId AND legacy.assetId = t.artworkKey
            ORDER BY t.createdAt DESC, COALESCE(json_extract(t.rawJson, '$.sort_title'), '') COLLATE NOCASE, t.trackId
            LIMIT 50
            """).compactMap { row in
                guard let id = row["trackId"]?.string, let title = row["title"]?.string,
                      let artists = row["artists"]?.string else { return nil }
                let artworkURL = cachedPath(row["artworkPath"]?.string).map { filesDirectory.appendingPathComponent($0) }
                return RecentlyAddedTrack(id: id, title: title, artists: artists, artworkURL: artworkURL)
            }
    }

    @concurrent func libraryTracks() async throws -> [LibraryTrack] {
        try database.query("""
            SELECT t.trackId, t.title, t.artists, t.album, t.playCount, t.createdAt, t.discNumber, t.trackNumber, t.rawJson,
                COALESCE(artwork.relativePath, legacy.relativePath) AS artworkPath
            FROM sync_tracks t
            INNER JOIN sync_plans p ON p.planId = t.planId AND p.active = 1
            LEFT JOIN sync_assets artwork ON artwork.planId = t.planId
                AND artwork.assetId = ('artwork:' || t.artworkKey)
            LEFT JOIN sync_assets legacy ON legacy.planId = t.planId AND legacy.assetId = t.artworkKey
            """).compactMap { row in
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
                                    dateAdded: row["createdAt"]?.string ?? "")
            }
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
            let owned = try database.query("SELECT relativePath FROM sync_assets WHERE relativePath IS NOT NULL")
                .compactMap { $0["relativePath"]?.string }
            for table in ["sync_assets", "sync_tracks", "sync_playlists", "sync_documents", "sync_plans", "listening_sessions",
                          "playback_attempts", "daily_track_listening_stats", "daily_playback_attempt_stats", "provider_lyrics"] {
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

    private func removeFile(_ relativePath: String) {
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
            // Every statement above is idempotent, so a version 1 mirror only gains this table.
            try database.execute("""
                CREATE TABLE IF NOT EXISTS provider_lyrics(trackId TEXT NOT NULL PRIMARY KEY, content TEXT NOT NULL,
                    source TEXT NOT NULL, format TEXT, credit TEXT)
                """)
            try database.setUserVersion(Self.schemaVersion)
        }
    }
}

struct RecentlyAddedTrack: Identifiable, Sendable {
    let id: String
    let title: String
    let artists: String
    let artworkURL: URL?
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

private func jsonObject(_ json: String) -> [String: Any]? {
    (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
}

private func nonBlankText(_ value: Any?) -> String? {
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
