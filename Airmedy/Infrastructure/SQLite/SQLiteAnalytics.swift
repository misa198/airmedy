import Foundation

extension SQLiteStore: AnalyticsRepository {
    func libraryInsights(range: ListeningRange, now: Date) throws -> LibraryInsights {
        let db = try database()
        let period = AnalyticsPeriod(range: range, now: now)
        return try db.cancellableRead {
            let summary = try db.rows("""
                SELECT COUNT(*) AS tracks, COALESCE(SUM(file_size), 0) AS bytes,
                       (SELECT COUNT(*) FROM albums) AS albums,
                       (SELECT COUNT(*) FROM artists) AS artists,
                       (SELECT COUNT(*) FROM playlists WHERE id != 'favorites') AS playlists
                FROM tracks
                """).first!
            var quality: [AnalyticsQuality: Int] = [:]
            for row in try db.rows("""
                SELECT lower(format) AS format, lower(codec) AS codec, bit_depth, sample_rate, COUNT(*) AS count
                FROM tracks GROUP BY lower(format), lower(codec), bit_depth, sample_rate
                """) {
                let kind = AnalyticsQuality.classify(format: row["format"]!.string, codec: row["codec"]!.string,
                    bitDepth: row.count("bit_depth"), sampleRate: row.count("sample_rate"))
                quality[kind, default: 0] += row.count("count")
            }
            return try LibraryInsights(tracks: summary.count("tracks"), albums: summary.count("albums"),
                artists: summary.count("artists"), playlists: summary.count("playlists"), bytes: summary["bytes"]!.integer,
                growth: libraryGrowth(db, period: period), quality: quality)
        }
    }

    private func libraryGrowth(_ db: SQLiteConnection, period: AnalyticsPeriod) throws -> [AnalyticsPoint] {
        if let start = period.start, let end = period.tomorrow {
            let bounds: [SQLiteValue] = [.text(Self.timestamp(start)), .text(Self.timestamp(end))]
            var total = try db.rows("SELECT COUNT(*) AS value FROM tracks WHERE created_at < ?", values: [bounds[0]]).first!.count("value")
            let additions = try db.rows("""
                SELECT date(created_at, 'localtime') AS day, COUNT(*) AS value
                FROM tracks WHERE created_at >= ? AND created_at < ? GROUP BY day
                """, values: bounds).analyticsCounts
            return period.days.map { day in
                total += additions[period.key(day), default: 0]
                return AnalyticsPoint(date: day, value: total)
            }
        }
        let additions = try db.rows("""
            SELECT strftime('%Y', created_at, 'localtime') AS day, COUNT(*) AS value
            FROM tracks GROUP BY day ORDER BY day
            """).analyticsCounts
        let currentYear = period.calendar.component(.year, from: period.today)
        guard let firstYear = additions.keys.compactMap({ Int($0) }).min(), firstYear <= currentYear else { return [] }
        var total = 0
        return (firstYear...currentYear).compactMap { year in
            total += additions[String(format: "%04d", year), default: 0]
            return period.calendar.date(from: DateComponents(year: year, month: 1, day: 1))
                .map { AnalyticsPoint(date: $0, value: total) }
        }
    }

