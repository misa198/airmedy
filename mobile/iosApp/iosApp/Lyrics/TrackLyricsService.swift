import Foundation
import OSLog
import SharedLogic

extension Log {
    static let lyrics = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Airmedy", category: "Lyrics")
}

/// A track's two stored lyrics: the synced desktop document and the provider lyric chosen on
/// this device. Kotlin values are immutable, so crossing actors is safe.
struct StoredLyrics: @unchecked Sendable {
    var desktop: Lyric?
    var provider: Lyric?
}

/// Lyrics persistence the player needs. The iOS library mirror implements it.
protocol LyricsLibrary: Sendable {
    /// Nil when the track is not in the active library.
    func storedLyrics(trackID: String) throws -> StoredLyrics?
    /// Plugin lookup terms for a track in the active library.
    func lyricsQuery(trackID: String) throws -> LyricsPluginQuery?
    /// Stores a provider lyric. Without `replace`, an existing lyric wins and a track that left the
    /// library is skipped; with it, a missing track is an error (Android `saveProviderLyrics`).
    func saveProviderLyric(_ lyric: Lyric, trackID: String, replace: Bool) throws
}

/// Plugin lookup through the shared `LyricsPluginService`.
protocol LyricsLookup: Sendable {
    /// The best variant the shared parser accepts, for automatic playback lookup.
    func fetch(_ query: LyricsPluginQuery) async throws -> RawPluginLyric?
    /// Every candidate for Find Lyrics.
    func search(_ query: LyricsPluginQuery) async throws -> [RawPluginLyric]
}

struct PluginLyricsLookup: LyricsLookup, @unchecked Sendable {
    let service: LyricsPluginService

    func fetch(_ query: LyricsPluginQuery) async throws -> RawPluginLyric? {
        try await IosLyricsPlugins.shared.fetch(service: service, query: query)
    }

    func search(_ query: LyricsPluginQuery) async throws -> [RawPluginLyric] {
        try await service.search(query: query)
    }
}

/// One Find Lyrics candidate, as Android's `LyricsSearchResult`.
struct LyricsSearchResult: Identifiable, @unchecked Sendable {
    let id: Int
    let provider: String
    let trackName: String
    let artistName: String
    let durationSeconds: Int
    let lyric: Lyric
}

/// Automatic lookup, Find Lyrics search and selection (Android `AndroidLyricsService`). Plugin
/// rules stay in the shared service; this adapts the library and persists the chosen variant
/// with its explicit format and credit.
struct TrackLyricsService: Sendable {
    let library: any LyricsLibrary
    let lookup: any LyricsLookup

    func storedLyrics(trackID: String) async throws -> StoredLyrics? {
        try library.storedLyrics(trackID: trackID)
    }

    /// Looks up and stores a provider lyric unless one was stored meanwhile; returns the stored one.
    func fetch(trackID: String) async throws -> Lyric? {
        guard let query = try library.lyricsQuery(trackID: trackID),
              let raw = try await lookup.fetch(query) else { return nil }
        try Task.checkCancellation()
        try library.saveProviderLyric(IosLyricsPlugins.shared.lyric(raw: raw), trackID: trackID, replace: false)
        return try library.storedLyrics(trackID: trackID)?.provider
    }

    func search(trackID: String, title: String, artist: String) async throws -> [LyricsSearchResult] {
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        let track = try library.lyricsQuery(trackID: trackID)
            ?? LyricsPluginQuery(title: "", artist: "", album: "", isrc: "", durationSeconds: 0)
        let candidates = try await lookup.search(Self.query(track, title: title, artist: artist))
        return candidates.enumerated().map { index, candidate in
            LyricsSearchResult(id: index, provider: candidate.providerName ?? candidate.provider, trackName: candidate.title,
                               artistName: candidate.artist, durationSeconds: Int(candidate.durationSeconds),
                               lyric: IosLyricsPlugins.shared.lyric(raw: candidate))
        }
    }

    func select(_ lyric: Lyric, trackID: String) async throws {
        try library.saveProviderLyric(lyric, trackID: trackID, replace: true)
    }

    /// The entered terms; the ISRC only identifies the recording while the terms still match it.
    static func query(_ track: LyricsPluginQuery, title: String, artist: String) -> LyricsPluginQuery {
        let enteredTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let enteredArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let sameTrack = enteredTitle == track.title.trimmingCharacters(in: .whitespacesAndNewlines)
            && enteredArtist == track.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        return LyricsPluginQuery(title: enteredTitle, artist: enteredArtist, album: track.album,
                                 isrc: sameTrack ? track.isrc : "", durationSeconds: track.durationSeconds)
    }
}

