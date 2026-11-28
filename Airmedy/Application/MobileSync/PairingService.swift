import Foundation

nonisolated struct PairingStatus: Sendable, Equatable {
    var running = false
    var port = 0
    var deviceID = ""
    var desktopName = MobilePairingPolicy.fallbackDesktopName
    var publicKey = Data()
    var failed = false
    var discovery: PairingDiscoveryState = .inactive
    var addresses: [LocalNetworkAddress] = []

    func pairingURI(host: String) -> String? {
        guard running, port > 0, !deviceID.isEmpty, publicKey.count == 32, !host.isEmpty else { return nil }
        return PairingProtocol.discoveryURI(host: host, port: port, desktopID: deviceID,
                                            desktopName: desktopName, publicKey: publicKey)
    }
}

/// Whether trusted mobiles can find this desktop on the LAN.
nonisolated enum PairingDiscoveryState: Sendable, Equatable {
    /// The broker is not running.
    case inactive
    /// The record is registered with the current LAN address.
    case active
    /// Withdrawn while the Mac sleeps, so a Bonjour Sleep Proxy never wakes it.
    case suspended
    /// No usable LAN address or registration failed; retried on the next network change.
    case unavailable
}

nonisolated enum PairingEvent: Sendable, Equatable {
    case request(PendingPairingRequest)
    case requestResolved(String)
    case devicesChanged
    case statusChanged
}