    func listeningInsights(range: ListeningRange, source selection: ListeningSource, now: Date) throws -> ListeningInsights {
        let db = try database()
        let period = AnalyticsPeriod(range: range, now: now)
        let sourceID: String? = switch selection {
        case .all: nil
        case .desktop: try Self.source(db)
        case .device(let id): id
        }
        // All the statements use a single alias so the same bound filter works with joined tables.
        let source = sourceID.map { [SQLiteValue.text($0)] } ?? []
        let device = sourceID == nil ? "" : " AND d.source_device_id = ?"
        let rangeFilter = period.start.map { _ in " AND d.local_date >= ? AND d.local_date <= ?" } ?? ""
        let filter = "WHERE 1=1" + device + rangeFilter
        let args = source + (period.start.map { [.text(period.key($0)), .text(period.key(period.today))] } ?? [])
        return try db.cancellableRead {
            let summary = try db.rows("""
                SELECT COALESCE(SUM(d.listened_seconds), 0) AS seconds, COALESCE(SUM(d.play_count), 0) AS plays
                FROM daily_track_listening_stats d \(filter)
                """, values: args).first!
            let seconds = summary.count("seconds")
            let attempts = try db.rows("""
                SELECT COALESCE(SUM(d.completed), 0) AS completed, COALESCE(SUM(d.skipped), 0) AS skipped,
                       COALESCE(SUM(d.stopped), 0) AS stopped, COALESCE(SUM(d.listened_seconds), 0) AS seconds
                FROM daily_playback_attempt_stats d \(filter)
                """, values: args).first!
            let outcomes: [PlaybackEndReason: Int] = [
                .completed: attempts.count("completed"), .skipped: attempts.count("skipped"), .stopped: attempts.count("stopped")
            ]
            let finalized = outcomes.values.reduce(0, +)
            let change: Double?
            if let start = period.start, let dayCount = range.dayCount,
               let previousStart = period.calendar.date(byAdding: .day, value: -dayCount, to: start) {
                let previous = try db.rows("""
                    SELECT COALESCE(SUM(d.listened_seconds), 0) AS seconds
                    FROM daily_track_listening_stats d
                    WHERE d.local_date >= ? AND d.local_date < ? \(device)
                    """, values: [.text(period.key(previousStart)), .text(period.key(start))] + source).first!.count("seconds")
                change = previous > 0 ? Double(seconds - previous) / Double(previous) : nil
            } else {
                change = nil
            }

            let bucket = range == .all ? "substr(d.local_date, 1, 7)" : "d.local_date"
            let activityRows = try db.rows("""
                SELECT \(bucket) AS day, SUM(d.listened_seconds) AS value
                FROM daily_track_listening_stats d \(filter) GROUP BY day ORDER BY day
                """, values: args)
            let activity: [AnalyticsPoint]
            if range == .all {
                activity = activityRows.compactMap { row in
                    period.month(row["day"]!.string).map { AnalyticsPoint(date: $0, value: row.count("value")) }
                }
            } else {
                let counts = activityRows.analyticsCounts
                activity = period.days.map { AnalyticsPoint(date: $0, value: counts[period.key($0), default: 0]) }
            }
            let streakDays = try db.rows("""
                SELECT d.local_date AS day FROM daily_track_listening_stats d
                WHERE d.local_date <= ? \(device)
                GROUP BY day HAVING SUM(d.listened_seconds) > 0 ORDER BY day DESC
                """, values: [.text(period.key(period.today))] + source)
            return try ListeningInsights(seconds: seconds, plays: summary.count("plays"),
                streak: period.streak(streakDays.map { $0["day"]!.string }), change: change, activity: activity,
                outcomes: outcomes, averageSessionSeconds: finalized > 0 ? attempts.count("seconds") / finalized : nil,
                genres: analyticsGenres(db, filter: filter, args: args),
                topArtists: analyticsArtists(db, filter: filter, args: args),
                topTracks: analyticsTracks(db, filter: filter, args: args))
        }
    }

    private func analyticsGenres(_ db: SQLiteConnection, filter: String, args: [SQLiteValue]) throws -> [ListeningInsights.Genre] {
        try db.rows("""
            WITH totals AS (
                SELECT g.id, g.name, SUM(d.listened_seconds) AS seconds
                FROM daily_track_listening_stats d
                JOIN track_genres tg ON tg.track_id = d.track_id JOIN genres g ON g.id = tg.genre_id
                \(filter) GROUP BY g.id
            ), ranked AS (
                SELECT *, ROW_NUMBER() OVER (ORDER BY seconds DESC, name, id) AS rank FROM totals
            )
            SELECT id, name, seconds, rank FROM ranked WHERE rank <= 5
            UNION ALL SELECT NULL, '', SUM(seconds), 6 FROM ranked WHERE rank > 5 HAVING SUM(seconds) > 0
            ORDER BY rank
            """, values: args).map { row in
                let id: String? = if case .text(let value) = row["id"] { value } else { nil }
                return ListeningInsights.Genre(id: id, name: row["name"]!.string, seconds: row.count("seconds"))
            }
    }

