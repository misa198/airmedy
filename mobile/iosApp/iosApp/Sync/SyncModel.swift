import Foundation
import Network
import Observation
import SharedLogic
import UIKit

enum LibrarySyncState: Equatable {
    case idle
    case running(planID: String? = nil, completed: Int = 0, total: Int = 0)
    case failed(message: String, requiredBytes: Int64? = nil, availableBytes: Int64? = nil)
    case completed(planID: String)

    var isRunning: Bool { if case .running = self { true } else { false } }
}

/// App-scoped owner of pairing, the desktop session and library sync on iOS.
///
/// It mirrors Android's `SyncViewModel` and sync runtime: reconnection runs only while the app
/// is active, tries the last verified route (else the QR route) once and browses DNS-SD for at
/// most 15 seconds in parallel. An open session survives 5 minutes in the background unless a
/// transfer, reconciliation or plan wait holds it. Protocol rules stay in `SharedLogic`.
@MainActor
@Observable
final class SyncModel {
    private(set) var desktop: PairedDesktop?
    private(set) var isPairing = false
    var failure: PairingFailure?
    private(set) var librarySync: LibrarySyncState = .idle
    private(set) var isAwaitingPlan = false
    private(set) var lastSyncedAt: Date?
    private(set) var libraryAnalysis = LibraryAnalysisProgress()
    private(set) var libraryRevision = 0
    private(set) var playlistRevision = 0
    private(set) var listeningRevision = 0
    /// The library mirror could not be opened; pairing still works but transfers fail.
    private(set) var storageUnavailable = false

    let session: SyncSession
    var isConnected: Bool { session.isConnected }
    var incompatibility: SyncIncompatibility? { session.incompatibility }

    @ObservationIgnored private let identity: PairingIdentityStore
    @ObservationIgnored private let bindings: ObservablePairingBindingStore
    @ObservationIgnored private let pairing: MobilePairingUseCase
    @ObservationIgnored private let discovery: TrustedDesktopDiscovery
    @ObservationIgnored private let store: IOSLibrarySyncStore?
    /// Set by the composition root; called after an individual Favorites toggle commits.
    @ObservationIgnored var onFavoriteToggled: (@MainActor (String, Bool) -> Void)?
    @ObservationIgnored private let pathMonitor = NWPathMonitor()
    @ObservationIgnored private var lastPath: NWPath?

    @ObservationIgnored private var appForeground = true
    @ObservationIgnored private var discoverySession = false
    @ObservationIgnored private var discoveryEndpoint: PairingEndpoint?
    @ObservationIgnored private var pairingTask: Task<Void, Never>?
    @ObservationIgnored private var reconnectTask: Task<Void, Never>?
    @ObservationIgnored private var discoveryWindow: Task<Void, Never>?
    @ObservationIgnored private var idleDisconnectTask: Task<Void, Never>?
    @ObservationIgnored private var syncTask: Task<Void, Never>?
    @ObservationIgnored private var reconciliationTask: Task<Void, Never>?
    @ObservationIgnored private var planWaitTask: Task<Void, Never>?
    @ObservationIgnored private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    @ObservationIgnored private let continuation: LibrarySyncContinuation
    @ObservationIgnored private var syncToken: LibrarySyncContinuation.Token?
    @ObservationIgnored private var syncStoppedInBackground = false
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    static let reconnectDebounce: Duration = .milliseconds(750)
    /// Long enough for a DNS-SD browse and resolve; bounds radio use when the Mac is away.
    static let discoveryWindow: Duration = .seconds(15)
    static let backgroundIdle: Duration = .seconds(5 * 60)
    static let awaitPlanTimeout: Duration = .seconds(10 * 60)
    static let sessionReadyTimeout: Duration = .seconds(15)

    convenience init() {
        self.init(identity: PairingIdentityStore(), session: SyncSession(), discovery: TrustedDesktopDiscovery(),
                  store: SyncModel.openStore())
    }

