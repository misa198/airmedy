import Foundation

/// Desktop `internal/infra/sqlite/listening_repository.go` write side. Rows use the paired
/// desktop identity as their source, or `desktop` until one exists; saving the identity
/// adopts earlier `desktop` rows (desktop `sourceID`).
extension SQLiteStore: ListeningRepository {
    static func source(_ db: SQLiteConnection) throws -> String {
        try db.rows("SELECT device_id FROM pairing_identity WHERE id=1").first?["device_id"]?.string ?? "desktop"
    }

    func recordSession(_ session: ListeningSession) throws {
        guard !session.id.isEmpty, !session.trackID.isEmpty, session.listenedSeconds > 0 else { return }
        let calendar = Calendar.current
        let db = try database()
        try db.transaction {
            let source = try Self.source(db)
            // Idempotent by id: a duplicate write must not count the listening time twice.
            guard try !db.rows("""
                INSERT INTO listening_sessions (id,source_device_id,track_id,started_at,ended_at,listened_seconds,qualified_play)
                VALUES (?,?,?,?,?,?,?) ON CONFLICT(id) DO NOTHING RETURNING id
                """, values: [.text(session.id), .text(source), .text(session.trackID),
                              .text(Self.timestamp(session.startedAt)), .text(Self.timestamp(session.endedAt)),
                              .integer(Int64(session.listenedSeconds)), .integer(session.qualifiedPlay ? 1 : 0)]).isEmpty
            else { return }
            let playDay = ListeningDays.key(session.endedAt, calendar: calendar)
            let days = ListeningDays.split(start: session.startedAt, end: session.endedAt,
                                           seconds: session.listenedSeconds, calendar: calendar)
            for (day, seconds) in days.sorted(by: { $0.key < $1.key }) {
                let play = session.qualifiedPlay && day == playDay ? 1 : 0
                try db.run("""
                    INSERT INTO daily_track_listening_stats (source_device_id,local_date,track_id,listened_seconds,play_count)
                    VALUES (?,?,?,?,?) ON CONFLICT(source_device_id,local_date,track_id) DO UPDATE SET
                    listened_seconds=listened_seconds+excluded.listened_seconds, play_count=play_count+excluded.play_count
                    """, values: [.text(source), .text(day), .text(session.trackID), .integer(Int64(seconds)), .integer(Int64(play))])
            }
        }
    }

    func recordAttemptStart(_ attempt: PlaybackAttempt) throws {
        guard !attempt.id.isEmpty, !attempt.trackID.isEmpty else { return }
        let day = ListeningDays.key(attempt.startedAt, calendar: .current)
        let db = try database()
        try db.transaction {
            let source = try Self.source(db)
            guard try !db.rows("""
                INSERT INTO playback_attempts (id,source_device_id,track_id,started_at,start_position_seconds)
                VALUES (?,?,?,?,?) ON CONFLICT(id) DO NOTHING RETURNING id
                """, values: [.text(attempt.id), .text(source), .text(attempt.trackID),
                              .text(Self.timestamp(attempt.startedAt)), .real(attempt.startPositionSeconds)]).isEmpty
            else { return }
            try Self.countAttempt(db, source: source, day: day)
        }
    }

    func finalizeAttempt(_ attempt: PlaybackAttempt) throws {
        guard !attempt.id.isEmpty, !attempt.trackID.isEmpty, let reason = attempt.endReason else { return }
        let endedAt = attempt.endedAt ?? attempt.startedAt
        let day = ListeningDays.key(attempt.startedAt, calendar: .current)
        let db = try database()
        try db.transaction {
            let source = try Self.source(db)
            let updated = try db.rows("""
                UPDATE playback_attempts SET ended_at=?, listened_seconds=?, end_reason=?
                WHERE id=? AND end_reason IS NULL RETURNING id
                """, values: [.text(Self.timestamp(endedAt)), .integer(Int64(attempt.listenedSeconds)),
                              .text(reason.rawValue), .text(attempt.id)])
            if updated.isEmpty {
                // Already finalized: a duplicate message is a no-op.
                guard try db.rows("SELECT 1 FROM playback_attempts WHERE id=?", values: [.text(attempt.id)]).isEmpty else { return }
                // A dropped start write must still contribute one attempt.
                try db.run("""
                    INSERT INTO playback_attempts (id,source_device_id,track_id,started_at,ended_at,start_position_seconds,listened_seconds,end_reason)
                    VALUES (?,?,?,?,?,?,?,?)
                    """, values: [.text(attempt.id), .text(source), .text(attempt.trackID), .text(Self.timestamp(attempt.startedAt)),
                                  .text(Self.timestamp(endedAt)), .real(attempt.startPositionSeconds),
                                  .integer(Int64(attempt.listenedSeconds)), .text(reason.rawValue)])
                try Self.countAttempt(db, source: source, day: day)
            }
            // `reason` is a closed enum; its raw value names a fixed column.
            try db.run("""
                INSERT INTO daily_playback_attempt_stats (source_device_id,local_date,\(reason.rawValue),listened_seconds)
                VALUES (?,?,1,?) ON CONFLICT(source_device_id,local_date) DO UPDATE SET
                \(reason.rawValue)=\(reason.rawValue)+1, listened_seconds=listened_seconds+excluded.listened_seconds
                """, values: [.text(source), .text(day), .integer(Int64(attempt.listenedSeconds))])
        }
    }

