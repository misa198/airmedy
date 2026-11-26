import Foundation

nonisolated enum ListeningRange: String, CaseIterable, Sendable {
    case sevenDays = "7d", thirtyDays = "30d", all

    var dayCount: Int? {
        switch self {
        case .sevenDays: 7
        case .thirtyDays: 30
        case .all: nil
        }
    }
}

nonisolated enum ListeningSource: Hashable, Sendable {
    case all, desktop, device(String)
}

nonisolated struct AnalyticsPoint: Sendable, Equatable, Identifiable {
    let date: Date
    let value: Int
    var id: Date { date }
}

nonisolated enum AnalyticsQuality: String, CaseIterable, Sendable {
    case lossy, lossless, hiRes = "hi_res", dsd, unknown

    static func classify(format: String, codec: String, bitDepth: Int, sampleRate: Int) -> Self {
        let format = format.lowercased()
        switch format {
        case "dsf", "dff": return .dsd
        case "mp3", "aac", "ogg", "opus": return .lossy
        case "m4a", "mp4":
            if codec.isEmpty { return .unknown }
            if codec.lowercased() != "alac" { return .lossy }
        default: break
        }
        guard ["flac", "wav", "aiff", "ape", "wv", "m4a", "mp4"].contains(format) else {
            return .unknown
        }
        return bitDepth > 16 || sampleRate > 48_000 ? .hiRes : .lossless
    }
}

nonisolated struct LibraryInsights: Sendable {
    let tracks: Int
    let albums: Int
    let artists: Int
    let playlists: Int
    let bytes: Int64
    let growth: [AnalyticsPoint]
    let quality: [AnalyticsQuality: Int]
}

nonisolated struct ListeningInsights: Sendable {
    struct Genre: Sendable, Identifiable {
        // A nil ID denotes the aggregate of the remaining genres.
        let id: String?
        let name: String
        let seconds: Int
    }

    struct Artist: Sendable, Identifiable {
        let id: String
        let name: String
        let artworkKey: String
        let seconds: Int
    }

    struct RankedTrack: Sendable, Equatable, Identifiable {
        let track: Track
        let plays: Int
        let seconds: Int
        var id: String { track.id }
    }

    let seconds: Int
    let plays: Int
    let streak: Int
    /// Relative change from the previous period, e.g. 0.25 for a 25% increase.
    let change: Double?
    let activity: [AnalyticsPoint]
    let outcomes: [PlaybackEndReason: Int]
    let averageSessionSeconds: Int?
    let genres: [Genre]
    let topArtists: [Artist]
    let topTracks: [RankedTrack]
}

nonisolated protocol AnalyticsRepository: Sendable {
    func libraryInsights(range: ListeningRange, now: Date) async throws -> LibraryInsights
    func listeningInsights(range: ListeningRange, source: ListeningSource, now: Date) async throws -> ListeningInsights
}
