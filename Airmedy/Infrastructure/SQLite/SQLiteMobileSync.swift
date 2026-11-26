import Foundation

/// Desktop `pairing_repository.go`, `mobile_library_sync_repository.go`, the playlist and
/// favorite mutation repositories and listening import/export. Manifest documents are
/// built with SQLite JSON functions so the storage-to-wire mapping stays in this adapter.
extension SQLiteStore: PairingRepository {
    func pairingIdentity() throws -> PairingIdentity? {
        try database().rows("SELECT device_id, public_key FROM pairing_identity WHERE id=1").first.map {
            PairingIdentity(deviceID: $0["device_id"]!.string, publicKey: $0["public_key"]!.data)
        }
    }

    func savePairingIdentity(_ identity: PairingIdentity) throws {
        let db = try database()
        try db.transaction {
            try db.run("INSERT INTO pairing_identity (id, device_id, public_key, created_at) VALUES (1,?,?,?)",
                       values: [.text(identity.deviceID), .blob(identity.publicKey), .text(Self.timestamp())])
            // Earlier desktop listening adopts the paired identity, as desktop `sourceID` does once.
            for table in ["listening_sessions", "playback_attempts", "daily_track_listening_stats", "daily_playback_attempt_stats"] {
                try db.run("UPDATE \(table) SET source_device_id=? WHERE source_device_id='desktop'",
                           values: [.text(identity.deviceID)])
            }
        }
    }

    func replaceUnpairedPublicKey(_ key: Data, previous: PairingIdentity) throws {
        let rows = try database().rows("""
            UPDATE pairing_identity SET public_key=? WHERE id=1 AND device_id=? AND public_key=?
            AND NOT EXISTS (SELECT 1 FROM paired_mobile_devices) RETURNING id
            """, values: [.blob(key), .text(previous.deviceID), .blob(previous.publicKey)])
        guard !rows.isEmpty else { throw PairingError.keyMismatch }
    }

    func trustedDevices() throws -> [TrustedMobileDevice] {
        try database().rows("SELECT * FROM paired_mobile_devices ORDER BY paired_at, device_id").map(Self.deviceRow)
    }

    func trustedDevice(id: String) throws -> TrustedMobileDevice? {
        try database().rows("SELECT * FROM paired_mobile_devices WHERE device_id=?", values: [.text(id)]).first.map(Self.deviceRow)
    }

    func saveTrustedDevice(_ device: TrustedMobileDevice) throws {
        try database().run("""
            INSERT INTO paired_mobile_devices (device_id, public_key, display_name, platform, paired_at, last_seen_at)
            VALUES (?,?,?,?,?,?) ON CONFLICT(device_id) DO UPDATE SET public_key=excluded.public_key,
            display_name=excluded.display_name, platform=excluded.platform, paired_at=excluded.paired_at,
            last_seen_at=excluded.last_seen_at
            """, values: [.text(device.deviceID), .blob(device.publicKey), .text(device.displayName), .text(device.platform),
                          .text(Self.timestamp(device.pairedAt)), .text(Self.timestamp(device.lastSeenAt))])
    }

    func touchTrustedDevice(id: String, at date: Date) throws {
        try database().run("UPDATE paired_mobile_devices SET last_seen_at=? WHERE device_id=?",
                           values: [.text(Self.timestamp(date)), .text(id)])
    }

    func deleteTrustedDevice(id: String) throws {
        try database().run("DELETE FROM paired_mobile_devices WHERE device_id=?", values: [.text(id)])
    }

    func pairingPort() throws -> Int {
        Int(try database().rows("SELECT pairing_mqtt_port FROM app_settings WHERE id=1").first?["pairing_mqtt_port"]?.integer ?? 0)
    }

    func savePairingPort(_ port: Int) throws {
        try database().run("UPDATE app_settings SET pairing_mqtt_port=? WHERE id=1", values: [.integer(Int64(port))])
    }

    private static func deviceRow(_ row: [String: SQLiteValue]) -> TrustedMobileDevice {
        TrustedMobileDevice(deviceID: row["device_id"]!.string, publicKey: row["public_key"]!.data,
                            displayName: row["display_name"]!.string, platform: row["platform"]!.string,
                            pairedAt: date(row["paired_at"]) ?? .distantPast, lastSeenAt: date(row["last_seen_at"]) ?? .distantPast)
    }

    static func date(_ value: SQLiteValue?) -> Date? {
        guard case .text(let text)? = value else { return nil }
        return (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text)) ?? (try? timestampFormat.parse(text))
    }

    static func millis(_ value: SQLiteValue?) -> Int64 {
        Int64(((date(value) ?? .distantPast).timeIntervalSince1970 * 1000).rounded())
    }
}

extension SQLiteStore: MobileSyncRepository {
    // MARK: Plans