    func incrementPlayCount(trackID: String) throws {
        try database().run("UPDATE tracks SET play_count=play_count+1, updated_at=? WHERE id=?",
                           values: [.text(Self.timestamp()), .text(trackID)])
    }

    func recoverOpenAttempts() throws {
        let calendar = Calendar.current
        let parser = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        let db = try database()
        try db.transaction {
            let open = try db.rows("""
                UPDATE playback_attempts SET ended_at=started_at, listened_seconds=0, end_reason='stopped'
                WHERE end_reason IS NULL RETURNING source_device_id, started_at
                """)
            for row in open {
                let started = (try? parser.parse(row["started_at"]!.string)) ?? Date()
                try db.run("""
                    INSERT INTO daily_playback_attempt_stats (source_device_id,local_date,stopped) VALUES (?,?,1)
                    ON CONFLICT(source_device_id,local_date) DO UPDATE SET stopped=stopped+1
                    """, values: [.text(row["source_device_id"]!.string), .text(ListeningDays.key(started, calendar: calendar))])
            }
        }
    }

    func cleanupListening(before date: Date) throws {
        let cutoff = SQLiteValue.text(Self.timestamp(date))
        let db = try database()
        try db.transaction {
            try db.run("DELETE FROM listening_sessions WHERE ended_at < ?", values: [cutoff])
            try db.run("DELETE FROM playback_attempts WHERE started_at < ?", values: [cutoff])
        }
    }

    private static func countAttempt(_ db: SQLiteConnection, source: String, day: String) throws {
        try db.run("""
            INSERT INTO daily_playback_attempt_stats (source_device_id,local_date,attempts) VALUES (?,?,1)
            ON CONFLICT(source_device_id,local_date) DO UPDATE SET attempts=attempts+1
            """, values: [.text(source), .text(day)])
    }
}

extension SQLiteStore: LastFmTrackCatalog {
    /// Fields for Last.fm submissions: first track artist and first album artist by tag order.
    func lastFmTrack(id: String) throws -> LastFmTrack? {
        guard let row = try database().rows("""
            SELECT t.title, t.duration, t.track_number, COALESCE(al.title,'') AS album_title,
                   (SELECT a.name FROM track_artists ta JOIN artists a ON a.id=ta.artist_id
                    WHERE ta.track_id=t.id ORDER BY ta.position LIMIT 1) AS artist,
                   (SELECT a.name FROM track_album_artists ta JOIN artists a ON a.id=ta.artist_id
                    WHERE ta.track_id=t.id ORDER BY ta.position LIMIT 1) AS album_artist
            FROM tracks t LEFT JOIN albums al ON al.id=t.album_id WHERE t.id=?
            """, values: [.text(id)]).first else { return nil }
        var track = Track()
        track.id = id
        track.title = row["title"]!.string
        track.duration = Int(row["duration"]!.integer)
        track.trackNumber = Int(row["track_number"]!.integer)
        track.albumTitle = row["album_title"]!.string
        if case .text(let artist) = row["artist"] { track.artists = [ArtistReference(id: "", name: artist)] }
        let albumArtist: String? = if case .text(let name) = row["album_artist"] { name } else { nil }
        return LastFmTrack(track: track, albumArtist: albumArtist)
    }
}
