import Foundation

/// The desktop user's selected source set for one mobile (desktop `MobileLibrarySyncScope`).
nonisolated struct MobileSyncScope: Sendable, Equatable {
    enum Kind: String, Sendable, CaseIterable {
        case all, artists, albums, genres, playlists
    }

    var kind: Kind
    /// Empty only for `.all`; normalized scopes keep the IDs sorted.
    var selectedIDs: [String]

    static let all = MobileSyncScope(kind: .all, selectedIDs: [])

    func normalized() -> MobileSyncScope {
        MobileSyncScope(kind: kind, selectedIDs: Array(Set(selectedIDs)).sorted())
    }

    /// Order-insensitive comparison used to decide whether a press re-announces a plan.
    func sameSelection(as other: MobileSyncScope) -> Bool {
        kind == other.kind && selectedIDs.sorted() == other.selectedIDs.sorted()
    }
}

nonisolated struct MobileSyncAsset: Sendable, Equatable {
    enum Kind: String, Sendable { case audio, artwork }

    let id: String
    let kind: Kind
    let sha256: String
    let size: Int64

    static func audioID(_ trackID: String) -> String { "audio:" + trackID }
    static func artworkID(_ key: String) -> String { "artwork:" + key }
}

nonisolated struct MobileSyncStorageShortfall: Sendable, Equatable {
    let requiredBytes: Int64
    let availableBytes: Int64
}

/// One immutable snapshot announced to a mobile. Its manifest stays in memory while active.
nonisolated struct MobileSyncPlan: Sendable, Equatable, Identifiable {
    enum Status: String, Sendable { case active, complete, superseded }

    let id: String
    let deviceID: String
    let scope: MobileSyncScope
    let manifestHash: String
    var status: Status
    var completed: Int
    let total: Int
    let createdAt: Date
    var updatedAt: Date
    var lastCompletedAt: Date?
    /// Process-local only: a mobile's terminal storage receipt is never persisted.
    var storageShortfall: MobileSyncStorageShortfall?

    var isActive: Bool { status == .active }
}

nonisolated enum MobileSyncError: Error, Sendable, Equatable {
    case invalidDevice, invalidAddress, untrustedDevice, invalidScope, emptySelection
    case replaceRequired, noPlan, identityUnavailable, reconciliationTimedOut
}

// MARK: Playlist reconciliation

nonisolated enum PlaylistMutationStatus: String, Sendable, Equatable {
    case applied, duplicate, stale, rejected
    case scopeConflict = "scope-conflict"
}

/// A durable mobile playlist edit. `operation` keeps the raw wire value so an unknown
/// operation is rejected rather than dropped.
nonisolated struct PlaylistMutation: Sendable, Equatable {
    var mutationID: String
    var playlistID: String
    var operation: String
    var updatedAt: Int64
    var name: String?
    var description: String?
    var trackID: String?
    var previousTrackID: String?
    var nextTrackID: String?
    var artworkSHA256: String?
    var isFavorite: Bool?

    var isArtworkOperation: Bool { operation == "SET_ARTWORK" || operation == "REMOVE_ARTWORK" }
}

