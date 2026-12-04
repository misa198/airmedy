import CoreFoundation
import Foundation
import SharedLogic

/// A synced track resolved to its local audio file immediately before loading.
struct PlaybackItem: Equatable, Sendable {
    let trackID: String
    let title: String
    let artist: String
    let album: String
    let albumArtist: String
    let albumID: String
    let lastFmTrack: LastFmTrack
    let audioURL: URL
    let artworkURL: URL?
    /// The desktop's duration in seconds; the decoder's length wins once loaded.
    let durationHint: Double
    let loudness: Loudness?
    let audioQuality: AudioQuality?

    struct Loudness: Equatable, Sendable {
        let lufs: Float
        let truePeak: Float
    }

    struct AudioQuality: Equatable, Sendable {
        enum Tier: Sendable {
            case lossy, lossless, hiRes, dsd
        }

        let tier: Tier
        let sampleRate: Int?
        let bitDepth: Int?
        let codec: String

        init?(document: [String: Any]?) {
            let format = (document?["format"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            codec = (document?["codec"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            sampleRate = Self.positiveInteger(document?["sample_rate"])
            bitDepth = Self.positiveInteger(document?["bit_depth"])

            switch format {
            case "mp3", "aac", "ogg", "opus":
                tier = .lossy
            case "dsf", "dff":
                tier = .dsd
            case "m4a" where codec != "ALAC", "mp4" where codec != "ALAC":
                guard !codec.isEmpty else { return nil }
                tier = .lossy
            case "flac", "wav", "aiff", "ape", "wv", "m4a", "mp4":
                tier = (bitDepth ?? 0) > 16 || (sampleRate ?? 0) > 48_000 ? .hiRes : .lossless
            default:
                return nil
            }
        }

        private static func positiveInteger(_ value: Any?) -> Int? {
            guard let value = playbackDouble(value), let integer = Int(exactly: value.rounded(.towardZero)), integer > 0 else {
                return nil
            }
            return integer
        }
    }
}

/// Display metadata for a queue row; `nil` artwork shows the placeholder.
struct QueueEntry: Equatable, Sendable {
    let title: String
    let artist: String
    let artworkURL: URL?
}

/// The library and listening-history port playback needs. The iOS mirror
/// implements it; playback never reads SQLite or asset paths directly.
protocol PlaybackLibrary: Sendable {
    func playbackItem(trackID: String) throws -> PlaybackItem?
    /// IDs of `trackIDs` present in the active snapshot whose audio is downloaded.
    func availableTrackIDs(_ trackIDs: [String]) throws -> Set<String>
    func queueEntries(_ trackIDs: [String]) throws -> [String: QueueEntry]
    /// Loudness of every analyzed track on `albumID` in the active snapshot.
    func albumLoudness(albumID: String) throws -> [PlaybackItem.Loudness]
    func hasLoudnessAnalysis() throws -> Bool
    /// Downloaded tracks with complete features in the analysis-enabled active snapshot.
    func moodRadioTracks() throws -> [MoodRadioTrack]
    func recordListening(_ write: any ListeningWrite) throws
    /// Closes attempts left open by a previous process as stopped, then drops
    /// raw history older than `before`.
    func recoverListening(now: Int64, before: Int64) throws
}

extension IOSLibrarySyncStore: PlaybackLibrary {
    private static let trackColumns = """
        SELECT t.trackId, t.title, t.artists, t.album, t.albumId, t.trackNumber, t.rawJson,
            audio.relativePath AS audioPath,
            COALESCE(artwork.relativePath, legacy.relativePath) AS artworkPath,
            analysis.rawJson AS analysisJson
        FROM sync_tracks t
        INNER JOIN sync_plans p ON p.planId = t.planId AND p.active = 1
        LEFT JOIN sync_assets audio ON audio.planId = t.planId AND audio.assetId = ('audio:' || t.trackId)
        LEFT JOIN sync_assets artwork ON artwork.planId = t.planId AND artwork.assetId = ('artwork:' || t.artworkKey)
        LEFT JOIN sync_assets legacy ON legacy.planId = t.planId AND legacy.assetId = t.artworkKey
        LEFT JOIN sync_documents analysis ON analysis.planId = t.planId AND analysis.kind = 'analysis'
            AND analysis.documentKey = t.trackId
        """

    func playbackItem(trackID: String) throws -> PlaybackItem? {
        guard let row = try database.query("\(Self.trackColumns) WHERE t.trackId = ? LIMIT 1", .text(trackID)).first,
              let audioPath = cachedPath(row["audioPath"]?.string) else {
            Log.playback.notice("Track \(trackID, privacy: .public) is not playable from the active library")
            return nil
        }
        let document = playbackJSONObject(row["rawJson"]?.string)
        let quality = PlaybackItem.AudioQuality(document: document)
        let albumArtist = Self.albumArtist(document)
        let artist = row["artists"]?.string ?? ""
        let title = row["title"]?.string ?? ""
        let album = row["album"]?.string ?? ""
        return PlaybackItem(
            trackID: trackID,
            title: title,
            artist: artist,
            album: album,
            albumArtist: albumArtist,
            albumID: row["albumId"]?.string ?? "",
            lastFmTrack: Self.lastFmTrack(trackID: trackID, row: row, document: document, albumArtist: albumArtist),
            audioURL: filesDirectory.appendingPathComponent(audioPath),
            artworkURL: cachedPath(row["artworkPath"]?.string).map { filesDirectory.appendingPathComponent($0) },
            durationHint: playbackDouble(document?["duration"]) ?? 0,
            loudness: loudness(row["analysisJson"]?.string),
            audioQuality: quality?.tier == .lossy ? nil : quality)
    }

    /// Last.fm metadata for any track in the active snapshot, downloaded or not.
    @concurrent func lastFmTrack(trackID: String) async throws -> LastFmTrack? {
        guard let row = try database.query("""
            SELECT t.title, t.artists, t.album, t.trackNumber, t.rawJson FROM sync_tracks t
            INNER JOIN sync_plans p ON p.planId = t.planId AND p.active = 1
            WHERE t.trackId = ? LIMIT 1
            """, .text(trackID)).first else { return nil }
        let document = playbackJSONObject(row["rawJson"]?.string)
        return Self.lastFmTrack(trackID: trackID, row: row, document: document,
                                albumArtist: Self.albumArtist(document))
    }

    private static func albumArtist(_ document: [String: Any]?) -> String {
        ((document?["album_artists"] as? [Any])?.first as? [String: Any])?["name"] as? String
            ?? document?["raw_album_artist_names"] as? String ?? ""
    }

    private static func lastFmTrack(trackID: String, row: [String: SQLiteValue], document: [String: Any]?,
                                    albumArtist: String) -> LastFmTrack {
        LastFmTrack(
            id: trackID, title: document?["title"] as? String ?? row["title"]?.string ?? "",
            artist: lastFmArtist(document, key: "artists", fallback: row["artists"]?.string ?? ""),
            album: row["album"]?.string ?? "",
            albumArtist: lastFmArtist(document, key: "album_artists", fallback: albumArtist),
            number: row["trackNumber"]?.int ?? 0)
    }

    func availableTrackIDs(_ trackIDs: [String]) throws -> Set<String> {
        var available = Set<String>()
        for batch in Self.batches(of: Array(Set(trackIDs))) {
            let rows = try database.query("""
                SELECT t.trackId, audio.relativePath AS audioPath FROM sync_tracks t
                INNER JOIN sync_plans p ON p.planId = t.planId AND p.active = 1
                INNER JOIN sync_assets audio ON audio.planId = t.planId AND audio.assetId = ('audio:' || t.trackId)
                WHERE t.trackId IN (\(Self.placeholders(batch.count)))
                """, arguments: batch.map(SQLiteValue.text))
            for row in rows {
                if let id = row["trackId"]?.string, cachedPath(row["audioPath"]?.string) != nil { available.insert(id) }
            }
        }
        return available
    }

    func queueEntries(_ trackIDs: [String]) throws -> [String: QueueEntry] {
        var entries: [String: QueueEntry] = [:]
        for batch in Self.batches(of: Array(Set(trackIDs))) {
            let rows = try database.query("\(Self.trackColumns) WHERE t.trackId IN (\(Self.placeholders(batch.count)))",
                                          arguments: batch.map(SQLiteValue.text))
            for row in rows {
                guard let id = row["trackId"]?.string else { continue }
                entries[id] = QueueEntry(
                    title: row["title"]?.string ?? "",
                    artist: row["artists"]?.string ?? "",
                    artworkURL: cachedPath(row["artworkPath"]?.string).map { filesDirectory.appendingPathComponent($0) })
            }
        }
        return entries
    }

    /// Keeps each `IN` list well below SQLite's bound-parameter limit.
    private static func batches(of ids: [String], size: Int = 500) -> [[String]] {
        stride(from: 0, to: ids.count, by: size).map { Array(ids[$0..<min($0 + size, ids.count)]) }
    }

    private static func placeholders(_ count: Int) -> String {
        Array(repeating: "?", count: count).joined(separator: ", ")
    }

    func albumLoudness(albumID: String) throws -> [PlaybackItem.Loudness] {
        guard !albumID.isEmpty else { return [] }
        return try database.query("""
            SELECT d.rawJson FROM sync_tracks t
            INNER JOIN sync_plans p ON p.planId = t.planId AND p.active = 1
            INNER JOIN sync_documents d ON d.planId = t.planId AND d.kind = 'analysis' AND d.documentKey = t.trackId
            WHERE t.albumId = ?
            """, .text(albumID)).compactMap { loudness($0["rawJson"]?.string) }
    }

    func hasLoudnessAnalysis() throws -> Bool {
        try database.query("""
            SELECT 1 AS present FROM sync_documents d INNER JOIN sync_plans p ON p.planId = d.planId AND p.active = 1
            WHERE d.kind = 'analysis' LIMIT 1
            """).isEmpty == false
    }

    func moodRadioTracks() throws -> [MoodRadioTrack] {
        try database.query("""
            SELECT t.trackId, t.albumId, json_extract(t.rawJson, '$.artists[0].id') AS artistId,
                audio.relativePath AS audioPath, d.rawJson AS analysisJson
            FROM sync_plans p
            INNER JOIN sync_tracks t ON t.planId = p.planId
            INNER JOIN sync_documents d ON d.planId = t.planId AND d.kind = 'analysis' AND d.documentKey = t.trackId
            INNER JOIN sync_assets audio ON audio.planId = t.planId AND audio.assetId = ('audio:' || t.trackId)
            WHERE p.active = 1 AND json_extract(p.manifestJson, '$.library_analysis_enabled') = 1
            """).compactMap { row in
                guard let id = row["trackId"]?.string, let analysis = playbackJSONObject(row["analysisJson"]?.string),
                      let energy = moodFeature(analysis["energy"]), let danceability = moodFeature(analysis["danceability"]),
                      let brightness = moodFeature(analysis["brightness"]), let tempo = moodFeature(analysis["tempo"]),
                      cachedPath(row["audioPath"]?.string) != nil else { return nil }
                return MoodRadioTrack(id: id, albumId: row["albumId"]?.string ?? "", primaryArtistId: row["artistId"]?.string ?? "",
                                      energy: energy, danceability: danceability, brightness: brightness, tempo: tempo)
            }
    }

    /// Mirrors Android's listening writer: each raw record is inserted once and
    /// its daily aggregate is updated in the same transaction, so a retried write
    /// never counts twice.
    func recordListening(_ write: any ListeningWrite) throws {
        try database.transaction {
            switch write {
            case let write as ListeningWriteSession:
                let value = write.value
                let before = try changes()
                try database.execute("""
                    INSERT OR IGNORE INTO listening_sessions(id, sourceDeviceId, trackId, startedAt, endedAt, listenedSeconds, qualifiedPlay)
                    VALUES(?, ?, ?, ?, ?, ?, ?)
                    """, .text(value.id), .text(value.sourceDeviceId), .text(value.trackId), .integer(value.startedAt),
                    .integer(value.endedAt), SQLiteValue(value.listenedSeconds), SQLiteValue(value.qualifiedPlay))
                guard try changes() > before else { return }
                for (date, seconds) in splitListeningByDate(startedAt: value.startedAt, endedAt: value.endedAt,
                                                            seconds: Int(value.listenedSeconds)) {
                    try addDailyTrackStat(source: value.sourceDeviceId, date: date, trackID: value.trackId, seconds: seconds, plays: 0)
                }
            case let write as ListeningWriteAttemptStarted:
                let value = write.value
                let before = try changes()
                try database.execute("""
                    INSERT OR IGNORE INTO playback_attempts(id, sourceDeviceId, trackId, startedAt, endedAt, startPositionMs, listenedSeconds, endReason)
                    VALUES(?, ?, ?, ?, 0, ?, 0, NULL)
                    """, .text(value.id), .text(value.sourceDeviceId), .text(value.trackId), .integer(value.startedAt),
                    .integer(value.startPositionMs))
                guard try changes() > before else { return }
                try addDailyAttemptStat(source: value.sourceDeviceId, date: localDate(value.startedAt), attempts: 1)
            case let write as ListeningWriteAttemptFinished:
                let value = write.value
                guard let reason = value.endReason else { return }
                let before = try changes()
                try database.execute("""
                    UPDATE playback_attempts SET endedAt = ?, listenedSeconds = ?, endReason = ? WHERE id = ? AND endReason IS NULL
                    """, .integer(value.endedAt), SQLiteValue(value.listenedSeconds), .text(reason.name.lowercased()), .text(value.id))
                guard try changes() > before else { return }
                try addDailyAttemptStat(source: value.sourceDeviceId, date: localDate(value.startedAt),
                                        completed: reason == .completed ? 1 : 0, skipped: reason == .skipped ? 1 : 0,
                                        stopped: reason == .stopped ? 1 : 0, seconds: Int(value.listenedSeconds))
            case let write as ListeningWriteQualifiedPlay:
                try addDailyTrackStat(source: write.sourceDeviceId, date: localDate(write.occurredAt), trackID: write.trackId,
                                      seconds: 0, plays: 1)
                try database.execute("""
                    UPDATE sync_tracks SET playCount = playCount + 1
                    WHERE trackId = ? AND planId IN (SELECT planId FROM sync_plans WHERE active = 1)
                    """, .text(write.trackId))
            default:
                break
            }
        }
    }

    func recoverListening(now: Int64, before: Int64) throws {
        let open = try database.query("SELECT * FROM playback_attempts WHERE endReason IS NULL").compactMap { row -> PlaybackAttempt? in
            guard let id = row["id"]?.string, let source = row["sourceDeviceId"]?.string,
                  let track = row["trackId"]?.string else { return nil }
            return PlaybackAttempt(id: id, sourceDeviceId: source, trackId: track, startedAt: row["startedAt"]?.int64 ?? 0,
                                   endedAt: now, startPositionMs: row["startPositionMs"]?.int64 ?? 0,
                                   listenedSeconds: Int32(row["listenedSeconds"]?.int ?? 0), endReason: .stopped)
        }
        for attempt in open { try recordListening(ListeningWriteAttemptFinished(value: attempt)) }
        try database.transaction {
            try database.execute("DELETE FROM listening_sessions WHERE endedAt < ?", .integer(before))
            try database.execute("DELETE FROM playback_attempts WHERE endedAt < ? AND endReason IS NOT NULL", .integer(before))
        }
    }

    // MARK: Private

    private func changes() throws -> Int {
        try database.query("SELECT total_changes() AS count").first?["count"]?.int ?? 0
    }

    private func addDailyTrackStat(source: String, date: String, trackID: String, seconds: Int, plays: Int) throws {
        try database.execute("""
            INSERT INTO daily_track_listening_stats(sourceDeviceId, localDate, trackId, listenedSeconds, playCount) VALUES(?, ?, ?, ?, ?)
            ON CONFLICT(sourceDeviceId, localDate, trackId) DO UPDATE SET
                listenedSeconds = listenedSeconds + excluded.listenedSeconds, playCount = playCount + excluded.playCount
            """, .text(source), .text(date), .text(trackID), SQLiteValue(seconds), SQLiteValue(plays))
    }

    private func addDailyAttemptStat(source: String, date: String, attempts: Int = 0, completed: Int = 0, skipped: Int = 0,
                                     stopped: Int = 0, seconds: Int = 0) throws {
        try database.execute("""
            INSERT INTO daily_playback_attempt_stats(sourceDeviceId, localDate, attempts, completed, skipped, stopped, listenedSeconds)
            VALUES(?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(sourceDeviceId, localDate) DO UPDATE SET
                attempts = attempts + excluded.attempts, completed = completed + excluded.completed,
                skipped = skipped + excluded.skipped, stopped = stopped + excluded.stopped,
                listenedSeconds = listenedSeconds + excluded.listenedSeconds
            """, .text(source), .text(date), SQLiteValue(attempts), SQLiteValue(completed), SQLiteValue(skipped),
            SQLiteValue(stopped), SQLiteValue(seconds))
    }

    private func loudness(_ json: String?) -> PlaybackItem.Loudness? {
        guard let object = playbackJSONObject(json),
              let lufs = playbackDouble(object["loudness_lufs"]), let peak = playbackDouble(object["true_peak"]) else { return nil }
        return PlaybackItem.Loudness(lufs: Float(lufs), truePeak: Float(peak))
    }
}

/// Splits a session's listened seconds across the local calendar days it spans,
/// proportionally to wall time, like Android's `splitListeningByDate`.
func splitListeningByDate(startedAt: Int64, endedAt: Int64, seconds: Int, calendar: Calendar = .current) -> [(String, Int)] {
    guard seconds > 0, endedAt > startedAt else { return [(localDate(startedAt, calendar: calendar), max(seconds, 0))] }
    let end = Date(timeIntervalSince1970: Double(endedAt) / 1000)
    var cursor = Date(timeIntervalSince1970: Double(startedAt) / 1000)
    let wall = end.timeIntervalSince(cursor)
    var remaining = seconds
    var result: [(String, Int)] = []
    while cursor < end {
        let midnight = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: cursor)) ?? end
        let next = min(midnight, end)
        let part = next == end ? remaining : Int(next.timeIntervalSince(cursor) / wall * Double(seconds))
        let date = localDate(Int64(cursor.timeIntervalSince1970 * 1000), calendar: calendar)
        if part > 0 {
            if let index = result.firstIndex(where: { $0.0 == date }) { result[index].1 += part } else { result.append((date, part)) }
        }
        remaining -= part
        cursor = next
    }
    return result.isEmpty ? [(localDate(startedAt, calendar: calendar), seconds)] : result
}

/// ISO `yyyy-MM-dd` in the device's time zone, the aggregate key shared with desktop.
func localDate(_ epochMs: Int64, calendar: Calendar = .current) -> String {
    let parts = calendar.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: Double(epochMs) / 1000))
    return String(format: "%04d-%02d-%02d", parts.year ?? 1970, parts.month ?? 1, parts.day ?? 1)
}

private func lastFmArtist(_ document: [String: Any]?, key: String, fallback: String) -> String {
    if let first = (document?[key] as? [[String: Any]])?.first?["name"] as? String,
       !first.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        return first
    }
    return fallback.components(separatedBy: ",").first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
}

private func playbackJSONObject(_ json: String?) -> [String: Any]? {
    guard let json else { return nil }
    return (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
}

private func playbackDouble(_ value: Any?) -> Double? {
    switch value {
    case let number as NSNumber: number.doubleValue
    case let text as String: Double(text)
    default: nil
    }
}

private func moodFeature(_ value: Any?) -> KotlinDouble? {
    if let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() { return nil }
    guard let number = playbackDouble(value), number.isFinite else { return nil }
    return KotlinDouble(value: number)
}
