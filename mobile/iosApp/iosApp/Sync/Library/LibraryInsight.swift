import Foundation

extension IOSLibrarySyncStore {
    @concurrent func libraryInsight(_ period: InsightPeriod, now: Date, calendar: Calendar = .current) async throws -> LibraryInsight {
        let dates = InsightDates(period, now: now, calendar: calendar)
        let rows = try database.query("""
            SELECT t.createdAt, t.rawJson
            FROM sync_tracks t JOIN sync_plans p ON p.planId = t.planId AND p.active = 1
            """)
        var result = LibraryInsight(tracks: rows.count)
        var albums: Set<String> = []
        var artists: Set<String> = []
        var counts: [Date: Int] = [:]
        var quality: [PlaybackItem.AudioQuality.Tier?: Int] = [:]
        let timestamp = Date.ISO8601FormatStyle()
        let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

        for row in rows {
            try Task.checkCancellation()
            let document = row["rawJson"]?.string.flatMap(jsonObject)
            if let album = document?["album"] as? [String: Any], nonBlankText(album["title"]) != nil,
               let id = nonBlankText(album["id"]) { albums.insert(id) }
            for artist in document?["artists"] as? [[String: Any]] ?? [] where nonBlankText(artist["name"]) != nil {
                if let id = nonBlankText(artist["id"]) { artists.insert(id) }
            }
            let fileSize = document?["file_size"]
            let bytes = max(0, (fileSize as? NSNumber)?.int64Value ?? (fileSize as? String).flatMap(Int64.init) ?? 0)
            result.bytes += min(bytes, Int64.max - result.bytes)
            quality[PlaybackItem.AudioQuality(document: document)?.tier, default: 0] += 1
            if let raw = row["createdAt"]?.string,
               let date = (try? timestamp.parse(raw)) ?? (try? fractional.parse(raw)) ?? dates.parse(String(raw.prefix(10))) {
                let day = dates.calendar.startOfDay(for: date)
                if period == .all {
                    if let year = dates.calendar.dateInterval(of: .year, for: day)?.start { counts[year, default: 0] += 1 }
                } else {
                    counts[day, default: 0] += 1
                }
            }
        }

        let buckets = period == .all ? counts.keys.sorted() : dates.days
        var total = counts.filter { entry in dates.start.map { entry.key < $0 } ?? false }.values.reduce(0, +)
        result.growth = buckets.map { date in
            total += counts[date, default: 0]
            return InsightPoint(date: date, value: total)
        }
        result.albums = albums.count
        result.artists = artists.count
        result.playlists = try await libraryPlaylists().count { $0.id != "favorites" }
        result.quality = [.lossy, .lossless, .hiRes, .dsd, nil].compactMap { tier in
            quality[tier].map { LibraryInsight.Quality(tier: tier, count: $0) }
        }.sorted { $0.count > $1.count }
        return result
    }