    init(identity: PairingIdentityStore, session: SyncSession, discovery: TrustedDesktopDiscovery, store: IOSLibrarySyncStore?,
         continuation: LibrarySyncContinuation? = nil) {
        self.identity = identity
        self.continuation = continuation ?? LibrarySyncContinuation()
        self.session = session
        self.discovery = discovery
        self.store = store
        storageUnavailable = store == nil
        bindings = ObservablePairingBindingStore(persistence: identity)
        pairing = MobilePairingUseCase(identityProvider: identity, bindingStore: bindings, transport: MQTTPairingTransport(),
                                       clock: SystemClock(), ids: UUIDGenerator())
        desktop = bindings.currentDesktop
        lastSyncedAt = identity.lastSyncedAt
        refreshLibraryAnalysis()
        wire()
        appForeground = UIApplication.shared.applicationState != .background
        requestReconnect()
    }

    static func openStore() -> IOSLibrarySyncStore? {
        do {
            return try IOSLibrarySyncStore(filesDirectory: IOSLibrarySyncStore.defaultFilesDirectory())
        } catch {
            Log.sync.error("Unable to open the library mirror: \(String(describing: error))")
            return nil
        }
    }

    // MARK: Pairing

    func acceptsPairingCode(_ raw: String) -> Bool {
        PairingQrParser.shared.parse(raw: raw) is DesktopDiscovery
    }

    func pair(_ raw: String) {
        guard desktop == nil, !isPairing else { return }
        isPairing = true
        failure = nil
        pairingTask = Task {
            do {
                let result = try await pairing.pair(qrValue: raw)
                guard !Task.isCancelled else { return }
                if let paired = result as? PairingResultPaired {
                    desktop = paired.desktop
                    requestReconnect()
                } else if let failed = result as? PairingResultFailed {
                    failure = failed.failure
                }
            } catch {
                failure = PairingFailureTransport(reason: error.localizedDescription)
            }
            isPairing = false
        }
    }

    /// Pairs from an `airmedy://pair/v2` link opened outside the scanner (copied from desktop).
    func openPairingLink(_ raw: String) {
        if !acceptsPairingCode(raw) {
            failure = PairingFailureInvalidQr(reason: "Unsupported pairing link")
        } else if desktop != nil {
            failure = PairingFailureAlreadyPaired.shared
        } else if !isPairing {
            pair(raw)
        }
    }

    func clearFailure() { failure = nil }

    func unpair() {
        guard !librarySync.isRunning else { return }
        Task {
            syncTask?.cancel()
            reconciliationTask?.cancel()
            stopAwaitingPlan()
            try? store?.clearAll()
            libraryRevision += 1
            try? await pairing.unpair()
            desktop = nil
            lastSyncedAt = nil
            librarySync = .idle
            refreshLibraryAnalysis()
            reconnectTask?.cancel()
            stopDiscovery()
            discoverySession = false
            discoveryEndpoint = nil
            session.disconnect()
        }
    }

    private func refreshLibraryAnalysis() {
        libraryAnalysis = (try? store?.libraryAnalysis()) ?? LibraryAnalysisProgress()
    }

    func recentlyAddedTracks() async throws -> [LibraryDetailTrack] {
        try await store?.recentlyAddedTracks() ?? []
    }

    func libraryInsight(_ period: InsightPeriod, now: Date) async throws -> LibraryInsight {
        try await store?.libraryInsight(period, now: now) ?? LibraryInsight()
    }

    func listeningInsight(_ period: InsightPeriod, source: InsightSource, now: Date) async throws -> ListeningInsight {
        guard let store else { return ListeningInsight() }
        let desktopID = desktop?.desktopId
        let mobileID = try await identity.identity().id
        return try await store.listeningInsight(period, source: source, mobileID: mobileID, desktopID: desktopID, now: now)
    }

    func homeTracks() async throws -> HomeTracks {
        try await store?.homeTracks() ?? HomeTracks()
    }

    func libraryTracks(includeSearchMetadata: Bool = false) async throws -> [LibraryTrack] {
        try await store?.libraryTracks(includeSearchMetadata: includeSearchMetadata) ?? []
    }

    func libraryEntities(_ kind: LibraryEntityKind) async throws -> [LibraryEntity] {
        try await store?.libraryEntities(kind) ?? []
    }

    func libraryEntityDetails(kind: LibraryEntityKind, id: String) async throws -> LibraryEntityDetails? {
        try await store?.libraryEntityDetails(kind: kind, id: id)
    }

    func libraryAlbums(albumID: String? = nil) async throws -> [LibraryAlbum] {
        guard let store else { return [] }
        return try await store.libraryAlbums(albumID: albumID)
    }

