import Foundation

/// Explicit lyric formats for provider results, sidecars, and format priority.
nonisolated enum LyricsFormat: String, Sendable, CaseIterable, Codable {
    case ttml = "TTML"
    case lqe = "LQE"
    case lys = "LYS"
    case yrc = "YRC"
    case qrc = "QRC"
    case spl = "SPL"
    case lrc = "LRC"
    case lyl = "LYL"
    case plainText = "PLAIN_TEXT"

    var sidecarExtension: String { self == .plainText ? "txt" : rawValue.lowercased() }

    /// SPL shares a parser with LRC on existing mobile clients.
    var mobileFormat: LyricsFormat? {
        switch self {
        case .lrc, .spl: .lrc
        case .ttml, .plainText: self
        default: nil
        }
    }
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
    static let defaultFormats = LyricsFormat.allCases
    static let `default` = LyricsPluginPreferences(providers: defaultProviders, formats: defaultFormats)

    var providers: [LyricsProviderPreference]
    var formats: [LyricsFormat]

    /// Preserves the saved order and appends missing formats in default order.
    static func completing(_ formats: [LyricsFormat]) -> [LyricsFormat] {
        var seen = Set<LyricsFormat>()
        return (formats + defaultFormats).filter { seen.insert($0).inserted }
    }

    func validate() throws {
        var seen = Set<String>()
        for provider in providers {
            guard LuaPluginID.isValid(provider.id), seen.insert(provider.id).inserted else {
                throw LyricsPluginError("invalid or duplicate lyrics provider \"\(provider.id)\"")
            }
        }
        guard Self.bundledProviderIDs.isSubset(of: seen) else {
            throw LyricsPluginError("bundled lyrics providers are required")
        }
        guard formats == Self.completing(formats) else {
            throw LyricsPluginError("each lyrics format is required exactly once")
        }
    }
}

nonisolated struct LyricsPlugin: Sendable, Equatable, Identifiable {
    enum Status: String, Sendable {
        case ready, missing, invalid
    }

    var id: String
    var name: String
    var version: String?
    var homepage: String? = nil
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

    static func validate(content: String) throws {
        guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              content.utf8.count <= maxLyricBytes else {
            throw LyricsPluginError("empty or oversized lyrics")
        }
    }
}
