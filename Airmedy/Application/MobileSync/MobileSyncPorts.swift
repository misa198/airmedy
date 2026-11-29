import Foundation

/// Ed25519, SHA-256 and randomness used by the trust protocols.
nonisolated protocol SyncCrypto: Sendable {
    func generatePrivateKey() -> Data
    func publicKey(for privateKey: Data) throws -> Data
    func sign(_ message: Data, privateKey: Data) throws -> Data
    func verify(_ signature: Data, message: Data, publicKey: Data) -> Bool
    func sha256(_ data: Data) -> Data
    func randomBytes(_ count: Int) -> Data
}

/// Holds only the desktop Ed25519 private key, separately from the public identity.
nonisolated protocol PairingKeyStore: Sendable {
    func load() async throws -> Data?
    func save(_ privateKey: Data) async throws
}

nonisolated protocol PairingRepository: Sendable {
    func pairingIdentity() async throws -> PairingIdentity?
    /// Persists the identity and adopts it as the listening source of earlier desktop rows.
    func savePairingIdentity(_ identity: PairingIdentity) async throws
    /// Updates the signing key only when no mobile still trusts the previous key.
    func replaceUnpairedPublicKey(_ key: Data, previous: PairingIdentity) async throws
    func trustedDevices() async throws -> [TrustedMobileDevice]
    func trustedDevice(id: String) async throws -> TrustedMobileDevice?
    func saveTrustedDevice(_ device: TrustedMobileDevice) async throws
    func touchTrustedDevice(id: String, at date: Date) async throws
    func deleteTrustedDevice(id: String) async throws
    func pairingPort() async throws -> Int
    func savePairingPort(_ port: Int) async throws
}

/// The embedded MQTT broker. The adapter enforces the per-client topic ACL and forwards
/// mobile publishes only to matching desktop handlers.
/// A trusted-client sync session change reported by the broker.
nonisolated enum SyncConnectionEvent: Sendable, Equatable {
    case connected(MobileSyncPeerVersion)
    case disconnected
    /// Refused before the session opened; the device must stay trusted.
    case refused(MobileSyncIncompatibility, appVersion: String?)
}

nonisolated protocol SyncBroker: Sendable {
    /// Binds `preferredPort` when non-zero, otherwise an ephemeral port.
    func start(desktopID: String, preferredPort: Int,
               onConnection: @escaping @Sendable (_ deviceID: String, _ event: SyncConnectionEvent) -> Void) async throws -> Int
    func stop() async
    func isRunning() async -> Bool
    func supportsExtendedLyrics(deviceID: String) async -> Bool
    /// Force-closes the trusted sync session of `deviceID`, if any.
    func disconnect(deviceID: String) async
    /// Closes sessions accepted on a local IPv4 address this Mac no longer has. A peer on a vanished
    /// interface sends nothing more, so waiting for its keep-alive would leave it Online for a minute.
    func closeSessions(unreachableFrom localAddresses: Set<String>) async
    func publish(topic: String, payload: Data) async throws
    /// Registers a desktop-side handler; `+` matches one topic level.
    func subscribe(_ filter: String, handler: @escaping @Sendable (Data) -> Void) async throws
}

/// LAN discovery of an already trusted desktop. The record carries only the route and an opaque
/// token; it never contains the desktop UUID, a key or authorization.
nonisolated protocol PairingAdvertiser: Sendable {
    /// Registers (or replaces) the record with the current LAN address.
    func advertise(token: String, port: Int) async throws
    func stopAdvertising() async
}

/// Host changes that affect the advertised record.
nonisolated enum LocalNetworkEvent: Sendable, Equatable {
    /// The set of usable network interfaces or addresses changed.
    case pathChanged
    case willSleep
    case didWake
}

nonisolated protocol LocalNetworkEvents: Sendable {
    func events() -> AsyncStream<LocalNetworkEvent>
}

nonisolated struct LocalNetworkAddress: Sendable, Equatable, Identifiable {
    enum Kind: String, Sendable { case ethernet, wifi, vpn, linkLocal, other }
    var id: String { ip }
    let ip: String
    let interface: String
    let kind: Kind
}

nonisolated protocol LocalNetworkAddresses: Sendable {
    func addresses() async -> [LocalNetworkAddress]
}

// MARK: Library sync transport

nonisolated struct SyncHTTPRequest: Sendable {
    let method: String
    /// The escaped request path exactly as received, without the query.
    let path: String
    /// Lowercased header names.
    let headers: [String: String]
    let body: Data
}