    func libraryPlaylists() async throws -> [LibraryPlaylist] {
        try await store?.libraryPlaylists() ?? []
    }

    func createPlaylist(name: String, artwork: Data?) async throws -> String {
        guard let store else { throw LibraryStoreError.playlistUnavailable }
        let id = try await store.createPlaylist(name: name, artwork: artwork)
        playlistRevision += 1
        return id
    }

    func updatePlaylist(id: String, name: String?, artwork: Data?, clearArtwork: Bool) async throws {
        guard let store else { throw LibraryStoreError.playlistUnavailable }
        try await store.updatePlaylist(id: id, name: name, artwork: artwork, clearArtwork: clearArtwork)
        playlistRevision += 1
    }

    func deletePlaylist(id: String) async throws {
        guard let store else { throw LibraryStoreError.playlistUnavailable }
        try await store.deletePlaylist(id: id)
        playlistRevision += 1
    }

    func addTracksToPlaylist(_ trackIDs: [String], playlistID: String) async throws {
        guard let store else { throw LibraryStoreError.playlistUnavailable }
        try await store.addTracksToPlaylist(trackIDs, playlistID: playlistID)
        playlistRevision += 1
    }

    func moveTrack(_ trackID: String, playlistID: String, previousTrackID: String?, nextTrackID: String?) async throws {
        guard let store else { throw LibraryStoreError.playlistUnavailable }
        try await store.moveTrack(trackID, playlistID: playlistID, previousTrackID: previousTrackID, nextTrackID: nextTrackID)
        playlistRevision += 1
    }

    func favoriteTrackIDs() async throws -> Set<String> {
        try await store?.favoriteTrackIDs() ?? []
    }

    func trackMenuContext(trackID: String) async throws -> (track: LibraryDetailTrack, isFavorite: Bool)? {
        try await store?.trackMenuContext(trackID: trackID)
    }

    func updateTrackMembership(_ trackID: String, playlistID: String, isMember: Bool) async throws {
        try await updateTrackMembership([trackID], playlistID: playlistID, isMember: isMember)
    }

    /// An individual Favorites toggle: commits locally, then notifies
    /// `onFavoriteToggled` (Last.fm love/unlove). Bulk additions stay local.
    func setFavorite(_ trackID: String, isFavorite: Bool) async throws {
        try await updateTrackMembership(trackID, playlistID: LibraryPlaylist.favoritesID, isMember: isFavorite)
        onFavoriteToggled?(trackID, isFavorite)
    }

    func updateTrackMembership(_ trackIDs: [String], playlistID: String, isMember: Bool) async throws {
        guard let store else { throw LibraryStoreError.playlistUnavailable }
        try await store.updateTrackMembership(trackIDs, playlistID: playlistID, isMember: isMember)
        playlistRevision += 1
    }

    func libraryTrackInfo(trackID: String) async throws -> LibraryTrackInfo? {
        try await store?.libraryTrackInfo(trackID: trackID)
    }

    // MARK: Lifecycle triggers

    /// Opening Sync Settings doubles as a manual reconnect.
    func onSyncScreenVisible() { requestReconnect() }

    private func onAppForeground() {
        appForeground = true
        idleDisconnectTask?.cancel()
        idleDisconnectTask = nil
        requestReconnect()
    }

    private func onAppBackground() {
        appForeground = false
        reconnectTask?.cancel()
        stopDiscovery()
        scheduleIdleDisconnect()
    }

    /// A new or changed default network: close a session bound to the old one, then reconnect.
    private func onPathUpdate(_ path: NWPath) {
        let previous = lastPath
        lastPath = path
        guard path.status == .satisfied else {
            onNetworkLost()
            return
        }
        if let previous, previous.status == .satisfied, previous.availableInterfaces.map(\.name) != path.availableInterfaces.map(\.name) {
            onNetworkLost()
        }
        requestReconnect()
    }

    /// The socket is dead even if MQTT has not noticed yet. A foreground transfer handles its own loss.
    private func onNetworkLost() {
        guard session.isConnected, !librarySync.isRunning else { return }
        Log.sync.info("Default network lost; closing the sync session")
        session.disconnect()
    }

    // MARK: Reconnection

    private var canReconnect: Bool {
        appForeground && desktop != nil && !session.isConnected && !librarySync.isRunning
    }

