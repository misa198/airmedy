import Foundation

nonisolated protocol MusicBrainzCache: Sendable {
    func musicBrainzPayload(key: String, now: Date) async throws -> Data?
    func saveMusicBrainzPayload(_ payload: Data, key: String, now: Date, expiresAt: Date?) async throws
}

actor MusicBrainzService {
    private struct InFlight {
        let task: Task<Void, Never>
        var waiters: [UUID: CheckedContinuation<MusicBrainzRequest.Response, any Error>]
    }

    private let cache: any MusicBrainzCache
    private let pool: MusicBrainzRequestPool
    private let now: @Sendable () -> Date
    private let report: @Sendable (String) -> Void
    private var inFlight: [String: InFlight] = [:]
    private var closed = false

    init(cache: any MusicBrainzCache, transport: any MusicBrainzTransport,
         clock: MusicBrainzClock = .continuous, now: @escaping @Sendable () -> Date = { .now },
         report: @escaping @Sendable (String) -> Void = { _ in }) {
        self.cache = cache
        self.pool = MusicBrainzRequestPool(transport: transport, clock: clock, date: now)
        self.now = now
        self.report = report
    }

    func matchRecording(_ query: MusicBrainzRecordingQuery) async throws -> MusicBrainzMatch<MusicBrainzRecording> {
        let title = Self.words(query.title)
        let artists = query.artistNames.map(Self.words).filter { !$0.isEmpty }
        if let id = query.recordingID,
           case .recordings(let items, _) = try await response(.lookup(.recording, id: id)),
           let recording = items.first {
            let titleConflicts = !title.isEmpty && Self.normalized(title) != Self.normalized(recording.title)
            let hasCredit = !(recording.artistCredit ?? []).isEmpty
            let creditConflicts = hasCredit && (!artists.isEmpty || query.artistID != nil)
                && Self.creditRank(recording, names: artists, id: query.artistID) == 0
            return titleConflicts || creditConflicts ? .candidates(items) : .matched(recording)
        }
        let isrc = Self.words(query.isrc).filter { $0 != "-" && !$0.isWhitespace }.uppercased()
        let validISRC = isrc.utf8.count == 12 && isrc.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) }
        if validISRC,
           case .recordings(let items, let total) = try await response(.search(.recording, query: "isrc:" + isrc)),
           !items.isEmpty {
            if total == 1, let recording = items.first, !title.isEmpty,
               Self.normalized(title) == Self.normalized(recording.title),
               Self.creditRank(recording, names: artists, id: query.artistID) == 2 {
                return .matched(recording)
            }
            return .candidates(Self.ranked(items, for: query, artists: artists))
        }
        guard !title.isEmpty, !artists.isEmpty || query.artistID != nil else {
            if query.recordingID != nil || validISRC { return .notFound }
            throw MusicBrainzError.insufficientMetadata
        }
        let credit = query.artistID.map { "arid:" + $0.uuidString.lowercased() }
            ?? "(" + artists.map { "artistname:" + MusicBrainzRequest.quoted($0) }.joined(separator: " OR ") + ")"
        let search = "recording:" + MusicBrainzRequest.quoted(title) + " AND " + credit
        guard case .recordings(let items, _) = try await response(.search(.recording, query: search)),
              !items.isEmpty else { return .notFound }
        return .candidates(Self.ranked(items, for: query, artists: artists))
    }

    func matchArtist(_ query: MusicBrainzArtistQuery) async throws -> MusicBrainzMatch<MusicBrainzArtist> {
        let name = Self.words(query.name)
        if let id = query.artistID,
           case .artists(let items) = try await response(.lookup(.artist, id: id)),
           let artist = items.first {
            return name.isEmpty || Self.artistRank(artist, name: name) > 0 ? .matched(artist) : .candidates(items)
        }
        guard !name.isEmpty else {
            if query.artistID != nil { return .notFound }
            throw MusicBrainzError.insufficientMetadata
        }
        let term = MusicBrainzRequest.quoted(name)
        guard case .artists(let items) = try await response(.search(.artist, query: "artist:" + term + " OR alias:" + term)),
              !items.isEmpty else { return .notFound }
        return .candidates(items.sorted {
            let left = (Self.artistRank($0, name: name), $0.score ?? 0)
            let right = (Self.artistRank($1, name: name), $1.score ?? 0)
            return left == right ? $0.id.uuidString < $1.id.uuidString : left > right
        })
    }

    func artworkArtists(_ query: MusicBrainzArtistQuery) async throws -> [MusicBrainzArtist] {
        if let id = query.artistID {
            return try await artistWithURLRelations(id: id).map { [$0] } ?? []
        }
        let name = query.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw MusicBrainzError.insufficientMetadata }
        guard case .artists(let items) = try await response(.artistArtworkSearch(name: name)) else { return [] }
        let matches = items.prefix(5)
        let exact = matches.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        let others = matches.filter { $0.name.caseInsensitiveCompare(name) != .orderedSame }
        var seen: Set<UUID> = []
        var artists: [MusicBrainzArtist] = []
        for match in exact + others where seen.insert(match.id).inserted {
            if let artist = try await artistWithURLRelations(id: match.id) {
                artists.append(artist)
            }
        }
        return artists
    }

    private func artistWithURLRelations(id: UUID) async throws -> MusicBrainzArtist? {
        guard case .artists(let items) = try await response(.lookup(.artist, id: id, includes: "url-rels")),
              let artist = items.first else { return nil }
        guard artist.id == id else { throw MusicBrainzError.invalidResponse }
        return artist
    }

    func shutdown() async {
        closed = true
        let tasks = inFlight.values.map(\.task)
        for task in tasks { task.cancel() }
        await pool.shutdown()
        for task in tasks { await task.value }
    }

    private func response(_ request: MusicBrainzRequest) async throws -> MusicBrainzRequest.Response {
        try Task.checkCancellation()
        guard !closed else { throw CancellationError() }
        let key = request.key
        let waiterID = UUID()
        let result: MusicBrainzRequest.Response = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled, !closed else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                if inFlight[key] != nil {
                    inFlight[key]?.waiters[waiterID] = continuation
                } else {
                    let task = Task {
                        do {
                            let value = try await load(request)
                            try Task.checkCancellation()
                            finish(key, result: .success(value))
                        } catch {
                            finish(key, result: .failure(error))
                        }
                    }
                    inFlight[key] = InFlight(task: task, waiters: [waiterID: continuation])
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(key, id: waiterID) }
        }
        try Task.checkCancellation()
        return result
    }

    private func cancelWaiter(_ key: String, id: UUID) {
        inFlight[key]?.waiters.removeValue(forKey: id)?.resume(throwing: CancellationError())
    }

    private func finish(_ key: String, result: Result<MusicBrainzRequest.Response, any Error>) {
        guard let flight = inFlight.removeValue(forKey: key) else { return }
        for waiter in flight.waiters.values { waiter.resume(with: result) }
    }

    private func load(_ request: MusicBrainzRequest) async throws -> MusicBrainzRequest.Response {
        do {
            if let payload = try await cache.musicBrainzPayload(key: request.key, now: now()) {
                return try request.decode(payload, cached: true)
            }
        } catch {
            try Task.checkCancellation()
            report("Could not read MusicBrainz cache")
        }
        try Task.checkCancellation()
        let http = try await pool.send(request.url)
        let payload: Data
        let result: MusicBrainzRequest.Response
        switch http.status {
        case 200:
            payload = http.body
            result = try request.decode(payload)
        case 404 where request.isLookup:
            payload = MusicBrainzRequest.missingPayload
            result = .missing
        default:
            throw MusicBrainzError.httpStatus(http.status)
        }
        try Task.checkCancellation()
        let fetchedAt = now()
        let expiresAt = result.isEmpty ? fetchedAt.addingTimeInterval(86_400) : nil
        do {
            try await cache.saveMusicBrainzPayload(payload, key: request.key, now: fetchedAt,
                                                  expiresAt: expiresAt)
        } catch {
            try Task.checkCancellation()
            report("Could not write MusicBrainz cache")
        }
        return result
    }

    private static func words(_ value: String) -> String {
        value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func normalized(_ value: String) -> String {
        words(value).folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    private static func artistRank(_ artist: MusicBrainzArtist, name: String) -> Int {
        let name = normalized(name)
        if normalized(artist.name) == name { return 2 }
        return (artist.aliases ?? []).contains { normalized($0.name) == name } ? 1 : 0
    }

    private static func creditRank(_ recording: MusicBrainzRecording, names: [String], id: UUID?) -> Int {
        let credits = recording.artistCredit ?? []
        let includesID = id.map { id in credits.contains { $0.artist.id == id } } ?? true
        guard includesID else { return 0 }
        let names = names.map(normalized)
        if names.isEmpty { return id == nil ? 0 : 2 }
        let combined = credits.map { $0.name + $0.joinPhrase }.joined()
        if names == [normalized(combined)] { return 2 }
        let creditNames = credits.map { Set([normalized($0.name), normalized($0.artist.name)]) }
        if creditNames.count == names.count, zip(names, creditNames).allSatisfy({ $1.contains($0) }) { return 2 }
        return names.contains { name in creditNames.contains { $0.contains(name) } } || id != nil ? 1 : 0
    }

    private static func ranked(_ items: [MusicBrainzRecording], for query: MusicBrainzRecordingQuery,
                               artists: [String]) -> [MusicBrainzRecording] {
        typealias Rank = (Int, Int, Int, Double, Int)
        let title = normalized(query.title)
        let album = normalized(query.albumTitle)
        let duration = query.durationSeconds.flatMap { $0 > 0 ? Double($0) : nil }
        let ranked = items.map { item -> (item: MusicBrainzRecording, rank: Rank) in
            let titleMatches = !title.isEmpty && normalized(item.title) == title
            let albumMatches = !album.isEmpty && (item.releases ?? []).contains { normalized($0.title) == album }
            let credit = creditRank(item, names: artists, id: query.artistID)
            let difference = if let duration, let length = item.length, length > 0 {
                abs(duration - Double(length) / 1_000)
            } else {
                Double.infinity
            }
            return (item, (titleMatches ? 1 : 0, credit, albumMatches ? 1 : 0, -difference, item.score ?? 0))
        }
        return ranked.sorted { left, right in
            if left.rank == right.rank { return left.item.id.uuidString < right.item.id.uuidString }
            return left.rank > right.rank
        }.map(\.item)
    }
}