    func latestSyncPlan(deviceID: String) throws -> MobileSyncPlan? {
        guard let row = try database().rows("""
            SELECT p.*, (SELECT updated_at FROM mobile_library_sync_plans c WHERE c.device_id=p.device_id
                         AND c.status='complete' ORDER BY c.updated_at DESC LIMIT 1) AS last_completed_at
            FROM mobile_library_sync_plans p WHERE p.device_id=? ORDER BY p.updated_at DESC, p.rowid DESC LIMIT 1
            """, values: [.text(deviceID)]).first else { return nil }
        let scope = SyncJSONObject(Data(row["scope_json"]!.string.utf8))
        let kind = scope?.string("kind").flatMap(MobileSyncScope.Kind.init(rawValue:)) ?? .all
        return MobileSyncPlan(id: row["id"]!.string, deviceID: deviceID,
                              scope: MobileSyncScope(kind: kind, selectedIDs: scope?.strings("selected_ids") ?? []),
                              manifestHash: row["manifest_hash"]!.string,
                              status: MobileSyncPlan.Status(rawValue: row["status"]!.string) ?? .superseded,
                              completed: Int(row["completed"]!.integer), total: Int(row["total"]!.integer),
                              createdAt: Self.date(row["created_at"]) ?? .distantPast,
                              updatedAt: Self.date(row["updated_at"]) ?? .distantPast,
                              lastCompletedAt: Self.date(row["last_completed_at"]))
    }

    func saveSyncPlan(_ plan: MobileSyncPlan) throws {
        try database().run("""
            INSERT INTO mobile_library_sync_plans (id,device_id,scope_json,manifest_hash,status,completed,total,created_at,updated_at)
            VALUES (?,?,?,?,?,?,?,?,?)
            """, values: [.text(plan.id), .text(plan.deviceID), .text(MobileSyncProtocol.scopeJSON(plan.scope).encoded),
                          .text(plan.manifestHash), .text(plan.status.rawValue), .integer(Int64(plan.completed)),
                          .integer(Int64(plan.total)), .text(Self.timestamp(plan.createdAt)), .text(Self.timestamp(plan.updatedAt))])
    }

    func supersedeSyncPlans(deviceID: String, at date: Date) throws {
        try database().run("UPDATE mobile_library_sync_plans SET status='superseded', updated_at=? WHERE device_id=? AND status='active'",
                           values: [.text(Self.timestamp(date)), .text(deviceID)])
    }

    func supersedeAllSyncPlans(at date: Date) throws {
        try database().run("UPDATE mobile_library_sync_plans SET status='superseded', updated_at=? WHERE status='active'",
                           values: [.text(Self.timestamp(date))])
    }

    func recordSyncReceipt(planID: String, assetID: String, at date: Date) throws -> Int {
        let db = try database()
        var completed = 0
        try db.transaction {
            try db.run("INSERT OR IGNORE INTO mobile_library_sync_receipts (plan_id,asset_id,received_at) VALUES (?,?,?)",
                       values: [.text(planID), .text(assetID), .text(Self.timestamp(date))])
            completed = try db.rows("SELECT count(*) AS n FROM mobile_library_sync_receipts WHERE plan_id=?",
                                    values: [.text(planID)]).first.map { Int($0["n"]!.integer) } ?? 0
            try db.run("UPDATE mobile_library_sync_plans SET completed=?, updated_at=? WHERE id=?",
                       values: [.integer(Int64(completed)), .text(Self.timestamp(date)), .text(planID)])
        }
        return completed
    }

    func completeSyncPlan(id: String, at date: Date) throws {
        try database().run("UPDATE mobile_library_sync_plans SET status='complete', completed=total, updated_at=? WHERE id=?",
                           values: [.text(Self.timestamp(date)), .text(id)])
    }

    // MARK: Snapshot documents