    /// Foreground, network and session-loss triggers arrive in bursts; reconnect once they settle.
    private func requestReconnect() {
        reconnectTask?.cancel()
        reconnectTask = Task {
            try? await Task.sleep(for: Self.reconnectDebounce)
            guard !Task.isCancelled else { return }
            await reconnect()
        }
    }

    private func reconnect() async {
        guard canReconnect, let desktop, let mobileID = try? identity.mobileID() else { return }
        let verified = try? await identity.lastVerifiedRoute(desktopId: desktop.desktopId)
        let qrRoute = desktop.host.flatMap { host in desktop.port.map { PairingEndpoint(host: host, port: $0.int32Value) } }
        guard canReconnect, self.desktop?.desktopId == desktop.desktopId else { return }
        if let route = verified ?? qrRoute {
            discoverySession = false
            discoveryEndpoint = nil
            session.connect(desktop: desktop, endpoint: route, mobileID: mobileID, reconnect: false)
        }
        discovery.start(desktop: desktop)
        discoveryWindow?.cancel()
        discoveryWindow = Task {
            try? await Task.sleep(for: Self.discoveryWindow)
            if !Task.isCancelled { stopDiscovery() }
        }
    }

    private func discovered(_ endpoint: PairingEndpoint) {
        guard canReconnect, let desktop, let mobileID = try? identity.mobileID() else { return }
        Log.sync.info("Discovered the trusted desktop via DNS-SD")
        discoverySession = true
        discoveryEndpoint = endpoint
        session.connect(desktop: desktop, endpoint: endpoint, mobileID: mobileID, reconnect: true)
    }

    private func stopDiscovery() {
        discoveryWindow?.cancel()
        discoveryWindow = nil
        discovery.stop()
        if discoverySession { session.stopReconnecting() }
    }

    // MARK: Session hold

    private var isHeld: Bool {
        librarySync.isRunning || isAwaitingPlan || reconciliationTask != nil
    }