/// Sequential reads of one asset; the server closes it after streaming.
nonisolated protocol SyncAssetReader: Sendable {
    var size: Int64 { get }
    func read(upTo count: Int) async throws -> Data
    func close() async
}

nonisolated enum SyncHTTPResponse: Sendable {
    case data(status: Int, contentType: String, headers: [(String, String)], body: Data)
    case asset(headers: [(String, String)], reader: any SyncAssetReader)
    case error(status: Int)
}

nonisolated protocol SyncHTTPServer: Sendable {
    /// Starts once and returns the bound port; repeated calls return the same port.
    func start(handler: @escaping @Sendable (SyncHTTPRequest) async -> SyncHTTPResponse) async throws -> Int
    func stop() async
}

nonisolated struct SyncFileDigest: Sendable, Equatable {
    let sha256: String
    let size: Int64
}

nonisolated struct SyncFileStamp: Sendable, Equatable {
    let size: Int64
    let modified: Int64
}

/// Read-only access to library audio and cached artwork for snapshots and serving.
nonisolated protocol MobileSyncFiles: Sendable {
    func stamp(path: String, folder: AccessibleFolder?) async throws -> SyncFileStamp
    func digest(path: String, folder: AccessibleFolder?) async throws -> SyncFileDigest
    func open(path: String, folder: AccessibleFolder?) async throws -> any SyncAssetReader
    func artworkPath(_ key: String) -> String?
    /// Validates and stores an uploaded playlist cover, returning its artwork key.
    func saveArtwork(_ data: Data) async throws -> String
}

// MARK: Library sync storage

/// One track's wire document. `json` is the complete manifest `TrackDTO` without `path`.
nonisolated struct MobileSyncTrackDocument: Sendable {
    let track: Track
    let folder: AccessibleFolder?
    let artworkKeys: [String]
    let json: String
}

nonisolated struct MobileSyncPlaylistDocument: Sendable {
    let id: String
    let artworkKey: String?
    let json: String
    /// Member IDs in desktop playlist order.
    let trackIDs: [String]
}

nonisolated struct PlaylistMutationContext: Sendable {
    let deviceID: String
    let scope: MobileSyncScope
    /// SHA-256 → artwork key of covers uploaded during this reconciliation.
    let uploadedArtwork: [String: String]
    let now: Date
}

nonisolated protocol MobileSyncRepository: Sendable {
    func latestSyncPlan(deviceID: String) async throws -> MobileSyncPlan?
    func saveSyncPlan(_ plan: MobileSyncPlan) async throws
    func supersedeSyncPlans(deviceID: String, at date: Date) async throws
    func supersedeAllSyncPlans(at date: Date) async throws
    /// Idempotent per asset; returns the number of distinct received assets.
    func recordSyncReceipt(planID: String, assetID: String, at date: Date) async throws -> Int
    func completeSyncPlan(id: String, at date: Date) async throws

    func syncTrackDocuments(scope: MobileSyncScope) async throws -> [MobileSyncTrackDocument]
    /// Favorites first, then the scope's regular playlists by ID.
    func syncPlaylistDocuments(scope: MobileSyncScope) async throws -> [MobileSyncPlaylistDocument]
    func syncAnalysisDocuments(trackIDs: [String]) async throws -> [String: String]
    func libraryAnalysisEnabled() async throws -> Bool
    /// Keeps only existing, normal, non-Favorites playlists.
    func selectablePlaylistIDs(_ ids: [String]) async throws -> [String]
    func cachedDigest(path: String, stamp: SyncFileStamp) async throws -> String?
    func saveDigest(path: String, stamp: SyncFileStamp, sha256: String) async throws

    /// Ledger, watermark and playlist edit commit in one transaction.
    func applyPlaylistMutation(_ mutation: PlaylistMutation, context: PlaylistMutationContext) async throws
        -> PlaylistMutationStatus
    /// Returns the status and, when applied, the new favorite state.
    func applyFavoriteMutation(_ mutation: PlaylistMutation, deviceID: String, now: Date) async throws
        -> PlaylistMutationStatus
    func stagePlaylistArtwork(reconciliationID: String, deviceID: String, sha256: String,
                              artworkKey: String, expiresAt: Date) async throws
    func clearPlaylistArtworkStaging(reconciliationID: String, deviceID: String) async throws
    func clearExpiredPlaylistArtworkStaging(now: Date) async throws

    func importListening(_ snapshot: ListeningSyncSnapshot) async throws
    func exportListening(reconciliationID: String, since: Date) async throws -> ListeningSyncSnapshot
}