    func syncTrackDocuments(scope: MobileSyncScope) throws -> [MobileSyncTrackDocument] {
        let db = try database()
        let selected = SQLiteValue.text(MobileSyncProtocol.scopeJSON(scope).encoded)
        let ids: [String]
        switch scope.kind {
        case .all:
            ids = try db.rows("SELECT id FROM tracks ORDER BY sort_title COLLATE NOCASE, id").map { $0["id"]!.string }
        case .artists:
            ids = try db.rows("""
                SELECT id FROM tracks WHERE id IN (
                    SELECT track_id FROM track_artists WHERE artist_id IN (SELECT value FROM json_each(?1, '$.selected_ids'))
                    UNION SELECT track_id FROM track_album_artists WHERE artist_id IN (SELECT value FROM json_each(?1, '$.selected_ids')))
                ORDER BY sort_title COLLATE NOCASE, id
                """, values: [selected]).map { $0["id"]!.string }
        case .albums:
            ids = try db.rows("""
                SELECT id FROM tracks WHERE album_id IN (SELECT value FROM json_each(?, '$.selected_ids'))
                ORDER BY album_id, disc_number, track_number, sort_title COLLATE NOCASE, id
                """, values: [selected]).map { $0["id"]!.string }
        case .genres:
            ids = try db.rows("""
                SELECT id FROM tracks WHERE id IN (SELECT track_id FROM track_genres
                    WHERE genre_id IN (SELECT value FROM json_each(?, '$.selected_ids')))
                ORDER BY sort_title COLLATE NOCASE, id
                """, values: [selected]).map { $0["id"]!.string }
        case .playlists:
            var seen = Set<String>()
            ids = try db.rows("""
                SELECT pt.track_id FROM json_each(?, '$.selected_ids') j JOIN playlist_tracks pt ON pt.playlist_id=j.value
                ORDER BY j.key, pt.position, pt.track_id
                """, values: [selected]).map { $0["track_id"]!.string }.filter { seen.insert($0).inserted }
        }
        var documents: [MobileSyncTrackDocument] = []
        documents.reserveCapacity(ids.count)
        for start in stride(from: 0, to: ids.count, by: 500) {
            try Task.checkCancellation()
            let batch = String(decoding: try JSONEncoder().encode(Array(ids[start..<min(start + 500, ids.count)])), as: UTF8.self)
            documents += try db.rows(Self.trackDocumentSQL, values: [.text(batch)]).map(Self.trackDocument)
        }
        return documents
    }

    private static let artistJSON = """
        json_object('id',a.id,'name',a.name,'sort_name',a.sort_name,'normalization_key',a.normalization_key,
            'artwork_key_manual',a.artwork_key_manual,'artwork_key_local',a.artwork_key_local,
            'artwork_key_online',a.artwork_key_online,
            'artwork_key',COALESCE(NULLIF(a.artwork_key_manual,''),NULLIF(a.artwork_key_local,''),NULLIF(a.artwork_key_online,''),''),
            'created_at',strftime('%Y-%m-%dT%H:%M:%fZ',a.created_at),'updated_at',strftime('%Y-%m-%dT%H:%M:%fZ',a.updated_at))
        """

    private static let artistKeys = """
        SELECT a.artwork_key_manual AS k FROM artists a WHERE a.id IN (SELECT artist_id FROM track_artists WHERE track_id=t.id
            UNION SELECT artist_id FROM track_album_artists WHERE track_id=t.id)
        UNION SELECT a.artwork_key_local FROM artists a WHERE a.id IN (SELECT artist_id FROM track_artists WHERE track_id=t.id
            UNION SELECT artist_id FROM track_album_artists WHERE track_id=t.id)
        UNION SELECT a.artwork_key_online FROM artists a WHERE a.id IN (SELECT artist_id FROM track_artists WHERE track_id=t.id
            UNION SELECT artist_id FROM track_album_artists WHERE track_id=t.id)
        """

    /// The manifest `TrackDTO`: track fields without `path`, then its ordered relations. Stored
    /// UTC timestamps omit a zone designator, so they are emitted as RFC 3339 `…Z` for mobile parsers.
    private static let trackDocumentSQL = """
        SELECT t.id, t.path, t.title, t.duration, t.isrc, t.artwork_key, COALESCE(al.artwork_key,'') AS album_artwork,
            wf.id AS folder_id, wf.path AS folder_path, wf.bookmark_data AS folder_bookmark,
            (SELECT group_concat(k, char(31)) FROM (\(artistKeys)) WHERE k IS NOT NULL AND k != '') AS artist_artwork,
            json_object(
                'id',t.id,'title',t.title,'sort_title',t.sort_title,'album_id',COALESCE(t.album_id,''),
                'release_date',t.release_date,'original_date',t.original_date,
                'track_number',t.track_number,'total_tracks',t.total_tracks,'disc_number',t.disc_number,'total_discs',t.total_discs,
                'duration',t.duration,'bitrate',t.bitrate,'sample_rate',t.sample_rate,'format',t.format,'bit_depth',t.bit_depth,
                'codec',t.codec,'artwork_key',t.artwork_key,'raw_artist_names',t.raw_artist_names,
                'raw_album_artist_names',t.raw_album_artist_names,'raw_genre_names',t.raw_genre_names,
                'raw_composer_names',t.raw_composer_names,'copyright',t.copyright,'bpm',t.bpm,'label',t.label,'isrc',t.isrc,
                'play_count',t.play_count,'other_metadata',t.other_metadata,'file_size',t.file_size,
                'is_favorite',json(CASE t.is_favorite WHEN 1 THEN 'true' ELSE 'false' END),
                'mtime',strftime('%Y-%m-%dT%H:%M:%SZ',t.mtime,'unixepoch'),'created_at',strftime('%Y-%m-%dT%H:%M:%fZ',t.created_at),'updated_at',strftime('%Y-%m-%dT%H:%M:%fZ',t.updated_at),
                'artists',json((SELECT json_group_array(json(doc)) FROM (SELECT \(artistJSON) AS doc FROM track_artists x
                    JOIN artists a ON a.id=x.artist_id WHERE x.track_id=t.id ORDER BY x.position))),
                'album',json(CASE WHEN al.id IS NULL THEN NULL ELSE json_object('id',al.id,'title',al.title,'sort_title',al.sort_title,
                    'normalization_key',al.normalization_key,'release_date',al.release_date,'original_date',al.original_date,
                    'copyright',al.copyright,'artwork_key',al.artwork_key,'created_at',strftime('%Y-%m-%dT%H:%M:%fZ',al.created_at),'updated_at',strftime('%Y-%m-%dT%H:%M:%fZ',al.updated_at)) END),
                'album_artists',json((SELECT json_group_array(json(doc)) FROM (SELECT \(artistJSON) AS doc FROM track_album_artists x
                    JOIN artists a ON a.id=x.artist_id WHERE x.track_id=t.id ORDER BY x.position))),
                'genres',json((SELECT json_group_array(json(doc)) FROM (SELECT json_object('id',g.id,'name',g.name,
                    'normalization_key',g.normalization_key) AS doc FROM track_genres x JOIN genres g ON g.id=x.genre_id
                    WHERE x.track_id=t.id ORDER BY x.position))),
                'composers',json((SELECT json_group_array(json(doc)) FROM (SELECT json_object('id',c.id,'name',c.name,
                    'normalization_key',c.normalization_key) AS doc FROM track_composers x JOIN composers c ON c.id=x.composer_id
                    WHERE x.track_id=t.id ORDER BY x.position)))
            ) AS document
        FROM json_each(?) j JOIN tracks t ON t.id=j.value LEFT JOIN albums al ON al.id=t.album_id
        LEFT JOIN watched_folders wf ON wf.path='/' OR t.path=wf.path OR substr(t.path,1,length(wf.path)+1)=wf.path||'/'
        GROUP BY t.id ORDER BY j.key
        """