/// Scope rules of desktop `mobilesync/playlist_sync.go`.
nonisolated enum MobilePlaylistSyncPolicy {
    static func playlistInScope(_ scope: MobileSyncScope, _ id: String) -> Bool {
        switch scope.kind {
        case .all: true
        case .playlists: scope.selectedIDs.contains(id)
        default: false
        }
    }

    /// Favorites artwork is independent of the selected library scope.
    static func mutationInScope(_ scope: MobileSyncScope, _ mutation: PlaylistMutation) -> Bool {
        playlistInScope(scope, mutation.playlistID)
            || (mutation.playlistID == Playlist.favoritesID && mutation.isArtworkOperation)
    }

    /// A mobile-created playlist joins an explicit playlist scope before its following
    /// mutations apply and before the plan is built.
    static func expand(_ scope: MobileSyncScope, with mutations: [PlaylistMutation]) -> MobileSyncScope {
        guard scope.kind == .playlists else { return scope }
        var selected = Set(scope.selectedIDs)
        for mutation in mutations where mutation.operation == "CREATE"
            && MobilePairingPolicy.isUUID(mutation.playlistID) && mutation.playlistID != Playlist.favoritesID
            && !(mutation.name ?? "").isEmpty {
            selected.insert(mutation.playlistID)
        }
        return MobileSyncScope(kind: .playlists, selectedIDs: selected.sorted())
    }

    static func isSHA256(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

// MARK: Listening reconciliation

nonisolated struct ListeningSyncSession: Sendable, Equatable {
    var id: String
    var sourceDeviceID: String
    var trackID: String
    var startedAt: Int64
    var endedAt: Int64
    var listenedSeconds: Int
    var qualifiedPlay: Bool
}

nonisolated struct ListeningSyncAttempt: Sendable, Equatable {
    var id: String
    var sourceDeviceID: String
    var trackID: String
    var startedAt: Int64
    var endedAt: Int64
    var startPositionMS: Int64
    var listenedSeconds: Int
    var endReason: String
}

nonisolated struct DailyTrackListeningStat: Sendable, Equatable {
    var sourceDeviceID: String
    var localDate: String
    var trackID: String
    var listenedSeconds: Int
    var playCount: Int
}

nonisolated struct DailyPlaybackAttemptStat: Sendable, Equatable {
    var sourceDeviceID: String
    var localDate: String
    var attempts: Int
    var completed: Int
    var skipped: Int
    var stopped: Int
    var listenedSeconds: Int
}

/// Device-wide listening history exchanged during reconciliation (desktop `ListeningSyncSnapshot`).
nonisolated struct ListeningSyncSnapshot: Sendable, Equatable {
    static let maxRecords = 200_000
    static let rawHistoryDays = 180

    var reconciliationID: String
    var sessions: [ListeningSyncSession] = []
    var attempts: [ListeningSyncAttempt] = []
    var dailyTracks: [DailyTrackListeningStat] = []
    var dailyAttempts: [DailyPlaybackAttemptStat] = []

    var recordCount: Int { sessions.count + attempts.count + dailyTracks.count + dailyAttempts.count }

    /// The desktop is the hub: a mobile may only contribute rows it owns.
    func owned(by deviceID: String) -> ListeningSyncSnapshot {
        ListeningSyncSnapshot(reconciliationID: reconciliationID,
                              sessions: sessions.filter { $0.sourceDeviceID == deviceID },
                              attempts: attempts.filter { $0.sourceDeviceID == deviceID },
                              dailyTracks: dailyTracks.filter { $0.sourceDeviceID == deviceID },
                              dailyAttempts: dailyAttempts.filter { $0.sourceDeviceID == deviceID })
    }

    /// Desktop `validListeningSnapshot`.
    func isValid(now: Date) -> Bool { validationFailure(now: now) == nil }

    /// The first rule a row breaks, naming the row without its contents, or `nil` when valid.
    func validationFailure(now: Date) -> String? {
        let maxCounter = 1_000_000_000
        let latest = Int64((now.timeIntervalSince1970 + 300) * 1000)
        func counter(_ value: Int) -> Bool { value >= 0 && value <= maxCounter }
        func id(_ value: String) -> Bool { !value.isEmpty && value.utf8.count <= 128 }
        func date(_ value: String) -> Bool {
            value.wholeMatch(of: #/\d{4}-(?:0[1-9]|1[0-2])-(?:0[1-9]|[12]\d|3[01])/#) != nil
        }
        func span(_ started: Int64, _ ended: Int64) -> String? {
            if started <= 0 { return "started_at \(started)" }
            if ended < started { return "ended_at \(ended) before started_at \(started)" }
            if ended > latest { return "ended_at \(ended) after now \(latest)" }
            return nil
        }
        for (index, row) in sessions.enumerated() {
            let at = "session[\(index)]"
            guard id(row.id), !row.sourceDeviceID.isEmpty, id(row.trackID) else { return "\(at): identifier" }
            if let failure = span(row.startedAt, row.endedAt) { return "\(at): \(failure)" }
            guard counter(row.listenedSeconds) else { return "\(at): listened_seconds \(row.listenedSeconds)" }
        }
        for (index, row) in attempts.enumerated() {
            let at = "attempt[\(index)]"
            guard id(row.id), !row.sourceDeviceID.isEmpty, id(row.trackID) else { return "\(at): identifier" }
            if let failure = span(row.startedAt, row.endedAt) { return "\(at): \(failure)" }
            guard counter(row.listenedSeconds) else { return "\(at): listened_seconds \(row.listenedSeconds)" }
            guard PlaybackEndReason(rawValue: row.endReason) != nil else { return "\(at): end_reason '\(row.endReason)'" }
        }
        for (index, row) in dailyTracks.enumerated() {
            let at = "daily_track[\(index)] \(row.localDate)"
            guard !row.sourceDeviceID.isEmpty, id(row.trackID) else { return "\(at): identifier" }
            guard date(row.localDate) else { return "\(at): local_date" }
            guard counter(row.listenedSeconds), counter(row.playCount) else {
                return "\(at): listened_seconds \(row.listenedSeconds), play_count \(row.playCount)"
            }
        }
        for (index, row) in dailyAttempts.enumerated() {
            let at = "daily_attempt[\(index)] \(row.localDate)"
            guard !row.sourceDeviceID.isEmpty else { return "\(at): identifier" }
            guard date(row.localDate) else { return "\(at): local_date" }
            let counts = "attempts \(row.attempts), completed \(row.completed), skipped \(row.skipped), "
                + "stopped \(row.stopped), listened_seconds \(row.listenedSeconds)"
            guard counter(row.attempts), counter(row.completed), counter(row.skipped), counter(row.stopped),
                  counter(row.listenedSeconds) else { return "\(at): \(counts)" }
            guard row.completed + row.skipped + row.stopped <= row.attempts else { return "\(at): more ended than \(counts)" }
        }
        return nil
    }
}