/// Desktop `internal/app/pairing/service.go`: owns the trust relationship and the embedded
/// broker for the app lifetime. Pairing failures never prevent the player from starting.
actor PairingService {
    private struct Pending {
        let request: PairingProtocol.Request
        let expires: Date
    }

    /// What the latest sync session of a trusted device declared; kept in memory only.
    private struct SessionInfo: Equatable {
        var appVersion: String?
        var incompatibility: MobileSyncIncompatibility?
    }

    private let repository: any PairingRepository
    private let keys: any PairingKeyStore
    private let crypto: any SyncCrypto
    private let broker: any SyncBroker
    private let advertiser: any PairingAdvertiser
    private let network: any LocalNetworkAddresses
    private let networkEvents: any LocalNetworkEvents
    private let refreshDelay: Duration
    private let hostName: @Sendable () -> String?
    private let now: @Sendable () -> Date
    private let onDeviceOffline: @Sendable (String) async -> Void
    private let report: @Sendable (String, String) -> Void

    private var identity: PairingIdentity?
    private var privateKey: Data?
    private var port = 0
    private var failed = false
    private var pending: [String: Pending] = [:]
    private var seen: [String: Date] = [:]
    private var online: Set<String> = []
    private var sessionInfo: [String: SessionInfo] = [:]
    private var discovery: PairingDiscoveryState = .inactive
    private var sleeping = false
    private var networkLoop: Task<Void, Never>?
    private var pendingRefresh: Task<Void, Never>?
    private var expiryLoop: Task<Void, Never>?
    private var subscribers: [UUID: AsyncStream<PairingEvent>.Continuation] = [:]

    init(repository: any PairingRepository, keys: any PairingKeyStore, crypto: any SyncCrypto,
         broker: any SyncBroker, advertiser: any PairingAdvertiser, network: any LocalNetworkAddresses,
         networkEvents: any LocalNetworkEvents, refreshDelay: Duration = .seconds(1),
         hostName: @escaping @Sendable () -> String? = { nil }, now: @escaping @Sendable () -> Date = { Date() },
         onDeviceOffline: @escaping @Sendable (String) async -> Void = { _ in },
         report: @escaping @Sendable (String, String) -> Void = { _, _ in }) {
        self.repository = repository
        self.keys = keys
        self.crypto = crypto
        self.broker = broker
        self.advertiser = advertiser
        self.network = network
        self.networkEvents = networkEvents
        self.refreshDelay = refreshDelay
        self.hostName = hostName
        self.now = now
        self.onDeviceOffline = onDeviceOffline
        self.report = report
    }

    // MARK: Lifecycle

    /// Starts the broker; a failure is recorded for Retry rather than thrown.
    func start() async {
        observeNetwork()
        do { try await startBroker() } catch {
            failed = true
            report("mobile pairing is unavailable", String(describing: error))
            publish(.statusChanged)
        }
    }

    /// Restarts a failed broker, or re-registers discovery when only the advertisement failed.
    func retry() async throws {
        if await broker.isRunning() {
            await refreshAdvertising()
            return
        }
        do { try await startBroker() } catch {
            failed = true
            publish(.statusChanged)
            throw error
        }
    }

    func shutdown() async {
        networkLoop?.cancel()
        networkLoop = nil
        pendingRefresh?.cancel()
        pendingRefresh = nil
        await advertiser.stopAdvertising()
        discovery = .inactive
        expiryLoop?.cancel()
        expiryLoop = nil
        await broker.stop()
        for subscriber in subscribers.values { subscriber.finish() }
        subscribers.removeAll()
    }

    private func startBroker() async throws {
        guard !(await broker.isRunning()) else { return }
        let (identity, privateKey) = try await loadIdentity()
        let cached = try await repository.pairingPort()
        let callback: @Sendable (String, SyncConnectionEvent) -> Void = { [weak self] deviceID, event in
            Task { await self?.deviceConnection(deviceID, event: event) }
        }
        var port: Int
        do {
            port = try await broker.start(desktopID: identity.deviceID, preferredPort: cached, onConnection: callback)
        } catch let error where cached != 0 {
            report("cached pairing MQTT port is unavailable; selecting a new port", String(describing: error))
            port = try await broker.start(desktopID: identity.deviceID, preferredPort: 0, onConnection: callback)
        }
        try await broker.subscribe(PairingProtocol.requestTopic(desktopID: identity.deviceID)) { [weak self] payload in
            Task { await self?.handleRequest(payload) }
        }
        if port != cached {
            do { try await repository.savePairingPort(port) } catch {
                report("failed to cache pairing MQTT port", String(describing: error))
            }
        }
        self.identity = identity
        self.privateKey = privateKey
        self.port = port
        failed = false
        if expiryLoop == nil {
            expiryLoop = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(15))
                    await self?.expirePending()
                }
            }
        }
        await refreshAdvertising()
        publish(.statusChanged)
    }

    private func loadIdentity() async throws -> (PairingIdentity, Data) {
        let stored = try await repository.pairingIdentity()
        var privateKey = try await keys.load()
        if privateKey == nil {
            if stored != nil, !(try await repository.trustedDevices()).isEmpty { throw PairingError.keyMismatch }
            let generated = crypto.generatePrivateKey()
            try await keys.save(generated)
            privateKey = generated
        }
        guard let privateKey else { throw PairingError.unavailable }
        let publicKey = try crypto.publicKey(for: privateKey)
        if let stored {
            if stored.publicKey == publicKey { return (stored, privateKey) }
            try await repository.replaceUnpairedPublicKey(publicKey, previous: stored)
            return (PairingIdentity(deviceID: stored.deviceID, publicKey: publicKey), privateKey)
        }
        let identity = PairingIdentity(deviceID: UUID().uuidString.lowercased(), publicKey: publicKey)
        try await repository.savePairingIdentity(identity)
        return (identity, privateKey)
    }

    // MARK: Queries

    func updates() -> AsyncStream<PairingEvent> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<PairingEvent>.makeStream()
        subscribers[id] = continuation
        continuation.onTermination = { [weak self] _ in Task { await self?.unsubscribe(id) } }
        return stream
    }

    private func unsubscribe(_ id: UUID) { subscribers.removeValue(forKey: id) }

    private func publish(_ event: PairingEvent) {
        for subscriber in subscribers.values { subscriber.yield(event) }
    }

    func status() async -> PairingStatus {
        PairingStatus(running: await broker.isRunning(), port: port, deviceID: identity?.deviceID ?? "",
                      desktopName: MobilePairingPolicy.desktopName(hostName()), publicKey: identity?.publicKey ?? Data(),
                      failed: failed, discovery: discovery, addresses: await network.addresses())
    }

    /// The single verified pending request, if the user has not answered it yet.
    func pendingRequests() -> [PendingPairingRequest] {
        pending.values.sorted { $0.expires < $1.expires }.map { pendingRequest($0.request) }
    }

    func trustedDevices() async throws -> [TrustedMobileDevice] {
        try await repository.trustedDevices().map { device in
            var device = device
            device.fingerprint = fingerprint(device.publicKey)
            device.online = online.contains(device.deviceID)
            device.appVersion = sessionInfo[device.deviceID]?.appVersion
            device.incompatibility = sessionInfo[device.deviceID]?.incompatibility
            return device
        }
    }

    func isOnline(_ deviceID: String) -> Bool { online.contains(deviceID) }

    // MARK: Commands

    func respond(requestID: String, accepted: Bool) async throws {
        expirePendingLocked()
        guard let entry = pending.removeValue(forKey: requestID) else { throw PairingError.notPending }
        seen[requestID] = now().addingTimeInterval(MobilePairingPolicy.seenTTL)
        publish(.requestResolved(requestID))
        if accepted, let publicKey = Base64URL.decode(entry.request.mobilePublicKey, length: 32) {
            let date = now()
            try await repository.saveTrustedDevice(TrustedMobileDevice(
                deviceID: entry.request.mobileID, publicKey: publicKey, displayName: entry.request.mobileName,
                platform: entry.request.mobilePlatform, pairedAt: date, lastSeenAt: date))
            publish(.devicesChanged)
        }
        try await publishResponse(entry.request, decision: accepted ? .approved : .rejected)
    }

    func revoke(deviceID: String) async throws {
        guard MobilePairingPolicy.isUUID(deviceID) else { throw PairingError.invalidDevice }
        try await repository.deleteTrustedDevice(id: deviceID)
        // Revocation is authoritative even while the broker stops.
        online.remove(deviceID)
        sessionInfo[deviceID] = nil
        await broker.disconnect(deviceID: deviceID)
        await onDeviceOffline(deviceID)
        publish(.devicesChanged)
    }

    // MARK: Discovery

    private func observeNetwork() {
        guard networkLoop == nil else { return }
        let events = networkEvents.events()
        networkLoop = Task { [weak self] in
            for await event in events { await self?.handle(event) }
        }
    }

    func handle(_ event: LocalNetworkEvent) async {
        switch event {
        case .pathChanged:
            // Interface changes arrive in bursts; register once the address settles.
            pendingRefresh?.cancel()
            let delay = refreshDelay
            pendingRefresh = Task { [weak self] in
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
                await self?.closeUnreachableSessions()
                await self?.refreshAdvertising()
            }
        case .willSleep:
            sleeping = true
            pendingRefresh?.cancel()
            pendingRefresh = nil
            await advertiser.stopAdvertising()
            if discovery != .inactive { setDiscovery(.suspended) }
        case .didWake:
            sleeping = false
            await refreshAdvertising()
        }
    }

    /// A session on an interface this Mac lost is gone; mark it Offline now instead of after keep-alive.
    private func closeUnreachableSessions() async {
        guard await broker.isRunning() else { return }
        await broker.closeSessions(unreachableFrom: Set(await network.addresses().map(\.ip)))
    }

    /// Registers the record with the current LAN address while the broker runs and the Mac is awake.
    private func refreshAdvertising() async {
        guard let identity, port > 0, await broker.isRunning() else { return }
        guard !sleeping else { return }
        let token = PairingProtocol.discoveryToken(publicKey: identity.publicKey) { crypto.sha256($0) }
        let state: PairingDiscoveryState
        do {
            try await advertiser.advertise(token: token, port: port)
            state = .active
        } catch {
            if discovery != .unavailable { report("mobile discovery is unavailable", String(describing: error)) }
            state = .unavailable
        }
        // Sleep may have begun while registering; never leave a record behind for the sleep proxy.
        if sleeping {
            await advertiser.stopAdvertising()
            setDiscovery(.suspended)
            return
        }
        setDiscovery(state)
    }

    private func setDiscovery(_ state: PairingDiscoveryState) {
        guard discovery != state else { return }
        discovery = state
        publish(.statusChanged)
    }

    // MARK: Broker callbacks

    private func deviceConnection(_ deviceID: String, event: SyncConnectionEvent) async {
        switch event {
        case .connected(let peer):
            // A revoked mobile keeps retrying; close it before it appears Online.
            guard await isTrusted(deviceID) else {
                await broker.disconnect(deviceID: deviceID)
                return
            }
            let info = SessionInfo(appVersion: peer.appVersion.isEmpty ? nil : peer.appVersion)
            let changed = sessionInfo.updateValue(info, forKey: deviceID) != info
            guard online.insert(deviceID).inserted || changed else { return }
        case .refused(let incompatibility, let appVersion):
            // Never clears the pairing: updating the outdated side restores sync without pairing again.
            guard await isTrusted(deviceID) else { return }
            let info = SessionInfo(appVersion: appVersion?.isEmpty == false ? appVersion : nil,
                                   incompatibility: incompatibility)
            guard sessionInfo.updateValue(info, forKey: deviceID) != info else { return }
            report("refused an incompatible mobile sync session",
                   "\(incompatibility.rawValue) app=\(info.appVersion ?? "unknown")")
        case .disconnected:
            guard online.remove(deviceID) != nil else { return }
            await onDeviceOffline(deviceID)
        }
        publish(.devicesChanged)
    }

    private func isTrusted(_ deviceID: String) async -> Bool {
        do { return try await repository.trustedDevice(id: deviceID) != nil } catch {
            report("failed to verify connected mobile device", String(describing: error))
            return false
        }
    }

    func handleRequest(_ payload: Data) async {
        guard let request = PairingProtocol.decodeRequest(payload) else {
            report("ignored malformed mobile pairing request", "")
            return
        }
        guard validate(request) else {
            report("ignored invalid mobile pairing request", request.requestID)
            return
        }
        expirePendingLocked()
        guard seen[request.requestID] == nil, pending[request.requestID] == nil else { return }
        let trusted: TrustedMobileDevice?
        do { trusted = try await repository.trustedDevice(id: request.mobileID) } catch {
            report("load paired device", String(describing: error))
            return
        }
        let publicKey = Base64URL.decode(request.mobilePublicKey, length: 32)
        // Re-check after the await: a duplicate may have been accepted meanwhile.
        guard seen[request.requestID] == nil, pending[request.requestID] == nil else { return }
        if let trusted, trusted.publicKey == publicKey {
            seen[request.requestID] = now().addingTimeInterval(MobilePairingPolicy.seenTTL)
            do { try await repository.touchTrustedDevice(id: request.mobileID, at: now()) } catch {
                report("touch paired device", String(describing: error))
            }
            do { try await publishResponse(request, decision: .approved) } catch {
                report("publish automatic pairing response", String(describing: error))
            }
            return
        }
        pending[request.requestID] = Pending(request: request, expires: now().addingTimeInterval(MobilePairingPolicy.pendingTTL))
        publish(.request(pendingRequest(request)))
    }

    private func validate(_ request: PairingProtocol.Request) -> Bool {
        guard MobilePairingPolicy.isUUID(request.requestID), MobilePairingPolicy.isUUID(request.mobileID),
              MobilePairingPolicy.validDisplayValue(request.mobileName, min: 1, max: 64),
              MobilePairingPolicy.validDisplayValue(request.mobilePlatform, min: 1, max: 32),
              let identity, request.desktopID == identity.deviceID,
              request.desktopPublicKey == Base64URL.encode(identity.publicKey),
              MobilePairingPolicy.withinSkew(request.issuedAt, now: now()),
              let input = PairingProtocol.requestSigningInput(request),
              let publicKey = Base64URL.decode(request.mobilePublicKey, length: 32),
              let signature = Base64URL.decode(request.signature, length: 64) else { return false }
        return crypto.verify(signature, message: input, publicKey: publicKey)
    }

    private func publishResponse(_ request: PairingProtocol.Request, decision: PairingDecision) async throws {
        guard let identity, let privateKey else { throw PairingError.unavailable }
        let nonce = crypto.randomBytes(32)
        let issuedAt = Int64(now().timeIntervalSince1970 * 1000)
        guard let input = PairingProtocol.responseSigningInput(
            requestID: request.requestID, decision: decision, desktopID: identity.deviceID,
            desktopPublicKey: identity.publicKey, request: request, desktopNonce: nonce, issuedAt: issuedAt) else {
            throw PairingError.unavailable
        }
        let signature = try crypto.sign(input, privateKey: privateKey)
        let payload = PairingProtocol.encodeResponse(requestID: request.requestID, decision: decision,
                                                     desktopID: identity.deviceID, desktopNonce: nonce,
                                                     issuedAt: issuedAt, signature: signature)
        try await broker.publish(topic: PairingProtocol.responseTopic(desktopID: identity.deviceID, mobileID: request.mobileID),
                                 payload: payload)
    }

    /// Periodic sweep: answers every pending request whose two minutes elapsed.
    func expirePending() async {
        await answerExpired(collectExpired())
    }

    /// Inline sweep before a decision; expired answers are published off this call.
    private func expirePendingLocked() {
        let expired = collectExpired()
        guard !expired.isEmpty else { return }
        Task { [weak self] in await self?.answerExpired(expired) }
    }

    private func collectExpired() -> [PairingProtocol.Request] {
        let date = now()
        var expired: [PairingProtocol.Request] = []
        for (id, entry) in pending where entry.expires <= date {
            pending.removeValue(forKey: id)
            seen[id] = date.addingTimeInterval(MobilePairingPolicy.seenTTL)
            expired.append(entry.request)
            publish(.requestResolved(id))
        }
        seen = seen.filter { $0.value > date }
        return expired
    }

    private func answerExpired(_ requests: [PairingProtocol.Request]) async {
        for request in requests {
            do { try await publishResponse(request, decision: .expired) } catch {
                report("publish expired pairing response", String(describing: error))
            }
        }
    }

    private func pendingRequest(_ request: PairingProtocol.Request) -> PendingPairingRequest {
        PendingPairingRequest(requestID: request.requestID, mobileID: request.mobileID, displayName: request.mobileName,
                              platform: request.mobilePlatform,
                              fingerprint: fingerprint(Base64URL.decode(request.mobilePublicKey) ?? Data()))
    }

    private func fingerprint(_ key: Data) -> String {
        MobilePairingPolicy.fingerprint(sha256: crypto.sha256(key))
    }
}
