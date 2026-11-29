import Foundation

/// Library sync, playlist reconciliation and listening wire messages (desktop
/// `internal/app/mobilesync`). Signed JSON uses the compact field order shown in the
/// sync catalog; verifiers re-encode the decoded fields with an empty `signature`.
nonisolated enum MobileSyncProtocol {
    static let version = 1
    /// Message versions this desktop accepts from a mobile; widen it when a new version ships.
    static let supportedVersions = version...version
    /// Raise to refuse sync with a broken mobile release; the pairing is kept.
    static let minimumMobileBuild = 0
    static let maxManifestBodies = 32 << 20
    static let maxMutationBatch = 512 << 10
    static let maxArtwork = 10 << 20

    static func requestTopic(desktopID: String, mobileID: String) -> String {
        "airmedy/library-sync/v1/\(desktopID)/\(mobileID)/request"
    }
    /// Ends the mobile's wait for a plan when preparation fails or is cancelled after reconciliation.
    static func abortTopic(desktopID: String, mobileID: String) -> String {
        "airmedy/library-sync/v1/\(desktopID)/\(mobileID)/aborted"
    }
    static func receiptFilter(desktopID: String) -> String { "airmedy/library-sync/v1/\(desktopID)/+/receipt" }
    static func reconciliationRequestTopic(desktopID: String, mobileID: String) -> String {
        "airmedy/playlist-sync/v1/\(desktopID)/\(mobileID)/request"
    }
    static func reconciliationResultFilter(desktopID: String) -> String { "airmedy/playlist-sync/v1/\(desktopID)/+/result" }

    // MARK: Library sync request and receipts

    static func syncRequest(planID: String, desktopID: String, mobileID: String, manifestURL: String,
                            manifestHash: String, issuedAt: Int64, signature: String) -> SyncJSON {
        .object([("version", .int(version)), ("type", .string("library.sync.request")), ("plan_id", .string(planID)),
                 ("desktop_id", .string(desktopID)), ("mobile_id", .string(mobileID)),
                 ("manifest_url", .string(manifestURL)), ("manifest_hash", .string(manifestHash)),
                 ("issued_at", .int(issuedAt)), ("signature", .string(signature))])
    }

    enum AbortReason: String, Sendable { case failed, cancelled }

    /// Signed like `library.sync.request`: the signature covers this encoding with an empty `signature`.
    static func syncAborted(desktopID: String, mobileID: String, reason: AbortReason, issuedAt: Int64,
                            signature: String) -> SyncJSON {
        .object([("version", .int(version)), ("type", .string("library.sync.aborted")),
                 ("desktop_id", .string(desktopID)), ("mobile_id", .string(mobileID)),
                 ("reason", .string(reason.rawValue)), ("issued_at", .int(issuedAt)),
                 ("signature", .string(signature))])
    }

    struct Receipt: Sendable, Equatable {
        var planID: String
        var mobileID: String
        var assetID: String
        var complete: Bool
        var errorCode: String?
        var requiredBytes: Int64?
        var availableBytes: Int64?
        var issuedAt: Int64
        var signature: String

        var isStorageError: Bool { errorCode == "insufficient_storage" }

        var signingInput: Data {
            var fields: [(String, SyncJSON)] = [
                ("version", .int(MobileSyncProtocol.version)), ("type", .string("library.sync.receipt")),
                ("plan_id", .string(planID)), ("mobile_id", .string(mobileID)), ("asset_id", .string(assetID)),
                ("complete", .bool(complete)),
            ]
            if let errorCode { fields.append(("error_code", .string(errorCode))) }
            if let requiredBytes { fields.append(("required_bytes", .int(requiredBytes))) }
            if let availableBytes { fields.append(("available_bytes", .int(availableBytes))) }
            fields += [("issued_at", .int(issuedAt)), ("signature", .string(""))]
            return SyncJSON.object(fields).data
        }
    }

    /// Desktop `HandleReceipt` shape rules; signature and timestamp are checked by the caller.
    static func decodeReceipt(_ data: Data) -> Receipt? {
        guard let json = SyncJSONObject(data, maxBytes: 16 << 10), json.int("version") == Int64(version),
              json.string("type") == "library.sync.receipt", let planID = json.string("plan_id"), !planID.isEmpty,
              let mobileID = json.string("mobile_id"), !mobileID.isEmpty, let assetID = json.string("asset_id"),
              let complete = json.bool("complete"), let issuedAt = json.int("issued_at"),
              let signature = json.string("signature") else { return nil }
        if json.has("error_code"), json.string("error_code") == nil { return nil }
        if json.has("required_bytes"), json.int("required_bytes") == nil { return nil }
        if json.has("available_bytes"), json.int("available_bytes") == nil { return nil }
        let errorCode = json.string("error_code").flatMap { $0.isEmpty ? nil : $0 }
        let receipt = Receipt(planID: planID, mobileID: mobileID, assetID: assetID, complete: complete,
                              errorCode: errorCode, requiredBytes: json.int("required_bytes"),
                              availableBytes: json.int("available_bytes"), issuedAt: issuedAt, signature: signature)
        if let errorCode {
            guard errorCode == "insufficient_storage", !complete, assetID.isEmpty,
                  let required = receipt.requiredBytes, let available = receipt.availableBytes,
                  required >= 0, available >= 0 else { return nil }
        } else {
            guard receipt.requiredBytes == nil, receipt.availableBytes == nil, !(assetID.isEmpty && !complete) else { return nil }
        }
        return receipt
    }

    // MARK: Playlist reconciliation

    static func reconciliationRequest(id: String, desktopID: String, mobileID: String, scope: MobileSyncScope,
                                      baseURL: String, issuedAt: Int64, signature: String) -> SyncJSON {
        .object([("version", .int(version)), ("type", .string("playlist.sync.reconcile.request")),
                 ("reconciliation_id", .string(id)), ("desktop_id", .string(desktopID)), ("mobile_id", .string(mobileID)),
                 ("scope", scopeJSON(scope)), ("batch_url", .string(baseURL + "/playlist-mutations")),
                 ("artwork_url", .string(baseURL + "/playlist-artwork")), ("listening_url", .string(baseURL + "/listening")),
                 ("issued_at", .int(issuedAt)), ("signature", .string(signature))])
    }

    static func scopeJSON(_ scope: MobileSyncScope) -> SyncJSON {
        .object([("kind", .string(scope.kind.rawValue)), ("selected_ids", .array(scope.selectedIDs.map(SyncJSON.string)))])
    }

    struct ReconciliationResult: Sendable, Equatable {
        var reconciliationID: String
        var mobileID: String
        var results: [(String, String)]
        var issuedAt: Int64
        var signature: String

        static func == (lhs: Self, rhs: Self) -> Bool { lhs.signingInput == rhs.signingInput && lhs.signature == rhs.signature }

        var signingInput: Data {
            SyncJSON.object([
                ("version", .int(MobileSyncProtocol.version)), ("type", .string("playlist.sync.reconcile.result")),
                ("reconciliation_id", .string(reconciliationID)), ("mobile_id", .string(mobileID)),
                ("results", .array(results.map { .object([("mutation_id", .string($0.0)), ("status", .string($0.1))]) })),
                ("issued_at", .int(issuedAt)), ("signature", .string("")),
            ]).data
        }
    }

    static func decodeReconciliationResult(_ data: Data) -> ReconciliationResult? {
        guard let json = SyncJSONObject(data, maxBytes: maxMutationBatch), json.int("version") == Int64(version),
              json.string("type") == "playlist.sync.reconcile.result",
              let id = json.string("reconciliation_id"), !id.isEmpty, let mobileID = json.string("mobile_id"), !mobileID.isEmpty,
              let rows = json.objects("results"), let issuedAt = json.int("issued_at"),
              let signature = json.string("signature") else { return nil }
        var results: [(String, String)] = []
        for row in rows {
            guard let mutationID = row.string("mutation_id"), let status = row.string("status") else { return nil }
            results.append((mutationID, status))
        }
        return ReconciliationResult(reconciliationID: id, mobileID: mobileID, results: results, issuedAt: issuedAt, signature: signature)
    }

    static func decodeMutationBatch(_ data: Data) -> (reconciliationID: String, mutations: [PlaylistMutation])? {
        guard let json = SyncJSONObject(data, maxBytes: maxMutationBatch), json.int("version") == Int64(version),
              let id = json.string("reconciliation_id"), let rows = json.objects("mutations") else { return nil }
        var mutations: [PlaylistMutation] = []
        for row in rows {
            guard let mutationID = row.string("mutation_id"), let playlistID = row.string("playlist_id"),
                  let operation = row.string("operation"), let updatedAt = row.int("updated_at") else { return nil }
            let payload = row.object("payload")
            mutations.append(PlaylistMutation(
                mutationID: mutationID, playlistID: playlistID, operation: operation, updatedAt: updatedAt,
                name: payload?.string("name"), description: payload?.string("description"),
                trackID: payload?.string("track_id"), previousTrackID: payload?.string("previous_track_id"),
                nextTrackID: payload?.string("next_track_id"), artworkSHA256: payload?.string("artwork_sha256"),
                isFavorite: payload?.bool("is_favorite")))
        }
        return (id, mutations)
    }

    static func mutationBatchResult(reconciliationID: String, results: [(String, PlaylistMutationStatus)]) -> SyncJSON {
        .object([("version", .int(version)), ("reconciliation_id", .string(reconciliationID)),
                 ("results", .array(results.map { .object([("mutation_id", .string($0.0)), ("status", .string($0.1.rawValue))]) }))])
    }

    // MARK: Listening

    static func decodeListening(_ data: Data) -> ListeningSyncSnapshot? {
        guard let json = SyncJSONObject(data, maxBytes: maxManifestBodies), json.int("version") == 1,
              let id = json.string("reconciliation_id"),
              let sessions = json.objects("sessions"), let attempts = json.objects("attempts"),
              let dailyTracks = json.objects("daily_tracks"), let dailyAttempts = json.objects("daily_attempts") else { return nil }
        var snapshot = ListeningSyncSnapshot(reconciliationID: id)
        for row in sessions {
            guard let id = row.string("id"), let source = row.string("source_device_id"), let track = row.string("track_id"),
                  let started = row.int("started_at"), let ended = row.int("ended_at"),
                  let seconds = row.int("listened_seconds"), let qualified = row.bool("qualified_play") else { return nil }
            snapshot.sessions.append(ListeningSyncSession(id: id, sourceDeviceID: source, trackID: track, startedAt: started,
                                                          endedAt: ended, listenedSeconds: Int(seconds), qualifiedPlay: qualified))
        }
        for row in attempts {
            guard let id = row.string("id"), let source = row.string("source_device_id"), let track = row.string("track_id"),
                  let started = row.int("started_at"), let position = row.int("start_position_ms") else { return nil }
            snapshot.attempts.append(ListeningSyncAttempt(
                id: id, sourceDeviceID: source, trackID: track, startedAt: started, endedAt: row.int("ended_at") ?? 0,
                startPositionMS: position, listenedSeconds: Int(row.int("listened_seconds") ?? 0),
                endReason: row.string("end_reason") ?? ""))
        }
        for row in dailyTracks {
            guard let source = row.string("source_device_id"), let date = row.string("local_date"),
                  let track = row.string("track_id"), let seconds = row.int("listened_seconds"),
                  let plays = row.int("play_count") else { return nil }
            snapshot.dailyTracks.append(DailyTrackListeningStat(sourceDeviceID: source, localDate: date, trackID: track,
                                                                listenedSeconds: Int(seconds), playCount: Int(plays)))
        }
        for row in dailyAttempts {
            guard let source = row.string("source_device_id"), let date = row.string("local_date"),
                  let attempts = row.int("attempts"), let completed = row.int("completed"), let skipped = row.int("skipped"),
                  let stopped = row.int("stopped"), let seconds = row.int("listened_seconds") else { return nil }
            snapshot.dailyAttempts.append(DailyPlaybackAttemptStat(
                sourceDeviceID: source, localDate: date, attempts: Int(attempts), completed: Int(completed),
                skipped: Int(skipped), stopped: Int(stopped), listenedSeconds: Int(seconds)))
        }
        return snapshot
    }

    /// Field order of the mobile `ListeningSyncSnapshot`, which verifies by re-encoding.
    static func listeningJSON(_ snapshot: ListeningSyncSnapshot, signature: String) -> SyncJSON {
        .object([
            ("version", .int(1)), ("reconciliation_id", .string(snapshot.reconciliationID)),
            ("sessions", .array(snapshot.sessions.map { row in .object([
                ("id", .string(row.id)), ("source_device_id", .string(row.sourceDeviceID)), ("track_id", .string(row.trackID)),
                ("started_at", .int(row.startedAt)), ("ended_at", .int(row.endedAt)),
                ("listened_seconds", .int(row.listenedSeconds)), ("qualified_play", .bool(row.qualifiedPlay)),
            ]) })),
            ("attempts", .array(snapshot.attempts.map { row in .object([
                ("id", .string(row.id)), ("source_device_id", .string(row.sourceDeviceID)), ("track_id", .string(row.trackID)),
                ("started_at", .int(row.startedAt)), ("ended_at", .int(row.endedAt)),
                ("start_position_ms", .int(row.startPositionMS)), ("listened_seconds", .int(row.listenedSeconds)),
                ("end_reason", .string(row.endReason)),
            ]) })),
            ("daily_tracks", .array(snapshot.dailyTracks.map { row in .object([
                ("source_device_id", .string(row.sourceDeviceID)), ("local_date", .string(row.localDate)),
                ("track_id", .string(row.trackID)), ("listened_seconds", .int(row.listenedSeconds)),
                ("play_count", .int(row.playCount)),
            ]) })),
            ("daily_attempts", .array(snapshot.dailyAttempts.map { row in .object([
                ("source_device_id", .string(row.sourceDeviceID)), ("local_date", .string(row.localDate)),
                ("attempts", .int(row.attempts)), ("completed", .int(row.completed)), ("skipped", .int(row.skipped)),
                ("stopped", .int(row.stopped)), ("listened_seconds", .int(row.listenedSeconds)),
            ]) })),
            ("signature", .string(signature)),
        ])
    }

    // MARK: HTTP authorization

    /// `METHOD\nescaped-path\nsha256(body)\ntimestamp\nnonce`, without a trailing newline.
    static func httpSigningInput(method: String, path: String, bodyHash: String, timestamp: String, nonce: String) -> Data {
        Data([method, path, bodyHash, timestamp, nonce].joined(separator: "\n").utf8)
    }

    /// RFC 3339 with an optional fraction of up to nine digits (Go `RFC3339Nano`, Java `ISO_INSTANT`).
    static func parseTimestamp(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        guard let match = text.wholeMatch(of: #/(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2})(\.\d{1,9})?(Z|[+-]\d{2}:\d{2})/#),
              let base = formatter.date(from: String(match.output.1) + String(match.output.3)) else { return nil }
        let fraction = match.output.2.map { Double("0" + $0) ?? 0 } ?? 0
        return base.addingTimeInterval(fraction)
    }
}

/// The sync session's MQTT 3.1.1 CONNECT user name, e.g.
/// `airmedy-sync;build=13;sync=1-1;min_peer_build=0;app=1.3.0`. Unknown keys are ignored so later
/// releases can add fields without breaking older desktops.
nonisolated enum MobileSyncHello {
    static let prefix = "airmedy-sync"
    static let maxLength = 256
    static let maxAppVersion = 32

    static func encode(_ peer: MobileSyncPeerVersion) -> String {
        let app = String(peer.appVersion.filter { $0 != ";" && $0 != "=" }.prefix(maxAppVersion))
        return "\(prefix);build=\(peer.build);sync=\(peer.syncProtocols.lowerBound)-\(peer.syncProtocols.upperBound)"
            + ";min_peer_build=\(peer.minimumPeerBuild);app=\(app)"
            + (peer.supportsExtendedLyrics ? ";lyrics=extended" : "")
    }

    static func decode(_ value: String?) -> MobileSyncPeerVersion? {
        guard let value, value.utf8.count <= maxLength else { return nil }
        let parts = value.split(separator: ";", omittingEmptySubsequences: false)
        guard parts.first == Substring(prefix) else { return nil }
        var fields: [Substring: Substring] = [:]
        for part in parts.dropFirst() {
            guard let index = part.firstIndex(of: "="), index > part.startIndex else { return nil }
            guard fields.updateValue(part[part.index(after: index)...], forKey: part[..<index]) == nil else { return nil }
        }
        guard let build = fields["build"].flatMap({ Int($0) }), build >= 0,
              let sync = fields["sync"]?.split(separator: "-", omittingEmptySubsequences: false), sync.count == 2,
              let low = Int(sync[0]), let high = Int(sync[1]), low >= 1, low <= high else { return nil }
        let minimum = fields["min_peer_build"].map { Int($0) } ?? 0
        guard let minimum, minimum >= 0 else { return nil }
        let app = String(fields["app"] ?? "")
        guard app.utf8.count <= maxAppVersion, !app.contains(where: { "\0\r\n".contains($0) }) else { return nil }
        return MobileSyncPeerVersion(appVersion: app, build: build, syncProtocols: low...high,
                                     minimumPeerBuild: minimum, supportsExtendedLyrics: fields["lyrics"] == "extended")
    }
}