    /// A hold pauses the idle timer; once it ends in the background, the full timeout starts again.
    private func holdChanged() {
        if isHeld {
            idleDisconnectTask?.cancel()
            idleDisconnectTask = nil
        } else if !appForeground, idleDisconnectTask == nil {
            scheduleIdleDisconnect()
        }
        IdleTimerHolds.shared.set(isHeld, for: ObjectIdentifier(self))
        if isHeld, backgroundTask == .invalid {
            backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Airmedy library sync") { [weak self] in
                MainActor.assumeIsolated { self?.endBackgroundTask() }
            }
        } else if !isHeld {
            endBackgroundTask()
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    /// Closes a background session after a while, so keep-alives stop waking the radio.
    private func scheduleIdleDisconnect() {
        idleDisconnectTask?.cancel()
        idleDisconnectTask = nil
        guard !appForeground, !isHeld else { return }
        idleDisconnectTask = Task {
            try? await Task.sleep(for: Self.backgroundIdle)
            guard !Task.isCancelled, !appForeground, !isHeld else { return }
            Log.sync.info("Closing the idle background sync session")
            stopDiscovery()
            session.disconnect()
        }
    }

    // MARK: Library sync

    private func startLibrarySync(_ payload: String) {
        guard let endpoint = session.connectedEndpoint else { return }
        guard let store else {
            librarySync = .failed(message: "Library storage is unavailable")
            return
        }
        syncTask?.cancel()
        librarySync = .running()
        stopAwaitingPlan()
        stopDiscovery()
        holdChanged()
        // Continued processing keeps the transfer alive after the screen locks or the app is left.
        let token = continuation.begin(appActive: UIApplication.shared.applicationState != .background)
        syncToken = token
        syncStoppedInBackground = false
        syncTask = Task {
            await runLibrarySync(payload: payload, endpoint: endpoint, store: store, token: token)
            continuation.end(token, success: isCompleted(librarySync))
            if syncToken == token { syncToken = nil }
            holdChanged()
            requestReconnect()
        }
    }

    /// iOS or the user stopped the continued task: cancel the transfer so it ends as interrupted
    /// instead of freezing mid-request when the app is suspended.
    private func continuationExpired(_ token: LibrarySyncContinuation.Token) {
        guard syncToken == token, librarySync.isRunning else { return }
        syncStoppedInBackground = true
        syncTask?.cancel()
    }

    private func runLibrarySync(payload: String, endpoint: PairingEndpoint, store: IOSLibrarySyncStore,
                                token: LibrarySyncContinuation.Token) async {
        guard let desktop = bindings.currentDesktop, let mobileID = try? identity.mobileID() else {
            librarySync = .failed(message: "No paired desktop")
            return
        }
        if !session.isConnected {
            session.connect(desktop: desktop, endpoint: endpoint, mobileID: mobileID, reconnect: true)
            let deadline = ContinuousClock.now + Self.sessionReadyTimeout
            while !session.isConnected, ContinuousClock.now < deadline, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
            }
            guard session.isConnected else {
                librarySync = .failed(message: "Unable to reach the desktop")
                return
            }
        }
        let session = session
        let receiptTopic = LibrarySyncProtocol.shared.receiptTopic(desktopId: desktop.desktopId, mobileId: mobileID)
        let coordinator = LibrarySyncCoordinator(
            identityProvider: identity, clock: SystemClock(),
            puller: IOSLibrarySyncPuller(identity: identity, filesDirectory: store.filesDirectory),
            store: store,
            receipts: MQTTPayloadPublisher { payload in try await session.publish(topic: receiptTopic, payload: payload) },
            progress: SyncProgressReporter { [weak self] completed, total in
                Task { @MainActor in
                    guard let self, self.librarySync.isRunning, self.syncToken == token else { return }
                    self.librarySync = .running(completed: completed, total: total)
                    self.continuation.report(token, completed: completed, total: total)
                }
            },
            capacity: SyncCapacity { store.availableBytes() },
            assetParallelism: Int32(syncDownloadParallelism))
        defer { libraryRevision += 1 }
        do {
            let result = try await coordinator.handle(payload: payload, desktop: desktop)
            if let completed = result as? LibrarySyncResultCompleted {
                Log.sync.info("Library sync completed")
                identity.markSyncCompleted()
                lastSyncedAt = identity.lastSyncedAt
                librarySync = .completed(planID: completed.planId)
                refreshLibraryAnalysis()
            } else if let failed = result as? LibrarySyncResultFailed {
                Log.sync.error("Library sync failed: \(String(describing: failed.failure))")
                let storage = failed.failure as? LibrarySyncFailureInsufficientStorage
                librarySync = .failed(message: String(describing: failed.failure), requiredBytes: storage?.requiredBytes,
                                      availableBytes: storage?.availableBytes)
            }
        } catch {
            librarySync = .failed(message: error.localizedDescription)
        }
        if syncStoppedInBackground, syncToken == token, !isCompleted(librarySync) {
            librarySync = .failed(message: "Library sync was stopped in the background")
        }
    }

    private func isCompleted(_ state: LibrarySyncState) -> Bool {
        if case .completed = state { true } else { false }
    }

    // MARK: Playlist reconciliation