    @concurrent func listeningInsight(
        _ period: InsightPeriod, source: InsightSource, mobileID: String, desktopID: String?,
        now: Date, calendar: Calendar = .current
    ) async throws -> ListeningInsight {
        try Task.checkCancellation()
        let dates = InsightDates(period, now: now, calendar: calendar)
        let (hasOther, effectiveSource, daily, outcomes, ranked) = try database.transaction {
            let hasOther = try !database.query("""
                SELECT 1 FROM (
                    SELECT sourceDeviceId FROM daily_track_listening_stats
                    UNION ALL SELECT sourceDeviceId FROM daily_playback_attempt_stats
                ) WHERE sourceDeviceId <> ? AND sourceDeviceId <> ? LIMIT 1
                """, .text(mobileID), .text(desktopID ?? "")).isEmpty
            let effectiveSource = (source == .desktop && desktopID == nil) || (source == .other && !hasOther) ? .all : source
            let sourcePredicate: String
            let sourceArguments: [SQLiteValue]
            switch effectiveSource {
            case .all:
                sourcePredicate = "1"
                sourceArguments = []
            case .device, .desktop:
                sourcePredicate = "sourceDeviceId = ?"
                sourceArguments = [.text(effectiveSource == .device ? mobileID : desktopID ?? "")]
            case .other:
                sourcePredicate = "sourceDeviceId <> ? AND sourceDeviceId <> ?"
                sourceArguments = [.text(mobileID), .text(desktopID ?? "")]
            }
            let daily = try database.query("""
                SELECT localDate, SUM(listenedSeconds) AS seconds, SUM(playCount) AS plays
                FROM daily_track_listening_stats WHERE \(sourcePredicate)
                GROUP BY localDate ORDER BY localDate
                """, arguments: sourceArguments)
            let current = "\(sourcePredicate) AND localDate >= ?"
            let arguments = sourceArguments + [.text(dates.start.map(dates.key) ?? "")]
            let outcomes = try database.query("""
                SELECT SUM(completed) AS completed, SUM(skipped) AS skipped, SUM(stopped) AS stopped,
                    SUM(listenedSeconds) AS seconds
                FROM daily_playback_attempt_stats WHERE \(current)
                """, arguments: arguments).first ?? [:]
            let ranked = try database.query("""
                WITH listening AS (
                    SELECT trackId, SUM(listenedSeconds) AS seconds, SUM(playCount) AS plays
                    FROM daily_track_listening_stats WHERE \(current)
                    GROUP BY trackId HAVING seconds > 0 OR plays > 0
                )
                SELECT \(Self.detailTrackColumns), listening.seconds, listening.plays
                \(Self.activeDetailTrackSource)
                JOIN listening ON listening.trackId = t.trackId
                ORDER BY listening.plays DESC, listening.seconds DESC, t.title COLLATE NOCASE, t.trackId
                """, arguments: arguments)
            return (hasOther, effectiveSource, daily, outcomes, ranked)
        }

        var result = ListeningInsight(hasOtherDevices: hasOther, effectiveSource: effectiveSource)
        result.completed = outcomes["completed"]?.int ?? 0
        result.skipped = outcomes["skipped"]?.int ?? 0
        result.stopped = outcomes["stopped"]?.int ?? 0
        let ended = result.completed + result.skipped + result.stopped
        if ended > 0 { result.averageSession = (outcomes["seconds"]?.int ?? 0) / ended }

        var activity: [Date: Int] = [:]
        var activeDays: Set<Date> = []
        var previousSeconds = 0
        let previousStart = dates.start.flatMap { dates.calendar.date(byAdding: .day, value: -(period.days ?? 0), to: $0) }
        for row in daily {
            try Task.checkCancellation()
            guard let key = row["localDate"]?.string, let date = dates.parse(key) else { continue }
            let seconds = row["seconds"]?.int ?? 0
            if seconds > 0 { activeDays.insert(date) }
            if let start = dates.start, date < start {
                if let previousStart, date >= previousStart { previousSeconds += seconds }
                continue
            }
            result.seconds += seconds
            result.plays += row["plays"]?.int ?? 0
            let bucket = dates.start == nil ? dates.calendar.dateInterval(of: .month, for: date)?.start ?? date : date
            activity[bucket, default: 0] += seconds
        }
        if previousSeconds > 0 {
            result.change = Double(result.seconds - previousSeconds) / Double(previousSeconds)
        }
        var cursor = activeDays.contains(dates.today) ? dates.today : dates.yesterday
        while activeDays.contains(cursor) {
            result.streak += 1
            guard let previous = dates.calendar.date(byAdding: .day, value: -1, to: cursor) else { break }
            cursor = previous
        }
        result.activity = (period == .all ? activity.keys.sorted() : dates.days).map {
            InsightPoint(date: $0, value: activity[$0, default: 0])
        }

        var artists: [String: (name: String, seconds: Int)] = [:]
        var genres: [String: Int] = [:]
        for row in ranked {
            try Task.checkCancellation()
            let seconds = row["seconds"]?.int ?? 0
            if result.tracks.count < 50, let track = try detailTrack(row) {
                result.tracks.append(.init(track: track, seconds: seconds, plays: row["plays"]?.int ?? 0))
            }
            guard seconds > 0, let metadata = row["rawJson"]?.string.flatMap(jsonObject) else { continue }
            var seenArtists: Set<String> = []
            for entry in metadata["artists"] as? [[String: Any]] ?? [] {
                guard let id = nonBlankText(entry["id"]), let name = nonBlankText(entry["name"]),
                      seenArtists.insert(id).inserted else { continue }
                artists[id, default: (name, 0)].seconds += seconds
            }
            let names = (metadata["genres"] as? [[String: Any]] ?? []).compactMap {
                nonBlankText($0["name"]) ?? nonBlankText($0["title"])
            }
            for name in Set(names) { genres[name, default: 0] += seconds }
        }
        let sortedGenres = genres.sorted { insightRank($0.value, $0.key, $1.value, $1.key) }
        result.genres = sortedGenres.prefix(5).map { .init(name: $0.key, seconds: $0.value) }
        let otherSeconds = sortedGenres.dropFirst(5).reduce(0) { $0 + $1.value }
        if otherSeconds > 0 { result.genres.append(.init(name: nil, seconds: otherSeconds)) }
        if !artists.isEmpty {
            let entities = try await libraryEntities(.artists)
            let artwork = Dictionary(uniqueKeysWithValues: entities.compactMap { entity in
                entity.artworkURL.map { (entity.id, $0) }
            })
            result.artists = artists.sorted {
                insightRank($0.value.seconds, $0.value.name, $1.value.seconds, $1.value.name)
            }.prefix(50).map { .init(id: $0.key, name: $0.value.name, artworkURL: artwork[$0.key], seconds: $0.value.seconds) }
        }
        return result
    }
}

private func insightRank(_ lhs: Int, _ lhsName: String, _ rhs: Int, _ rhsName: String) -> Bool {
    if lhs != rhs { return lhs > rhs }
    return lhsName.localizedStandardCompare(rhsName) == .orderedAscending
}

private struct InsightDates {
    let calendar: Calendar
    let formatter: DateFormatter
    let today: Date
    let days: [Date]

    var start: Date? { days.first }
    var yesterday: Date { calendar.date(byAdding: .day, value: -1, to: today) ?? today }

    init(_ period: InsightPeriod, now: Date, calendar: Calendar) {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        self.calendar = gregorian
        let today = gregorian.startOfDay(for: now)
        self.today = today
        days = (0..<(period.days ?? 0)).reversed().compactMap { gregorian.date(byAdding: .day, value: -$0, to: today) }
        formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = gregorian
        formatter.timeZone = gregorian.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
    }

    func parse(_ key: String) -> Date? { formatter.date(from: key).map(calendar.startOfDay(for:)) }
    func key(_ date: Date) -> String { formatter.string(from: date) }
}