// MARK: - Library mirror

extension IOSLibrarySyncStore: LyricsLibrary {
    func storedLyrics(trackID: String) throws -> StoredLyrics? {
        guard try isActiveTrack(trackID) else { return nil }
        let desktop = try database.query("""
            SELECT d.rawJson FROM sync_documents d
            INNER JOIN sync_plans p ON p.planId = d.planId
            WHERE p.active = 1 AND d.kind = 'lyric' AND d.documentKey = ? LIMIT 1
            """, .text(trackID)).first?["rawJson"]?.string.flatMap(Self.desktopLyric)
        let provider = try database.query("SELECT content, source, format, credit FROM provider_lyrics WHERE trackId = ? LIMIT 1",
                                          .text(trackID)).first.flatMap { row -> Lyric? in
            guard let content = row["content"]?.string else { return nil }
            return Lyric(content: content, source: row["source"]?.string ?? "",
                         format: row["format"]?.string.flatMap { IosLyricsPlugins.shared.format(name: $0) },
                         credit: row["credit"]?.string ?? "")
        }
        return StoredLyrics(desktop: desktop, provider: provider)
    }

    func lyricsQuery(trackID: String) throws -> LyricsPluginQuery? {
        guard let row = try database.query("""
            SELECT t.title, t.artists, t.album, t.rawJson FROM sync_tracks t
            INNER JOIN sync_plans p ON p.planId = t.planId
            WHERE p.active = 1 AND t.trackId = ? LIMIT 1
            """, .text(trackID)).first else { return nil }
        let metadata = row["rawJson"]?.string.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) } as? [String: Any]
        return Self.lyricsQuery(title: row["title"]?.string ?? "", artists: row["artists"]?.string ?? "",
                                album: row["album"]?.string ?? "", metadata: metadata)
    }

    func saveProviderLyric(_ lyric: Lyric, trackID: String, replace: Bool) throws {
        try database.transaction {
            guard try isActiveTrack(trackID) else {
                if replace { throw LyricsLibraryError.trackUnavailable }
                return
            }
            try database.execute("""
                INSERT OR \(replace ? "REPLACE" : "IGNORE") INTO provider_lyrics(trackId, content, source, format, credit)
                VALUES(?, ?, ?, ?, ?)
                """, .text(trackID), .text(lyric.content), .text(lyric.source), SQLiteValue(lyric.format?.name),
                .text(lyric.credit))
        }
    }

    private func isActiveTrack(_ trackID: String) throws -> Bool {
        try database.query("""
            SELECT 1 AS present FROM sync_tracks t INNER JOIN sync_plans p ON p.planId = t.planId
            WHERE p.active = 1 AND t.trackId = ? LIMIT 1
            """, .text(trackID)).first != nil
    }

    /// A synced desktop lyric document (`content`, `source`, `format`, `meta.credit`). An empty or
    /// unknown `format` stays untagged; a document without content is no lyric.
    static func desktopLyric(_ json: String) -> Lyric? {
        guard let document = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any],
              let content = document["content"] as? String else { return nil }
        return Lyric(content: content, source: document["source"] as? String ?? "",
                     format: (document["format"] as? String).flatMap { IosLyricsPlugins.shared.format(name: $0) },
                     credit: (document["meta"] as? [String: Any])?["credit"] as? String ?? "")
    }

    /// Android `trackLyricsQuery`: the first credited artist, the ISRC and the whole-second duration.
    static func lyricsQuery(title: String, artists: String, album: String, metadata: [String: Any]?) -> LyricsPluginQuery {
        let duration = Double(lyricsMetadataText(metadata?["duration"]))
            .flatMap { $0.isFinite && $0 >= 0 ? Int32(min($0, Double(Int32.max))) : nil } ?? 0
        return LyricsPluginQuery(
            title: title,
            artist: lyricsArtist(artists, metadata: metadata),
            album: album,
            isrc: lyricsMetadataText(metadata?["isrc"]).trimmingCharacters(in: .whitespacesAndNewlines),
            durationSeconds: duration
        )
    }

    static func lyricsArtist(_ artists: String, metadata: [String: Any]?) -> String {
        let firstArtist = (metadata?["artists"] as? [Any])?.first as? [String: Any]
        let name = lyricsMetadataText(firstArtist?["name"])
        if !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return name }
        return artists.split(separator: ",", maxSplits: 1, omittingEmptySubsequences: false).first
            .map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
    }

    private static func lyricsMetadataText(_ value: Any?) -> String {
        switch value {
        case let string as String: string
        case let number as NSNumber: number.stringValue
        default: ""
        }
    }
}

enum LyricsLibraryError: Error {
    case trackUnavailable
}
