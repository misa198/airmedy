import Foundation

enum InsightPeriod: CaseIterable, Sendable {
    case week, month, all

    var days: Int? {
        switch self {
        case .week: 7
        case .month: 30
        case .all: nil
        }
    }
}

enum InsightSource: Sendable {
    case all, device, desktop, other
}

struct InsightPoint: Identifiable, Equatable, Sendable {
    let date: Date
    let value: Int
    var id: Date { date }
}

struct LibraryInsight: Sendable {
    var tracks = 0
    var albums = 0
    var artists = 0
    var playlists = 0
    var bytes: Int64 = 0
    var growth: [InsightPoint] = []
    var quality: [Quality] = []

    struct Quality: Identifiable, Sendable {
        let tier: PlaybackItem.AudioQuality.Tier?
        let count: Int
        var id: PlaybackItem.AudioQuality.Tier? { tier }
    }
}

struct ListeningInsight: Sendable {
    var seconds = 0
    var plays = 0
    var completed = 0
    var skipped = 0
    var stopped = 0
    var averageSession = 0
    var streak = 0
    var change: Double?
    var hasOtherDevices = false
    var effectiveSource: InsightSource = .all
    var activity: [InsightPoint] = []
    var genres: [Genre] = []
    var artists: [Artist] = []
    var tracks: [Track] = []

    struct Genre: Identifiable, Sendable {
        let name: String?
        let seconds: Int
        var id: String? { name }
    }

    struct Artist: Identifiable, Sendable {
        let id: String
        let name: String
        let artworkURL: URL?
        let seconds: Int
    }

    struct Track: Identifiable, Sendable {
        let track: LibraryDetailTrack
        let seconds: Int
        let plays: Int
        var id: String { track.id }
    }
}