    private static func trackDocument(_ row: [String: SQLiteValue]) -> MobileSyncTrackDocument {
        var track = Track()
        track.id = row["id"]!.string
        track.path = row["path"]!.string
        track.title = row["title"]!.string
        track.duration = Int(row["duration"]!.integer)
        track.isrc = row["isrc"]!.string
        var folder: AccessibleFolder?
        if case .text(let id) = row["folder_id"] {
            folder = AccessibleFolder(id: id, path: row["folder_path"]!.string, bookmark: row["folder_bookmark"]!.data)
        }
        let keys = [row["artwork_key"]!.string, row["album_artwork"]!.string]
            + row["artist_artwork"]!.string.split(separator: "\u{1F}").map(String.init)
        return MobileSyncTrackDocument(track: track, folder: folder, artworkKeys: keys.filter { !$0.isEmpty },
                                       json: row["document"]!.string)
    }

    func syncPlaylistDocuments(scope: MobileSyncScope) throws -> [MobileSyncPlaylistDocument] {
        let db = try database()
        let json = """
            json_object('id',p.id,'name',p.name,'description',p.description,'artwork_key',p.artwork_key,
                'pinned_at',strftime('%Y-%m-%dT%H:%M:%fZ',p.pinned_at),'is_smart',json(CASE p.is_smart WHEN 1 THEN 'true' ELSE 'false' END),
                'rules',p.rules,'created_at',strftime('%Y-%m-%dT%H:%M:%fZ',p.created_at),'updated_at',strftime('%Y-%m-%dT%H:%M:%fZ',p.updated_at)) AS document
            """
        // Favorites membership is virtual: it is every favorite, filtered to the snapshot later.
        guard let favorites = try db.rows("SELECT p.id, p.artwork_key, \(json) FROM playlists p WHERE p.id='favorites'").first else {
            throw PlaylistError.notFound
        }
        var documents = [MobileSyncPlaylistDocument(
            id: Playlist.favoritesID, artworkKey: favorites["artwork_key"]?.optionalString, json: favorites["document"]!.string,
            trackIDs: try db.rows("SELECT id FROM tracks WHERE is_favorite=1 ORDER BY sort_title COLLATE NOCASE, id").map { $0["id"]!.string })]
        let rows: [[String: SQLiteValue]]
        switch scope.kind {
        case .all:
            rows = try db.rows("SELECT p.id, p.artwork_key, \(json) FROM playlists p WHERE p.id != 'favorites' ORDER BY p.id")
        case .playlists:
            rows = try db.rows("""
                SELECT p.id, p.artwork_key, \(json) FROM playlists p
                WHERE p.id IN (SELECT value FROM json_each(?)) AND p.id != 'favorites' AND p.is_smart=0 ORDER BY p.id
                """, values: [.text(String(decoding: try JSONEncoder().encode(scope.selectedIDs), as: UTF8.self))])
        default:
            rows = []
        }
        for row in rows {
            let id = row["id"]!.string
            let members = try db.rows("SELECT track_id FROM playlist_tracks WHERE playlist_id=? ORDER BY position, track_id",
                                      values: [.text(id)]).map { $0["track_id"]!.string }
            documents.append(MobileSyncPlaylistDocument(id: id, artworkKey: row["artwork_key"]?.optionalString,
                                                        json: row["document"]!.string, trackIDs: members))
        }
        return documents
    }

