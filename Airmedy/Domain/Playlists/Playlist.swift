import Foundation

nonisolated struct Playlist: Sendable, Equatable, Identifiable {
    /// System row backing Favorites artwork; its membership is derived from `Track.isFavorite`.
    static let favoritesID = "favorites"

    var id: String
    var name: String
    var description = ""
    var artworkKey: String?
    var pinnedAt: Date?
    var isSmart = false
    /// Nil for normal playlists, or when stored rules are unreadable (evaluation then fails).
    var smartConfig: SmartPlaylistConfig?
    var createdAt: Date
    var updatedAt: Date

    var isFavorites: Bool { id == Self.favoritesID }
}

nonisolated enum PlaylistError: Error, Sendable, Equatable {
    case emptyName, notFound, notSmart, smartTracksLocked, systemPlaylist
    case invalidRule, noRules, tooManyRules, invalidLimit, missingTrack, invalidRank
}

/// Change notifications shared by every window (desktop `playlist:tracks-changed` and
/// `playlist:rules-changed`, plus list-level changes the desktop store reloaded manually).
nonisolated enum PlaylistChange: Sendable, Equatable {
    case playlists
    case tracks(playlistID: String)
    case rules(playlistID: String)
}

nonisolated protocol PlaylistRepository: Sendable {
    func playlists() async throws -> [Playlist]
    func playlist(id: String) async throws -> Playlist?
    /// Inserts the row and its initial manual tracks or frozen snapshot in one transaction.
    func createPlaylist(_ playlist: Playlist, trackIDs: [String]) async throws
    func updateDetails(id: String, name: String, description: String, at date: Date) async throws
    func setArtwork(id: String, key: String?, at date: Date) async throws
    func deletePlaylist(id: String) async throws
    func togglePinned(id: String, at date: Date) async throws -> Bool
    /// Replaces rules, optionally renames, and refreshes the frozen snapshot in one transaction.
    func updateSmartRules(id: String, config: SmartPlaylistConfig, name: String?, at date: Date) async throws
    /// Stored membership in rank order; `limit` nil means all.
    func playlistTracks(id: String, limit: Int?) async throws -> [Track]
    /// Live rule evaluation; `cap` further bounds the configured limit.
    func matchingTracks(_ config: SmartPlaylistConfig, cap: Int?) async throws -> [Track]
    /// Appends after the current last rank in one transaction; existing members are ignored.
    func appendTracks(playlistID: String, trackIDs: [String]) async throws
    func removeTracks(playlistID: String, trackIDs: [String]) async throws
    /// Ranks `trackID` between neighbours (nil = playlist edge), rebalancing in the same transaction.
    func moveTrack(playlistID: String, trackID: String, after previousID: String?, before nextID: String?) async throws
    func playlistIDs(containing trackID: String) async throws -> [String]
}

/// LexoRank placement policy for ordered playlist membership.
nonisolated enum PlaylistOrdering {
    /// Desktop rebalances once a rank string grows beyond this many characters.
    static let maxRankLength = 10

    static func appended(after last: String?, count: Int) throws -> [String] {
        guard let last, !last.isEmpty else { return sequence(from: .middle, count: count) }
        guard let parsed = LexoRank(last) else { throw PlaylistError.invalidRank }
        return sequence(from: parsed.next(), count: count)
    }

    private static func sequence(from start: LexoRank, count: Int) -> [String] {
        var rank = start
        var ranks: [String] = []
        ranks.reserveCapacity(max(0, count))
        for _ in 0..<max(0, count) {
            ranks.append(rank.description)
            rank = rank.next()
        }
        return ranks
    }

    static func position(after previous: String?, before next: String?) throws -> String {
        func parse(_ text: String?) throws -> LexoRank? {
            guard let text else { return nil }
            guard let rank = LexoRank(text) else { throw PlaylistError.invalidRank }
            return rank
        }
        switch (try parse(previous), try parse(next)) {
        case (nil, nil): return LexoRank.middle.description
        case (nil, let next?): return next.previous().description
        case (let previous?, nil): return previous.next().description
        case (let previous?, let next?): return try previous.between(next).description
        }
    }

    static func needsRebalance(_ rank: String) -> Bool { rank.count > maxRankLength }

    static func rebalanced(count: Int) -> [String] { sequence(from: .middle, count: count) }
}
