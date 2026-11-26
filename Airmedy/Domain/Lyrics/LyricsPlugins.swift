import Foundation

/// Lyric formats provider plugins return (desktop `domain/lyrics_plugins.go`). Formats are
/// explicit in results and persistence, never inferred from a provider source string.
nonisolated enum LyricsFormat: String, Sendable, CaseIterable, Codable {
    case ttml = "TTML"
    case lrc = "LRC"
    case plainText = "PLAIN_TEXT"
}

nonisolated struct LyricsProviderPreference: Sendable, Equatable, Codable, Identifiable {
    var id: String
    var enabled: Bool
}

/// Persisted provider order/enablement and global format order. Format rank beats provider rank.
nonisolated struct LyricsPluginPreferences: Sendable, Equatable {
    static let bundledProviderIDs: Set<String> = ["lrclib", "lrc-red"]
    static let defaultProviders = [
        LyricsProviderPreference(id: "lrc-red", enabled: true),
        LyricsProviderPreference(id: "lrclib", enabled: true),
    ]
    static let defaultFormats: [LyricsFormat] = [.ttml, .lrc, .plainText]
    static let `default` = LyricsPluginPreferences(providers: defaultProviders, formats: defaultFormats)

    var providers: [LyricsProviderPreference]
    var formats: [LyricsFormat]

    /// Saved format order with any format it lacks appended in default order, so an order saved
    /// before a format existed keeps its ranking (desktop: saved orders are preserved).
    static func completing(_ formats: [LyricsFormat]) -> [LyricsFormat] {
        var seen = Set<LyricsFormat>()
        let saved = formats.filter { seen.insert($0).inserted }
        return saved + defaultFormats.filter { !seen.contains($0) }
    }

    func validate() throws {
        var seen = Set<String>()
        for provider in providers {
            guard LyricsPolicy.isValidPluginID(provider.id), seen.insert(provider.id).inserted else {
                throw LyricsPluginError("invalid or duplicate lyrics provider \"\(provider.id)\"")
            }
        }
        guard Self.bundledProviderIDs.isSubset(of: seen) else {
            throw LyricsPluginError("bundled lyrics providers are required")
        }
        guard formats.count == LyricsFormat.allCases.count, Set(formats).count == formats.count else {
            throw LyricsPluginError("all lyrics formats are required")
        }
    }
}

nonisolated struct LyricsPlugin: Sendable, Equatable, Identifiable {
    enum Status: String, Sendable {
        case ready, missing, invalid
    }

    var id: String
    var name: String
    var bundled: Bool
    var formats: [LyricsFormat] = []
    var status = Status.invalid
    var error = ""
}

/// One provider variant. `id` is the provider's optional candidate ID.
nonisolated struct LyricsSearchResult: Sendable, Equatable {
    var format: LyricsFormat
    var provider: String
    var id = ""
    var trackName = ""
    var artistName = ""
    var duration = 0
    var content: String
    var source: String
    var credit = ""
    var providerName: String?
}

/// Plugin `fetch(track)` input. ISRC is passed unchanged, `""` when unknown.
nonisolated struct LyricsTrackQuery: Sendable, Equatable {
    var title = ""
    var artist = ""
    var album = ""
    var isrc = ""
    var durationSeconds = 0
}

extension LyricsTrackQuery {
    /// Desktop `LuaProvider.Fetch`: the first credited artist, else the raw artist tag.
    nonisolated init(track: Track) {
        self.init(title: track.title, artist: track.artists.first?.name ?? track.rawArtistNames,
                  album: track.albumTitle, isrc: track.isrc, durationSeconds: track.duration)
    }
}

nonisolated struct LyricsPluginError: LocalizedError, Equatable, Sendable {
    static let timedOut = LyricsPluginError("plugin timed out")

    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

nonisolated enum LyricsPolicy {
    static let maxLyricBytes = 1 << 20

    static func isValidPluginID(_ id: String) -> Bool {
        id.wholeMatch(of: #/[a-z0-9][a-z0-9_-]{0,63}/#) != nil
    }

    static func validate(content: String) throws {
        guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              content.utf8.count <= maxLyricBytes else {
            throw LyricsPluginError("empty or oversized lyrics")
        }
    }
}