    func syncAnalysisDocuments(trackIDs: [String]) throws -> [String: String] {
        var result: [String: String] = [:]
        let db = try database()
        for start in stride(from: 0, to: trackIDs.count, by: 500) {
            let batch = String(decoding: try JSONEncoder().encode(Array(trackIDs[start..<min(start + 500, trackIDs.count)])), as: UTF8.self)
            for row in try db.rows("""
                SELECT f.track_id, json_object('track_id',f.track_id,'analyzer_version',f.mood_version,'analyzed_at',strftime('%Y-%m-%dT%H:%M:%fZ',f.analyzed_at),
                    'loudness_lufs',f.loudness_lufs,'loudness_range',f.loudness_range,'true_peak',f.true_peak,'rms',f.rms,
                    'crest',f.crest,'spectral_centroid',f.spectral_centroid,'spectral_rolloff',f.spectral_rolloff,
                    'spectral_flatness',f.spectral_flatness,'spectral_flux',f.spectral_flux,'zcr',f.zcr,'tempo',f.tempo,
                    'onset_variance',f.onset_variance,'energy',f.energy,'danceability',f.danceability,'brightness',f.brightness
                ) AS document FROM track_features f WHERE f.track_id IN (SELECT value FROM json_each(?))
                """, values: [.text(batch)]) {
                result[row["track_id"]!.string] = row["document"]!.string
            }
        }
        return result
    }

    func libraryAnalysisEnabled() throws -> Bool { try analysisSettings().enabled }

    func selectablePlaylistIDs(_ ids: [String]) throws -> [String] {
        try database().rows("""
            SELECT id FROM playlists WHERE id IN (SELECT value FROM json_each(?)) AND id != 'favorites' AND is_smart=0 ORDER BY id
            """, values: [.text(String(decoding: try JSONEncoder().encode(ids), as: UTF8.self))]).map { $0["id"]!.string }
    }

    func cachedDigest(path: String, stamp: SyncFileStamp) throws -> String? {
        try database().rows("SELECT sha256 FROM mobile_sync_asset_digests WHERE path=? AND size=? AND modified=?",
                            values: [.text(path), .integer(stamp.size), .integer(stamp.modified)]).first?["sha256"]?.string
    }

    func saveDigest(path: String, stamp: SyncFileStamp, sha256: String) throws {
        // A track removed meanwhile has no parent row; its digest is simply not cached.
        try database().run("""
            INSERT INTO mobile_sync_asset_digests (path,size,modified,sha256) SELECT ?,?,?,? WHERE EXISTS (SELECT 1 FROM tracks WHERE path=?)
            ON CONFLICT(path) DO UPDATE SET size=excluded.size, modified=excluded.modified, sha256=excluded.sha256
            """, values: [.text(path), .integer(stamp.size), .integer(stamp.modified), .text(sha256), .text(path)])
    }

    // MARK: Mutations

    func applyPlaylistMutation(_ mutation: PlaylistMutation, context: PlaylistMutationContext) throws -> PlaylistMutationStatus {
        let db = try database()
        var status = PlaylistMutationStatus.rejected
        try db.transaction {
            guard try db.rows("SELECT 1 FROM mobile_playlist_mutation_ledger WHERE device_id=? AND mutation_id=?",
                              values: [.text(context.deviceID), .text(mutation.mutationID)]).isEmpty else {
                status = .duplicate
                return
            }
            if !MobilePlaylistSyncPolicy.mutationInScope(context.scope, mutation) {
                status = .scopeConflict
            } else if try db.rows("""
                INSERT INTO mobile_playlist_mutation_lww (playlist_id, updated_at, mutation_id, deleted) VALUES (?,?,?,?)
                ON CONFLICT(playlist_id) DO UPDATE SET updated_at=excluded.updated_at, mutation_id=excluded.mutation_id,
                    deleted=excluded.deleted
                WHERE excluded.updated_at > mobile_playlist_mutation_lww.updated_at
                   OR (excluded.updated_at = mobile_playlist_mutation_lww.updated_at
                       AND excluded.mutation_id > mobile_playlist_mutation_lww.mutation_id)
                RETURNING playlist_id
                """, values: [.text(mutation.playlistID), .integer(mutation.updatedAt), .text(mutation.mutationID),
                              .integer(mutation.operation == "DELETE" ? 1 : 0)]).isEmpty {
                status = .stale
            } else {
                status = try applyNewPlaylistMutation(db, mutation, context: context)
            }
            try db.run("INSERT INTO mobile_playlist_mutation_ledger (device_id, mutation_id, result, created_at) VALUES (?,?,?,?)",
                       values: [.text(context.deviceID), .text(mutation.mutationID), .text(status.rawValue),
                                .text(Self.timestamp(context.now))])
        }
        return status
    }

