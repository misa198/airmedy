import Foundation

/// Desktop `internal/app/mobilesync/service.go`: builds immutable library snapshots, serves
/// them over authenticated LAN HTTP and tracks signed mobile receipts. App-scoped; plans
/// and their manifests live in memory and are superseded at launch.
actor MobileLibrarySyncService {
    static let reconciliationTimeout: Duration = .seconds(30)
    private static let nonceTTL: TimeInterval = 300
    private static let digestWorkers = 4

    private struct Snapshot {
        let manifest: Data
        let assets: [String: MobileSyncAsset]
        let audio: [String: (path: String, folder: AccessibleFolder?)]
    }

    private final class Reconciliation: Sendable {
        let id: String
        let deviceID: String
        let expires: Date
        let signal: AsyncStream<Void>.Continuation
        let stream: AsyncStream<Void>

        init(id: String, deviceID: String, expires: Date) {
            self.id = id
            self.deviceID = deviceID
            self.expires = expires
            (stream, signal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        }
    }

    private struct ReconciliationState {
        let reconciliation: Reconciliation
        var scope: MobileSyncScope
        var artwork: [String: String] = [:]
        var changedPlaylists: Set<String> = []
        var favoriteChanges: [FavoriteChange] = []
    }

    private let repository: any MobileSyncRepository
    private let pairing: any PairingRepository
    private let keys: any PairingKeyStore
    private let crypto: any SyncCrypto
    private let broker: any SyncBroker
    private let server: any SyncHTTPServer
    private let files: any MobileSyncFiles
    private let lyrics: LyricsService
    private let now: @Sendable () -> Date
    private let makeID: @Sendable () -> String
    private let onPlaylistsChanged: @Sendable (Set<String>) async -> Void
    private let onFavoritesChanged: @Sendable ([FavoriteChange]) async -> Void
    private let report: @Sendable (String, String) -> Void

    private var port = 0
    private var plans: [String: MobileSyncPlan] = [:]
    private var snapshots: [String: Snapshot] = [:]
    private var nonces: [String: Date] = [:]
    private var reconciliations: [String: ReconciliationState] = [:]
    private var subscribedDesktop: String?
    private var starts: [String: [UUID: Task<MobileSyncPlan, Error>]] = [:]
    private var subscribers: [UUID: AsyncStream<MobileSyncPlan>.Continuation] = [:]

    init(repository: any MobileSyncRepository, pairing: any PairingRepository, keys: any PairingKeyStore,
         crypto: any SyncCrypto, broker: any SyncBroker, server: any SyncHTTPServer, files: any MobileSyncFiles,
         lyrics: LyricsService, now: @escaping @Sendable () -> Date = { Date() },
         makeID: @escaping @Sendable () -> String = { UUID().uuidString.lowercased() },
         onPlaylistsChanged: @escaping @Sendable (Set<String>) async -> Void = { _ in },
         onFavoritesChanged: @escaping @Sendable ([FavoriteChange]) async -> Void = { _ in },
         report: @escaping @Sendable (String, String) -> Void = { _, _ in }) {
        self.repository = repository
        self.pairing = pairing
        self.keys = keys
        self.crypto = crypto
        self.broker = broker
        self.server = server
        self.files = files
        self.lyrics = lyrics
        self.now = now
        self.makeID = makeID
        self.onPlaylistsChanged = onPlaylistsChanged
        self.onFavoritesChanged = onFavoritesChanged
        self.report = report
    }

    // MARK: Lifecycle

    /// HTTP plans and MQTT requests cannot survive a restart, so persisted active plans end here.
    func start() async throws {
        try await repository.supersedeAllSyncPlans(at: now())
        try await repository.clearExpiredPlaylistArtworkStaging(now: now())
    }

    func shutdown() async {
        for tasks in starts.values { for task in tasks.values { task.cancel() } }
        starts.removeAll()
        for state in reconciliations.values { state.reconciliation.signal.finish() }
        reconciliations.removeAll()
        await server.stop()
        for subscriber in subscribers.values { subscriber.finish() }
        subscribers.removeAll()
    }

    func updates() -> AsyncStream<MobileSyncPlan> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<MobileSyncPlan>.makeStream()
        subscribers[id] = continuation
        continuation.onTermination = { [weak self] _ in Task { await self?.unsubscribe(id) } }
        return stream
    }

    private func unsubscribe(_ id: UUID) { subscribers.removeValue(forKey: id) }

    private func emit(_ plan: MobileSyncPlan) {
        for subscriber in subscribers.values { subscriber.yield(plan) }
    }

    // MARK: Status and cancellation

    func status(deviceID: String) async throws -> MobileSyncPlan? {
        if let plan = plans[deviceID] { return plan }
        guard let plan = try await repository.latestSyncPlan(deviceID: deviceID) else { return nil }
        if plans[deviceID] == nil { plans[deviceID] = plan }
        return plans[deviceID]
    }

    /// Makes the active plan unavailable to the passive mobile, which keeps its mirror.
    @discardableResult
    func cancel(deviceID: String) async throws -> MobileSyncPlan? {
        guard MobilePairingPolicy.isUUID(deviceID) else { throw MobileSyncError.invalidDevice }
        starts[deviceID]?.values.forEach { $0.cancel() }
        guard let plan = try await status(deviceID: deviceID) else { return nil }
        guard plan.isActive else { return plan }
        try await repository.supersedeSyncPlans(deviceID: deviceID, at: now())
        return finish(plan, status: .superseded, completed: plan.completed)
    }

    /// Stops in-flight preparation and any active plan; an absent or terminal plan is fine.
    func cancelIfActive(deviceID: String) async {
        do { try await cancel(deviceID: deviceID) } catch {
            report("cancel mobile library sync", String(describing: error))
        }
    }

    /// Monotonic progress: an older update can never move a plan backwards.
    @discardableResult
    private func finish(_ plan: MobileSyncPlan, status: MobileSyncPlan.Status, completed: Int,
                        shortfall: MobileSyncStorageShortfall? = nil) -> MobileSyncPlan {
        if let current = plans[plan.deviceID], current.id == plan.id,
           !current.isActive || current.completed > completed { return current }
        var updated = plan
        updated.status = status
        updated.completed = completed
        updated.updatedAt = now()
        updated.storageShortfall = shortfall
        if status == .complete { updated.lastCompletedAt = updated.updatedAt }
        plans[plan.deviceID] = updated
        if status != .active { snapshots[plan.deviceID] = nil }
        emit(updated)
        return updated
    }

    // MARK: Sync

    /// Creates a fresh immutable snapshot when the user presses Sync. An unfinished identical
    /// scope is replaced by a new plan; a different scope needs `replace`.
    func sync(deviceID: String, scope requested: MobileSyncScope, host: String, replace: Bool) async throws -> MobileSyncPlan {
        guard MobilePairingPolicy.isUUID(deviceID) else { throw MobileSyncError.invalidDevice }
        guard Self.isIPAddress(host) else { throw MobileSyncError.invalidAddress }
        let id = UUID()
        let task = Task { try await self.performSync(deviceID: deviceID, requested: requested, host: host, replace: replace) }
        starts[deviceID, default: [:]][id] = task
        defer {
            starts[deviceID]?[id] = nil
            if starts[deviceID]?.isEmpty == true { starts[deviceID] = nil }
        }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    private func performSync(deviceID: String, requested: MobileSyncScope, host: String,
                             replace: Bool) async throws -> MobileSyncPlan {
        var scope = try await normalize(requested)
        guard try await pairing.trustedDevice(id: deviceID) != nil else { throw MobileSyncError.untrustedDevice }
        if let current = try await status(deviceID: deviceID), current.isActive, !current.scope.sameSelection(as: scope), !replace {
            throw MobileSyncError.replaceRequired
        }
        let (identity, privateKey) = try await credentials()
        port = try await server.start { [weak self] request in
            await self?.handle(request) ?? .error(status: 503)
        }
        try await subscribe(desktopID: identity.deviceID)
        // From the reconciliation request until the plan is announced, the mobile holds its session
        // open for the plan; tell it when none will come.
        do {
            scope = try await reconcile(deviceID: deviceID, scope: scope, host: host, identity: identity, privateKey: privateKey)
            try Task.checkCancellation()
            return try await announcePlan(deviceID: deviceID, scope: scope, host: host, identity: identity,
                                          privateKey: privateKey, replace: replace)
        } catch {
            let reason: MobileSyncProtocol.AbortReason = error is CancellationError || Task.isCancelled ? .cancelled : .failed
            // Detached from this task's cancellation so a cancelled Sync still notifies the mobile.
            await Task { await self.publishAbort(deviceID: deviceID, reason: reason, identity: identity, privateKey: privateKey) }.value
            throw error
        }
    }

    private func announcePlan(deviceID: String, scope reconciled: MobileSyncScope, host: String, identity: PairingIdentity,
                              privateKey: Data, replace: Bool) async throws -> MobileSyncPlan {
        let scope = try await normalize(reconciled)
        let current = try await status(deviceID: deviceID)
        if let current, current.isActive {
            guard current.scope.sameSelection(as: scope) || replace else { throw MobileSyncError.replaceRequired }
            try await repository.supersedeSyncPlans(deviceID: deviceID, at: now())
            finish(current, status: .superseded, completed: current.completed)
        }
        var (plan, snapshot) = try await createPlan(deviceID: deviceID, scope: scope)
        plan.lastCompletedAt = current?.lastCompletedAt
        try Task.checkCancellation()
        try await repository.saveSyncPlan(plan)
        plans[deviceID] = plan
        snapshots[deviceID] = snapshot
        let issuedAt = Int64(now().timeIntervalSince1970 * 1000)
        let url = "http://\(Self.urlHost(host)):\(port)/mobile-sync/v1/plans/\(plan.id)/manifest"
        let unsigned = MobileSyncProtocol.syncRequest(planID: plan.id, desktopID: identity.deviceID, mobileID: deviceID,
                                                      manifestURL: url, manifestHash: plan.manifestHash,
                                                      issuedAt: issuedAt, signature: "")
        let signature = try crypto.sign(unsigned.data, privateKey: privateKey)
        let payload = MobileSyncProtocol.syncRequest(planID: plan.id, desktopID: identity.deviceID, mobileID: deviceID,
                                                     manifestURL: url, manifestHash: plan.manifestHash,
                                                     issuedAt: issuedAt, signature: Base64URL.encode(signature))
        try await broker.publish(topic: MobileSyncProtocol.requestTopic(desktopID: identity.deviceID, mobileID: deviceID),
                                 payload: payload.data)
        let currentPlan = plans[deviceID] ?? plan
        if currentPlan == plan { emit(plan) }
        return currentPlan
    }

    /// Best effort: a mobile that misses it keeps waiting until its own plan timeout or session loss.
    private func publishAbort(deviceID: String, reason: MobileSyncProtocol.AbortReason, identity: PairingIdentity,
                              privateKey: Data) async {
        do {
            let issuedAt = Int64(now().timeIntervalSince1970 * 1000)
            let unsigned = MobileSyncProtocol.syncAborted(desktopID: identity.deviceID, mobileID: deviceID, reason: reason,
                                                          issuedAt: issuedAt, signature: "")
            let signature = Base64URL.encode(try crypto.sign(unsigned.data, privateKey: privateKey))
            let payload = MobileSyncProtocol.syncAborted(desktopID: identity.deviceID, mobileID: deviceID, reason: reason,
                                                         issuedAt: issuedAt, signature: signature)
            try await broker.publish(topic: MobileSyncProtocol.abortTopic(desktopID: identity.deviceID, mobileID: deviceID),
                                     payload: payload.data)
        } catch {
            report("notify mobile that sync preparation stopped", String(describing: error))
        }
    }

    /// Keeps the wire scope to user-selectable playlists; Favorites and smart playlists are separate.
    private func normalize(_ scope: MobileSyncScope) async throws -> MobileSyncScope {
        var scope = scope.normalized()
        switch scope.kind {
        case .all:
            guard scope.selectedIDs.isEmpty else { throw MobileSyncError.invalidScope }
        case .playlists:
            scope.selectedIDs = try await repository.selectablePlaylistIDs(scope.selectedIDs).sorted()
        default:
            guard !scope.selectedIDs.isEmpty else { throw MobileSyncError.emptySelection }
        }
        return scope
    }

    private func credentials() async throws -> (PairingIdentity, Data) {
        guard let identity = try await pairing.pairingIdentity(), let key = try await keys.load() else {
            throw MobileSyncError.identityUnavailable
        }
        return (identity, key)
    }

    private func subscribe(desktopID: String) async throws {
        guard subscribedDesktop != desktopID else { return }
        try await broker.subscribe(MobileSyncProtocol.receiptFilter(desktopID: desktopID)) { [weak self] payload in
            Task { await self?.handleReceipt(payload) }
        }
        try await broker.subscribe(MobileSyncProtocol.reconciliationResultFilter(desktopID: desktopID)) { [weak self] payload in
            Task { await self?.handleReconciliationResult(payload) }
        }
        subscribedDesktop = desktopID
    }

    // MARK: Snapshot

    private func createPlan(deviceID: String, scope: MobileSyncScope) async throws -> (MobileSyncPlan, Snapshot) {
        let tracks = try await repository.syncTrackDocuments(scope: scope)
        let playlists = try await repository.syncPlaylistDocuments(scope: scope)
        let analysis = try await repository.syncAnalysisDocuments(trackIDs: tracks.map(\.track.id))
        let analysisEnabled = try await repository.libraryAnalysisEnabled()
        let lyricSettings = try await lyrics.settings()
        let lyricFormats = await lyrics.localFormatOrder()
        let supportsExtendedLyrics = await broker.supportsExtendedLyrics(deviceID: deviceID)
        let planID = makeID()

        var lyricDocuments: [(String, SyncJSON)] = []
        for document in tracks {
            try Task.checkCancellation()
            guard let lyric = try await lyrics.storedLyric(document.track, libraryFolder: document.folder,
                                                           settings: lyricSettings, formats: lyricFormats,
                                                           supportsExtendedLyrics: supportsExtendedLyrics) else { continue }
            lyricDocuments.append((document.track.id, Self.lyricJSON(lyric, trackID: document.track.id,
                                                                    supportsExtendedLyrics: supportsExtendedLyrics)))
        }

        var assets: [MobileSyncAsset] = []
        var audio: [String: (path: String, folder: AccessibleFolder?)] = [:]
        for (document, digest) in zip(tracks, try await digests(tracks)) {
            let id = MobileSyncAsset.audioID(document.track.id)
            assets.append(MobileSyncAsset(id: id, kind: .audio, sha256: digest.sha256, size: digest.size))
            audio[id] = (document.track.path, document.folder)
        }
        var artworkKeys = Set(tracks.flatMap(\.artworkKeys))
        for playlist in playlists { if let key = playlist.artworkKey { artworkKeys.insert(key) } }
        for key in artworkKeys.filter({ !$0.isEmpty }).sorted() {
            try Task.checkCancellation()
            guard let path = files.artworkPath(key) else { continue }
            let digest = try await files.digest(path: path, folder: nil)
            assets.append(MobileSyncAsset(id: MobileSyncAsset.artworkID(key), kind: .artwork,
                                          sha256: digest.sha256, size: digest.size))
        }

        let selected = Set(tracks.map(\.track.id))
        let playlistJSON = playlists.map { playlist in
            SyncJSON.object([("playlist", .raw(playlist.json)),
                             ("track_ids", .array(playlist.trackIDs.filter(selected.contains).map(SyncJSON.string)))])
        }
        func manifest(revision: String) -> Data {
            SyncJSON.object([
                ("version", .int(MobileSyncProtocol.version)), ("plan_id", .string(planID)), ("revision", .string(revision)),
                ("library_analysis_enabled", .bool(analysisEnabled)), ("scope", MobileSyncProtocol.scopeJSON(scope)),
                ("tracks", .array(tracks.map { .raw($0.json) })), ("playlists", .array(playlistJSON)),
                ("lyrics", .object(lyricDocuments)),
                ("analysis", .object(tracks.compactMap { document in analysis[document.track.id].map { (document.track.id, .raw($0)) } })),
                ("assets", .array(assets.map { asset in .object([
                    ("id", .string(asset.id)), ("kind", .string(asset.kind.rawValue)),
                    ("sha256", .string(asset.sha256)), ("size", .int(asset.size)),
                ]) })),
            ]).data
        }
        let revision = HexDigest.string(crypto.sha256(manifest(revision: "")))
        let body = manifest(revision: revision)
        let date = now()
        let plan = MobileSyncPlan(id: planID, deviceID: deviceID, scope: scope,
                                  manifestHash: HexDigest.string(crypto.sha256(body)), status: .active, completed: 0,
                                  total: assets.count, createdAt: date, updatedAt: date)
        let snapshot = Snapshot(manifest: body, assets: Dictionary(assets.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }),
                                audio: audio)
        return (plan, snapshot)
    }

    /// File digests reuse a persisted (size, mtime) cache and hash misses on bounded workers.
    private func digests(_ tracks: [MobileSyncTrackDocument]) async throws -> [SyncFileDigest] {
        let repository = repository
        let files = files
        return try await withThrowingTaskGroup(of: (Int, SyncFileDigest).self) { group in
            var results = [SyncFileDigest?](repeating: nil, count: tracks.count)
            var next = 0
            func add() {
                guard next < tracks.count else { return }
                let index = next
                let document = tracks[index]
                next += 1
                group.addTask {
                    let stamp = try await files.stamp(path: document.track.path, folder: document.folder)
                    if let cached = try await repository.cachedDigest(path: document.track.path, stamp: stamp) {
                        return (index, SyncFileDigest(sha256: cached, size: stamp.size))
                    }
                    let digest = try await files.digest(path: document.track.path, folder: document.folder)
                    // A file that changed while hashing is not cached under the old stamp.
                    if digest.size == stamp.size,
                       try await files.stamp(path: document.track.path, folder: document.folder) == stamp {
                        try await repository.saveDigest(path: document.track.path, stamp: stamp, sha256: digest.sha256)
                    }
                    return (index, digest)
                }
            }
            for _ in 0..<Self.digestWorkers { add() }
            while let (index, digest) = try await group.next() {
                results[index] = digest
                add()
            }
            return results.compactMap { $0 }
        }
    }

    private static func lyricJSON(_ lyric: Lyric, trackID: String, supportsExtendedLyrics: Bool) -> SyncJSON {
        let format = LyricsService.mobileSyncFormat(lyric, supportsExtendedLyrics: supportsExtendedLyrics)
        let meta: [(String, SyncJSON)] = lyric.credit.isEmpty ? [] : [("credit", .string(lyric.credit))]
        return .object([("track_id", .string(trackID)), ("content", .string(lyric.content)),
                        ("source", .string(lyric.source)),
                        ("format", .string(format?.rawValue ?? "")),
                        ("meta", .object(meta))])
    }

    // MARK: Receipts

    func handleReceipt(_ payload: Data) async {
        do { try await applyReceipt(payload) } catch {
            report("reject mobile library sync receipt", String(describing: error))
        }
    }

    private func applyReceipt(_ payload: Data) async throws {
        guard let receipt = MobileSyncProtocol.decodeReceipt(payload) else { throw MobileSyncError.invalidScope }
        guard MobilePairingPolicy.withinSkew(receipt.issuedAt, now: now()) else { throw MobileSyncError.noPlan }
        guard let device = try await pairing.trustedDevice(id: receipt.mobileID) else { throw MobileSyncError.untrustedDevice }
        guard let signature = Base64URL.decode(receipt.signature, length: 64),
              crypto.verify(signature, message: receipt.signingInput, publicKey: device.publicKey) else {
            throw MobileSyncError.untrustedDevice
        }
        guard let plan = try await status(deviceID: receipt.mobileID), plan.id == receipt.planID, plan.isActive else {
            throw MobileSyncError.noPlan
        }
        let date = now()
        if receipt.isStorageError, let required = receipt.requiredBytes, let available = receipt.availableBytes {
            try await repository.supersedeSyncPlans(deviceID: receipt.mobileID, at: date)
            finish(plan, status: .superseded, completed: plan.completed,
                   shortfall: MobileSyncStorageShortfall(requiredBytes: required, availableBytes: available))
        } else if receipt.complete {
            try await repository.completeSyncPlan(id: plan.id, at: date)
            finish(plan, status: .complete, completed: plan.total)
        } else {
            guard snapshots[receipt.mobileID]?.assets[receipt.assetID] != nil else { throw MobileSyncError.noPlan }
            let completed = try await repository.recordSyncReceipt(planID: plan.id, assetID: receipt.assetID, at: date)
            // The plan may have ended while the receipt was being stored.
            guard let current = plans[receipt.mobileID], current.id == plan.id, current.isActive else { return }
            finish(current, status: .active, completed: completed)
        }
    }

    // MARK: Playlist reconciliation

    private func reconcile(deviceID: String, scope: MobileSyncScope, host: String, identity: PairingIdentity,
                           privateKey: Data) async throws -> MobileSyncScope {
        pruneReconciliations()
        let reconciliation = Reconciliation(id: makeID(), deviceID: deviceID,
                                            expires: now().addingTimeInterval(TimeInterval(Self.reconciliationTimeout.components.seconds)))
        reconciliations[reconciliation.id] = ReconciliationState(reconciliation: reconciliation, scope: scope)
        defer { reconciliations[reconciliation.id] = nil }
        let base = "http://\(Self.urlHost(host)):\(port)/mobile-sync/v1/reconciliations/\(reconciliation.id)"
        let issuedAt = Int64(now().timeIntervalSince1970 * 1000)
        let unsigned = MobileSyncProtocol.reconciliationRequest(id: reconciliation.id, desktopID: identity.deviceID,
                                                                mobileID: deviceID, scope: scope, baseURL: base,
                                                                issuedAt: issuedAt, signature: "")
        let signature = Base64URL.encode(try crypto.sign(unsigned.data, privateKey: privateKey))
        let payload = MobileSyncProtocol.reconciliationRequest(id: reconciliation.id, desktopID: identity.deviceID,
                                                               mobileID: deviceID, scope: scope, baseURL: base,
                                                               issuedAt: issuedAt, signature: signature)
        do {
            try await broker.publish(topic: MobileSyncProtocol.reconciliationRequestTopic(desktopID: identity.deviceID, mobileID: deviceID),
                                     payload: payload.data)
            let stream = reconciliation.stream
            let received = try await withThrowingTaskGroup(of: Bool.self) { group in
                group.addTask {
                    for await _ in stream { return true }
                    return false
                }
                group.addTask {
                    try await Task.sleep(for: Self.reconciliationTimeout)
                    return false
                }
                defer { group.cancelAll() }
                return try await group.next() ?? false
            }
            try Task.checkCancellation()
            guard received else { throw MobileSyncError.reconciliationTimedOut }
        } catch {
            await clearStaging(reconciliation)
            throw error
        }
        let state = reconciliations[reconciliation.id]
        await clearStaging(reconciliation)
        if let changed = state?.changedPlaylists, !changed.isEmpty { await onPlaylistsChanged(changed) }
        if let changes = state?.favoriteChanges, !changes.isEmpty { await onFavoritesChanged(changes) }
        return state?.scope ?? scope
    }

    private func clearStaging(_ reconciliation: Reconciliation) async {
        reconciliation.signal.finish()
        do {
            try await repository.clearPlaylistArtworkStaging(reconciliationID: reconciliation.id, deviceID: reconciliation.deviceID)
        } catch {
            report("clear playlist reconciliation artwork", String(describing: error))
        }
    }

    private func pruneReconciliations() {
        let date = now()
        for (id, state) in reconciliations where state.reconciliation.expires <= date {
            state.reconciliation.signal.finish()
            reconciliations[id] = nil
        }
    }

    /// Validates a mobile's terminal result and wakes only the matching reconciliation.
    func handleReconciliationResult(_ payload: Data) async {
        guard let result = MobileSyncProtocol.decodeReconciliationResult(payload),
              MobilePairingPolicy.withinSkew(result.issuedAt, now: now()) else {
            report("reject playlist reconciliation result", "invalid")
            return
        }
        do {
            guard let device = try await pairing.trustedDevice(id: result.mobileID),
                  let signature = Base64URL.decode(result.signature, length: 64),
                  crypto.verify(signature, message: result.signingInput, publicKey: device.publicKey) else {
                report("reject playlist reconciliation result", "untrusted")
                return
            }
        } catch {
            report("reject playlist reconciliation result", String(describing: error))
            return
        }
        pruneReconciliations()
        guard let state = reconciliations[result.reconciliationID],
              state.reconciliation.deviceID == result.mobileID else { return }
        state.reconciliation.signal.yield()
    }

    // MARK: HTTP

    func handle(_ request: SyncHTTPRequest) async -> SyncHTTPResponse {
        guard let deviceID = await authorize(request) else { return .error(status: 401) }
        let parts = request.path.split(separator: "/", omittingEmptySubsequences: false).dropFirst()
            .map { String($0).removingPercentEncoding ?? String($0) }
        guard parts.count >= 5, parts[0] == "mobile-sync", parts[1] == "v1" else { return .error(status: 404) }
        if parts[2] == "reconciliations" { return await handleReconciliation(request, parts: parts, deviceID: deviceID) }
        guard parts[2] == "plans", let plan = plans[deviceID], plan.id == parts[3], plan.isActive,
              let snapshot = snapshots[deviceID] else { return .error(status: 404) }
        guard request.method == "GET" else { return .error(status: 405) }
        if parts.count == 5, parts[4] == "manifest" {
            return .data(status: 200, contentType: "application/json", headers: [("ETag", plan.manifestHash)],
                         body: snapshot.manifest)
        }
        guard parts.count == 6, parts[4] == "assets", let asset = snapshot.assets[parts[5]] else { return .error(status: 404) }
        do {
            let reader: any SyncAssetReader
            switch asset.kind {
            case .audio:
                guard let source = snapshot.audio[asset.id] else { return .error(status: 404) }
                reader = try await files.open(path: source.path, folder: source.folder)
            case .artwork:
                guard let path = files.artworkPath(String(asset.id.dropFirst("artwork:".count))) else { return .error(status: 404) }
                reader = try await files.open(path: path, folder: nil)
            }
            return .asset(headers: [("ETag", asset.sha256), ("X-Airmedy-SHA256", asset.sha256)], reader: reader)
        } catch {
            report("serve mobile sync asset", String(describing: error))
            return .error(status: 404)
        }
    }

    /// Ed25519 request signature over method, escaped path, body hash, timestamp and nonce,
    /// a five-minute window and per-device nonce replay protection.
    private func authorize(_ request: SyncHTTPRequest) async -> String? {
        guard let deviceID = request.headers["x-airmedy-mobile-id"], let timestamp = request.headers["x-airmedy-timestamp"],
              let nonce = request.headers["x-airmedy-nonce"], let signatureText = request.headers["x-airmedy-signature"],
              !deviceID.isEmpty, !nonce.isEmpty, let issued = MobileSyncProtocol.parseTimestamp(timestamp),
              abs(issued.timeIntervalSince(now())) <= MobilePairingPolicy.clockSkew,
              request.body.count <= MobileSyncProtocol.maxManifestBodies,
              let signature = Base64URL.decode(signatureText) else { return nil }
        guard let device = try? await pairing.trustedDevice(id: deviceID) else { return nil }
        let input = MobileSyncProtocol.httpSigningInput(method: request.method, path: request.path,
                                                        bodyHash: HexDigest.string(crypto.sha256(request.body)),
                                                        timestamp: timestamp, nonce: nonce)
        guard crypto.verify(signature, message: input, publicKey: device.publicKey) else { return nil }
        let date = now()
        nonces = nonces.filter { $0.value > date }
        let key = deviceID + ":" + nonce
        guard nonces[key] == nil else { return nil }
        nonces[key] = date.addingTimeInterval(Self.nonceTTL)
        return deviceID
    }

    private func handleReconciliation(_ request: SyncHTTPRequest, parts: [String], deviceID: String) async -> SyncHTTPResponse {
        pruneReconciliations()
        guard let state = reconciliations[parts[3]], state.reconciliation.deviceID == deviceID else { return .error(status: 404) }
        switch (request.method, parts.count, parts[4]) {
        case ("POST", 5, "playlist-mutations"): return await applyMutations(request.body, reconciliationID: parts[3])
        case ("POST", 5, "listening"): return await exchangeListening(request.body, reconciliationID: parts[3], deviceID: deviceID)
        case ("PUT", 6, "playlist-artwork"):
            return await stageArtwork(request, sha256: parts[5], reconciliationID: parts[3])
        default: return .error(status: 405)
        }
    }

    private func applyMutations(_ body: Data, reconciliationID: String) async -> SyncHTTPResponse {
        guard body.count <= MobileSyncProtocol.maxMutationBatch,
              let batch = MobileSyncProtocol.decodeMutationBatch(body), batch.reconciliationID == reconciliationID,
              var state = reconciliations[reconciliationID] else { return .error(status: 400) }
        state.scope = MobilePlaylistSyncPolicy.expand(state.scope, with: batch.mutations)
        reconciliations[reconciliationID] = state
        var results: [(String, PlaylistMutationStatus)] = []
        for mutation in batch.mutations {
            let status = await apply(mutation, state: state)
            results.append((mutation.mutationID, status))
        }
        return .data(status: 200, contentType: "application/json", headers: [],
                     body: MobileSyncProtocol.mutationBatchResult(reconciliationID: reconciliationID, results: results).data)
    }

    private func apply(_ mutation: PlaylistMutation, state: ReconciliationState) async -> PlaylistMutationStatus {
        let deviceID = state.reconciliation.deviceID
        guard !mutation.mutationID.isEmpty, !mutation.playlistID.isEmpty, mutation.updatedAt > 0,
              MobilePairingPolicy.isUUID(mutation.mutationID) else { return .rejected }
        do {
            if mutation.operation == "SET_FAVORITE" {
                let status = try await repository.applyFavoriteMutation(mutation, deviceID: deviceID, now: now())
                if status == .applied, let trackID = mutation.trackID, let favorite = mutation.isFavorite {
                    reconciliations[state.reconciliation.id]?.favoriteChanges.append(FavoriteChange(trackID: trackID, isFavorite: favorite))
                }
                return status
            }
            let context = PlaylistMutationContext(deviceID: deviceID, scope: state.scope,
                                                  uploadedArtwork: reconciliations[state.reconciliation.id]?.artwork ?? state.artwork,
                                                  now: now())
            let status = try await repository.applyPlaylistMutation(mutation, context: context)
            if status == .applied { reconciliations[state.reconciliation.id]?.changedPlaylists.insert(mutation.playlistID) }
            return status
        } catch {
            report("apply playlist mutation", String(describing: error))
            return .rejected
        }
    }

    private func stageArtwork(_ request: SyncHTTPRequest, sha256: String, reconciliationID: String) async -> SyncHTTPResponse {
        let mime = request.headers["content-type"]?.split(separator: ";").first.map {
            $0.trimmingCharacters(in: .whitespaces).lowercased()
        } ?? ""
        guard MobilePlaylistSyncPolicy.isSHA256(sha256), ["image/jpeg", "image/png", "image/webp"].contains(mime),
              request.body.count <= MobileSyncProtocol.maxArtwork,
              HexDigest.string(crypto.sha256(request.body)) == sha256, Self.sniffImage(request.body) == mime,
              let state = reconciliations[reconciliationID] else { return .error(status: 400) }
        do {
            let key = try await files.saveArtwork(request.body)
            try await repository.stagePlaylistArtwork(reconciliationID: reconciliationID, deviceID: state.reconciliation.deviceID,
                                                      sha256: sha256, artworkKey: key, expiresAt: state.reconciliation.expires)
            reconciliations[reconciliationID]?.artwork[sha256] = key
        } catch {
            report("stage playlist artwork", String(describing: error))
            return .error(status: 400)
        }
        return .data(status: 200, contentType: "application/json", headers: [],
                     body: SyncJSON.object([("sha256", .string(sha256))]).data)
    }

    private func exchangeListening(_ body: Data, reconciliationID: String, deviceID: String) async -> SyncHTTPResponse {
        guard let snapshot = MobileSyncProtocol.decodeListening(body) else {
            report("reject listening snapshot: malformed body (\(body.count) bytes)", "")
            return .error(status: 400)
        }
        guard snapshot.reconciliationID == reconciliationID else {
            report("reject listening snapshot: foreign reconciliation", "")
            return .error(status: 400)
        }
        guard snapshot.recordCount <= ListeningSyncSnapshot.maxRecords else {
            report("reject listening snapshot: \(snapshot.recordCount) records", "")
            return .error(status: 400)
        }
        let owned = snapshot.owned(by: deviceID)
        if let failure = owned.validationFailure(now: now()) {
            // Row positions, dates and counters only; safe for the file log.
            report("reject listening snapshot: \(failure)", "")
            return .error(status: 400)
        }
        do {
            try await repository.importListening(owned)
            let since = Calendar.current.date(byAdding: .day, value: -ListeningSyncSnapshot.rawHistoryDays, to: now()) ?? now()
            let merged = try await repository.exportListening(reconciliationID: reconciliationID, since: since)
            guard merged.recordCount <= ListeningSyncSnapshot.maxRecords else { return .error(status: 413) }
            let (_, privateKey) = try await credentials()
            let signature = try crypto.sign(MobileSyncProtocol.listeningJSON(merged, signature: "").data, privateKey: privateKey)
            return .data(status: 200, contentType: "application/json", headers: [],
                         body: MobileSyncProtocol.listeningJSON(merged, signature: Base64URL.encode(signature)).data)
        } catch {
            report("exchange listening snapshot", String(describing: error))
            return .error(status: 500)
        }
    }

    // MARK: Helpers

    static func isIPAddress(_ host: String) -> Bool {
        var v4 = in_addr()
        var v6 = in6_addr()
        return inet_pton(AF_INET, host, &v4) == 1 || inet_pton(AF_INET6, host, &v6) == 1
    }

    private static func urlHost(_ host: String) -> String { host.contains(":") ? "[\(host)]" : host }

    /// Magic-byte detection equivalent to Go `http.DetectContentType` for covers.
    static func sniffImage(_ data: Data) -> String? {
        let bytes = [UInt8](data.prefix(12))
        if bytes.starts(with: [0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return "image/png" }
        if bytes.count == 12, bytes.starts(with: Array("RIFF".utf8)), Array(bytes[8..<12]) == Array("WEBP".utf8) {
            return "image/webp"
        }
        return nil
    }
}