    private func handleReconciliation(_ payload: String) {
        let previous = reconciliationTask
        previous?.cancel()
        reconciliationTask = Task {
            await previous?.value
            defer {
                if !Task.isCancelled {
                    reconciliationTask = nil
                    holdChanged()
                }
            }
            // Reconciliation must never borrow the session while a foreground transfer owns it.
            while librarySync.isRunning, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(250)) }
            guard !Task.isCancelled, let desktop = bindings.currentDesktop, let store,
                  let mobileID = try? identity.mobileID() else { return }
            // Reconciliation opens every desktop Sync; keep the session alive until its plan arrives.
            awaitPlan()
            let session = session
            let resultTopic = PlaylistSyncProtocol.shared.resultTopic(desktopId: desktop.desktopId, mobileId: mobileID)
            let coordinator = PlaylistReconciliationCoordinator(
                identityProvider: identity, clock: SystemClock(), store: store,
                transport: IOSPlaylistReconciliationTransport(identity: identity, store: store),
                publisher: MQTTPayloadPublisher { payload in try await session.publish(topic: resultTopic, payload: payload) })
            let outcome: PlaylistReconciliationOutcome?
            let failure: String
            do {
                outcome = try await coordinator.handle(payload: payload, desktop: desktop)
                failure = outcome.map { String(describing: $0) } ?? "no outcome"
            } catch {
                outcome = nil
                failure = String(describing: error)
            }
            listeningRevision += 1
            if let completed = outcome as? PlaylistReconciliationOutcomeCompleted {
                if !completed.results.isEmpty { playlistRevision += 1 }
            } else {
                // The desktop abandons Sync without a reconciliation result; no plan will follow.
                // Outcomes carry protocol reasons and transport errors, never credentials.
                Log.sync.notice("Playlist reconciliation did not complete: \(failure, privacy: .public)")
                stopAwaitingPlan()
            }
        }
        holdChanged()
    }

    /// Holds the session while the desktop prepares a plan. The wait ends when the plan arrives,
    /// the session drops, reconciliation fails, a signed abort arrives, or after 10 minutes.
    private func awaitPlan() {
        guard !librarySync.isRunning, session.isConnected else { return }
        isAwaitingPlan = true
        holdChanged()
        planWaitTask?.cancel()
        planWaitTask = Task {
            try? await Task.sleep(for: Self.awaitPlanTimeout)
            if !Task.isCancelled { stopAwaitingPlan() }
        }
    }

    private func stopAwaitingPlan() {
        planWaitTask?.cancel()
        planWaitTask = nil
        guard isAwaitingPlan else { return }
        isAwaitingPlan = false
        holdChanged()
    }

    private func handleAbort(_ payload: String) {
        Task {
            guard let desktop = bindings.currentDesktop else { return }
            let verifier = LibrarySyncAbortVerifier(identityProvider: identity, clock: SystemClock())
            if (try? await verifier.accepts(payload: payload, desktop: desktop))?.boolValue == true {
                Log.sync.info("Desktop stopped preparing a sync plan")
                stopAwaitingPlan()
            }
        }
    }

    // MARK: Wiring

    private func wire() {
        continuation.onExpire = { [weak self] token in self?.continuationExpired(token) }
        session.onSyncRequest = { [weak self] payload in self?.startLibrarySync(payload) }
        session.onPlaylistReconciliationRequest = { [weak self] payload in self?.handleReconciliation(payload) }
        session.onSyncAbort = { [weak self] payload in self?.handleAbort(payload) }
        session.onConnectionChange = { [weak self] connected in
            guard let self else { return }
            if connected {
                stopDiscovery()
            } else {
                if isAwaitingPlan { stopAwaitingPlan() }
                requestReconnect()
            }
        }
        session.onEndpointVerified = { [weak self] endpoint in
            guard let self, let desktop else { return }
            Task { try? await self.identity.saveVerifiedRoute(desktopId: desktop.desktopId, endpoint: endpoint) }
        }
        discovery.onEndpoint = { [weak self] endpoint in self?.discovered(endpoint) }
        discovery.onEndpointUnavailable = { [weak self] endpoint in
            guard let self, discoverySession, endpoint == discoveryEndpoint else { return }
            session.stopReconnecting()
        }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.onAppForeground() }
        })
        observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.onAppBackground() }
        })
        pathMonitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in self?.onPathUpdate(path) }
        }
        pathMonitor.start(queue: DispatchQueue(label: "me.misa198.airmedy.sync.path"))
    }
}

// MARK: Shared port adapters

/// Publishes signed receipts and reconciliation results on the live MQTT session.
final class MQTTPayloadPublisher: NSObject, LibrarySyncReceiptPublisher, PlaylistReconciliationPublisher, @unchecked Sendable {
    private let send: @Sendable (String) async throws -> Void

    init(_ send: @escaping @Sendable (String) async throws -> Void) { self.send = send }

    func publish(payload: String) async throws { try await send(payload) }
}

final class SyncProgressReporter: NSObject, LibrarySyncProgressReporter, @unchecked Sendable {
    private let onReport: @Sendable (Int, Int) -> Void

    init(_ onReport: @escaping @Sendable (Int, Int) -> Void) { self.onReport = onReport }

    func report(completed: Int32, total: Int32) { onReport(Int(completed), Int(total)) }
}

final class SyncCapacity: NSObject, LibrarySyncCapacity, @unchecked Sendable {
    private let available: @Sendable () -> Int64

    init(_ available: @escaping @Sendable () -> Int64) { self.available = available }

    func availableBytes() async throws -> KotlinLong { KotlinLong(value: available()) }
}