    /// Desktop `applyNewPlaylistMutation`. Failed edits only read before returning `rejected`,
    /// so the ledger row still commits with the rest of the transaction.
    private func applyNewPlaylistMutation(_ db: SQLiteConnection, _ mutation: PlaylistMutation,
                                          context: PlaylistMutationContext) throws -> PlaylistMutationStatus {
        let id = mutation.playlistID
        let stamp = SQLiteValue.text(Self.timestamp(context.now))
        let row = try db.rows("SELECT is_smart FROM playlists WHERE id=?", values: [.text(id)]).first
        if let row, row["is_smart"]!.integer == 1 || (id == Playlist.favoritesID && !mutation.isArtworkOperation) {
            return .rejected
        }
        func trackExists(_ trackID: String?) throws -> Bool {
            guard let trackID, !trackID.isEmpty else { return false }
            return try !db.rows("SELECT 1 FROM tracks WHERE id=?", values: [.text(trackID)]).isEmpty
        }
        switch mutation.operation {
        case "CREATE":
            guard row == nil else { return .duplicate }
            guard let name = mutation.name, !name.isEmpty else { return .rejected }
            let description = mutation.description ?? ""
            try db.run("INSERT INTO playlists (id,name,description,is_smart,created_at,updated_at) VALUES (?,?,?,0,?,?)",
                       values: [.text(id), .text(name), .text(description), stamp, stamp])
            try upsertSearchDocument(db, .playlist(id: id, name: name, description: description))
        case "UPDATE":
            guard row != nil, let name = mutation.name, !name.isEmpty else { return .rejected }
            let description = mutation.description ?? ""
            try db.run("UPDATE playlists SET name=?, description=?, updated_at=? WHERE id=?",
                       values: [.text(name), .text(description), stamp, .text(id)])
            try upsertSearchDocument(db, .playlist(id: id, name: name, description: description))
        case "DELETE":
            guard row != nil else { return .duplicate }
            try db.run("DELETE FROM playlists WHERE id=?", values: [.text(id)])
        case "ADD_TRACK":
            guard row != nil, try trackExists(mutation.trackID), let trackID = mutation.trackID else { return .rejected }
            try append(db, playlistID: id, trackIDs: [trackID])
        case "REMOVE_TRACK":
            guard row != nil, let trackID = mutation.trackID, !trackID.isEmpty else { return .rejected }
            try db.run("DELETE FROM playlist_tracks WHERE playlist_id=? AND track_id=?", values: [.text(id), .text(trackID)])
        case "MOVE_TRACK":
            guard row != nil, let trackID = mutation.trackID, !trackID.isEmpty else { return .rejected }
            do {
                try move(db, playlistID: id, trackID: trackID, after: mutation.previousTrackID.flatMap { $0.isEmpty ? nil : $0 },
                         before: mutation.nextTrackID.flatMap { $0.isEmpty ? nil : $0 })
            } catch let error as PlaylistError where error == .missingTrack || error == .invalidRank {
                return .rejected
            }
        case "REMOVE_ARTWORK":
            guard row != nil else { return .rejected }
            try db.run("UPDATE playlists SET artwork_key=NULL, updated_at=? WHERE id=?", values: [stamp, .text(id)])
        case "SET_ARTWORK":
            guard row != nil, let hash = mutation.artworkSHA256, MobilePlaylistSyncPolicy.isSHA256(hash),
                  let key = context.uploadedArtwork[hash] else { return .rejected }
            try db.run("UPDATE playlists SET artwork_key=?, updated_at=? WHERE id=?", values: [.text(key), stamp, .text(id)])
        default:
            return .rejected
        }
        return .applied
    }