    private func analyticsArtists(_ db: SQLiteConnection, filter: String, args: [SQLiteValue]) throws -> [ListeningInsights.Artist] {
        try db.rows("""
            SELECT a.id, a.name, COALESCE(a.artwork_key_manual, a.artwork_key_local, a.artwork_key_online, '') AS artwork,
                   SUM(d.listened_seconds) AS seconds
            FROM daily_track_listening_stats d
            JOIN track_artists ta ON ta.track_id = d.track_id JOIN artists a ON a.id = ta.artist_id
            \(filter) GROUP BY a.id ORDER BY seconds DESC, a.name, a.id LIMIT 50
            """, values: args).map {
                ListeningInsights.Artist(id: $0["id"]!.string, name: $0["name"]!.string,
                    artworkKey: $0["artwork"]!.string, seconds: $0.count("seconds"))
            }
    }

    private func analyticsTracks(_ db: SQLiteConnection, filter: String, args: [SQLiteValue]) throws -> [ListeningInsights.RankedTrack] {
        let rows = try db.rows("""
            SELECT t.id, SUM(d.play_count) AS plays, SUM(d.listened_seconds) AS seconds
            FROM daily_track_listening_stats d JOIN tracks t ON t.id = d.track_id
            \(filter) GROUP BY t.id ORDER BY plays DESC, seconds DESC, t.title, t.id LIMIT 50
            """, values: args)
        let ids = rows.map { $0["id"]!.string }
        let metrics = Dictionary(uniqueKeysWithValues: zip(ids, rows))
        return try playbackTracks(ids: ids).map { track in
            let row = metrics[track.id]!
            return ListeningInsights.RankedTrack(track: track, plays: row.count("plays"), seconds: row.count("seconds"))
        }
    }
}

private nonisolated struct AnalyticsPeriod {
    let calendar: Calendar
    let today: Date
    let start: Date?
    let dayCount: Int?

    init(range: ListeningRange, now: Date) {
        // Match the Gregorian day keys in the native daily aggregates and SQLite's local time.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        self.calendar = calendar
        let today = calendar.startOfDay(for: now)
        self.today = today
        dayCount = range.dayCount
        start = range.dayCount.flatMap { calendar.date(byAdding: .day, value: 1 - $0, to: today) }
    }

    var tomorrow: Date? { calendar.date(byAdding: .day, value: 1, to: today) }

    var days: [Date] {
        guard let dayCount, let start else { return [] }
        return (0..<dayCount).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
    }

    func key(_ date: Date) -> String { ListeningDays.key(date, calendar: calendar) }

    func month(_ key: String) -> Date? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 2, (1...12).contains(parts[1]) else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: 1))
    }

    func streak(_ keys: [String]) -> Int {
        let active = Set(keys)
        var day = active.contains(key(today)) ? today : calendar.date(byAdding: .day, value: -1, to: today)
        var count = 0
        while let date = day, active.contains(key(date)) {
            count += 1
            day = calendar.date(byAdding: .day, value: -1, to: date)
        }
        return count
    }
}

private extension Dictionary where Key == String, Value == SQLiteValue {
    nonisolated func count(_ column: String) -> Int { Int(self[column]!.integer) }
}

private extension Array where Element == [String: SQLiteValue] {
    nonisolated var analyticsCounts: [String: Int] {
        Dictionary(uniqueKeysWithValues: compactMap { row in
            guard case .text(let day) = row["day"] else { return nil }
            return (day, row.count("value"))
        })
    }
}