    func applyFavoriteMutation(_ mutation: PlaylistMutation, deviceID: String, now: Date) throws -> PlaylistMutationStatus {
        guard mutation.playlistID == Playlist.favoritesID, let trackID = mutation.trackID, !trackID.isEmpty,
              let favorite = mutation.isFavorite else { return .rejected }
        let db = try database()
        var status = PlaylistMutationStatus.rejected
        try db.transaction {
            guard try db.rows("SELECT 1 FROM mobile_favorite_mutation_ledger WHERE device_id=? AND mutation_id=?",
                              values: [.text(deviceID), .text(mutation.mutationID)]).isEmpty else {
                status = .duplicate
                return
            }
            if let track = try db.rows("SELECT updated_at FROM tracks WHERE id=?", values: [.text(trackID)]).first {
                // A desktop-side track update after the mobile edit is newer (last write wins).
                if Self.millis(track["updated_at"]) > mutation.updatedAt {
                    status = .stale
                } else if try db.rows("""
                    INSERT INTO mobile_favorite_mutation_lww (track_id, updated_at, mutation_id, is_favorite) VALUES (?,?,?,?)
                    ON CONFLICT(track_id) DO UPDATE SET updated_at=excluded.updated_at, mutation_id=excluded.mutation_id,
                        is_favorite=excluded.is_favorite
                    WHERE excluded.updated_at > mobile_favorite_mutation_lww.updated_at
                       OR (excluded.updated_at = mobile_favorite_mutation_lww.updated_at
                           AND excluded.mutation_id > mobile_favorite_mutation_lww.mutation_id)
                    RETURNING track_id
                    """, values: [.text(trackID), .integer(mutation.updatedAt), .text(mutation.mutationID),
                                  .integer(favorite ? 1 : 0)]).isEmpty {
                    status = .stale
                } else {
                    try db.run("UPDATE tracks SET is_favorite=? WHERE id=?", values: [.integer(favorite ? 1 : 0), .text(trackID)])
                    status = .applied
                }
            }
            try db.run("INSERT INTO mobile_favorite_mutation_ledger (device_id, mutation_id, result, created_at) VALUES (?,?,?,?)",
                       values: [.text(deviceID), .text(mutation.mutationID), .text(status.rawValue), .text(Self.timestamp(now))])
        }
        return status
    }

    func stagePlaylistArtwork(reconciliationID: String, deviceID: String, sha256: String,
                              artworkKey: String, expiresAt: Date) throws {
        try database().run("""
            INSERT OR REPLACE INTO mobile_playlist_artwork_staging (reconciliation_id,device_id,sha256,artwork_key,expires_at)
            VALUES (?,?,?,?,?)
            """, values: [.text(reconciliationID), .text(deviceID), .text(sha256), .text(artworkKey), .text(Self.timestamp(expiresAt))])
    }

    func clearPlaylistArtworkStaging(reconciliationID: String, deviceID: String) throws {
        try database().run("DELETE FROM mobile_playlist_artwork_staging WHERE reconciliation_id=? AND device_id=?",
                           values: [.text(reconciliationID), .text(deviceID)])
    }

    func clearExpiredPlaylistArtworkStaging(now: Date) throws {
        try database().run("DELETE FROM mobile_playlist_artwork_staging WHERE expires_at <= ?", values: [.text(Self.timestamp(now))])
    }

    // MARK: Listening

    func importListening(_ snapshot: ListeningSyncSnapshot) throws {
        let db = try database()
        func stamp(_ millis: Int64) -> SQLiteValue { .text(Self.timestamp(Date(timeIntervalSince1970: Double(millis) / 1000))) }
        try db.transaction {
            for row in snapshot.sessions {
                try db.run("""
                    INSERT INTO listening_sessions (id,source_device_id,track_id,started_at,ended_at,listened_seconds,qualified_play)
                    SELECT ?,?,?,?,?,?,? WHERE EXISTS (SELECT 1 FROM tracks WHERE id=?) ON CONFLICT(id) DO NOTHING
                    """, values: [.text(row.id), .text(row.sourceDeviceID), .text(row.trackID), stamp(row.startedAt),
                                  stamp(row.endedAt), .integer(Int64(row.listenedSeconds)), .integer(row.qualifiedPlay ? 1 : 0),
                                  .text(row.trackID)])
            }
            for row in snapshot.attempts {
                try db.run("""
                    INSERT INTO playback_attempts (id,source_device_id,track_id,started_at,ended_at,start_position_seconds,listened_seconds,end_reason)
                    SELECT ?,?,?,?,?,?,?,? WHERE EXISTS (SELECT 1 FROM tracks WHERE id=?) ON CONFLICT(id) DO NOTHING
                    """, values: [.text(row.id), .text(row.sourceDeviceID), .text(row.trackID), stamp(row.startedAt),
                                  stamp(row.endedAt), .real(Double(row.startPositionMS) / 1000), .integer(Int64(row.listenedSeconds)),
                                  .text(row.endReason), .text(row.trackID)])
            }
            for row in snapshot.dailyTracks {
                let key: [SQLiteValue] = [.text(row.sourceDeviceID), .text(row.localDate), .text(row.trackID)]
                let previous = try db.rows("""
                    SELECT play_count FROM daily_track_listening_stats WHERE source_device_id=? AND local_date=? AND track_id=?
                    """, values: key).first.map { Int($0["play_count"]!.integer) } ?? 0
                let changed = try db.rows("""
                    INSERT INTO daily_track_listening_stats (source_device_id,local_date,track_id,listened_seconds,play_count)
                    SELECT ?,?,?,?,? WHERE EXISTS (SELECT 1 FROM tracks WHERE id=?)
                    ON CONFLICT(source_device_id,local_date,track_id) DO UPDATE SET
                        listened_seconds=MAX(listened_seconds,excluded.listened_seconds), play_count=MAX(play_count,excluded.play_count)
                    RETURNING play_count
                    """, values: key + [.integer(Int64(row.listenedSeconds)), .integer(Int64(row.playCount)), .text(row.trackID)])
                // Track play counts grow by the newly learned plays only, keeping retries idempotent.
                if !changed.isEmpty, row.playCount > previous {
                    try db.run("UPDATE tracks SET play_count=play_count+? WHERE id=?",
                               values: [.integer(Int64(row.playCount - previous)), .text(row.trackID)])
                }
            }
            for row in snapshot.dailyAttempts {
                try db.run("""
                    INSERT INTO daily_playback_attempt_stats (source_device_id,local_date,attempts,completed,skipped,stopped,listened_seconds)
                    VALUES (?,?,?,?,?,?,?) ON CONFLICT(source_device_id,local_date) DO UPDATE SET
                        attempts=MAX(attempts,excluded.attempts), completed=MAX(completed,excluded.completed),
                        skipped=MAX(skipped,excluded.skipped), stopped=MAX(stopped,excluded.stopped),
                        listened_seconds=MAX(listened_seconds,excluded.listened_seconds)
                    """, values: [.text(row.sourceDeviceID), .text(row.localDate), .integer(Int64(row.attempts)),
                                  .integer(Int64(row.completed)), .integer(Int64(row.skipped)), .integer(Int64(row.stopped)),
                                  .integer(Int64(row.listenedSeconds))])
            }
        }
    }

    func exportListening(reconciliationID: String, since: Date) throws -> ListeningSyncSnapshot {
        let db = try database()
        let cutoff = SQLiteValue.text(Self.timestamp(since))
        var snapshot = ListeningSyncSnapshot(reconciliationID: reconciliationID)
        snapshot.sessions = try db.rows("""
            SELECT id,source_device_id,track_id,started_at,ended_at,listened_seconds,qualified_play
            FROM listening_sessions WHERE ended_at >= ? ORDER BY ended_at, id
            """, values: [cutoff]).map {
            ListeningSyncSession(id: $0["id"]!.string, sourceDeviceID: $0["source_device_id"]!.string,
                                 trackID: $0["track_id"]!.string, startedAt: Self.millis($0["started_at"]),
                                 endedAt: Self.millis($0["ended_at"]), listenedSeconds: Int($0["listened_seconds"]!.integer),
                                 qualifiedPlay: $0["qualified_play"]!.integer == 1)
        }
        snapshot.attempts = try db.rows("""
            SELECT id,source_device_id,track_id,started_at,ended_at,start_position_seconds,listened_seconds,end_reason
            FROM playback_attempts WHERE ended_at >= ? AND end_reason IS NOT NULL ORDER BY ended_at, id
            """, values: [cutoff]).map {
            ListeningSyncAttempt(id: $0["id"]!.string, sourceDeviceID: $0["source_device_id"]!.string,
                                 trackID: $0["track_id"]!.string, startedAt: Self.millis($0["started_at"]),
                                 endedAt: Self.millis($0["ended_at"]),
                                 startPositionMS: Int64($0["start_position_seconds"]!.double * 1000),
                                 listenedSeconds: Int($0["listened_seconds"]!.integer), endReason: $0["end_reason"]!.string)
        }
        snapshot.dailyTracks = try db.rows("""
            SELECT source_device_id,local_date,track_id,listened_seconds,play_count FROM daily_track_listening_stats
            ORDER BY source_device_id, local_date, track_id
            """).map {
            DailyTrackListeningStat(sourceDeviceID: $0["source_device_id"]!.string, localDate: $0["local_date"]!.string,
                                    trackID: $0["track_id"]!.string, listenedSeconds: Int($0["listened_seconds"]!.integer),
                                    playCount: Int($0["play_count"]!.integer))
        }
        snapshot.dailyAttempts = try db.rows("""
            SELECT source_device_id,local_date,attempts,completed,skipped,stopped,listened_seconds
            FROM daily_playback_attempt_stats ORDER BY source_device_id, local_date
            """).map {
            DailyPlaybackAttemptStat(sourceDeviceID: $0["source_device_id"]!.string, localDate: $0["local_date"]!.string,
                                     attempts: Int($0["attempts"]!.integer), completed: Int($0["completed"]!.integer),
                                     skipped: Int($0["skipped"]!.integer), stopped: Int($0["stopped"]!.integer),
                                     listenedSeconds: Int($0["listened_seconds"]!.integer))
        }
        return snapshot
    }
}

nonisolated private extension SQLiteValue {
    var optionalString: String? {
        if case .text(let value) = self, !value.isEmpty { return value }
        return nil
    }
}
