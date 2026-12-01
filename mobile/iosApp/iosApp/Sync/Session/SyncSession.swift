import Foundation
import Observation
import OSLog
import SharedLogic

/// Long-lived mobile MQTT session with the paired desktop. Transport only: it routes the
/// desktop's sync, reconciliation and abort messages to the owner and publishes replies.
@MainActor
@Observable
final class SyncSession {
    private(set) var isConnected = false {
        didSet { if isConnected != oldValue { onConnectionChange(isConnected) } }
    }
    /// Set when the desktop refused the latest session as incompatible; the pairing is kept.
    private(set) var incompatibility: SyncIncompatibility?
    private(set) var connectedEndpoint: PairingEndpoint? {
        didSet { if let connectedEndpoint, connectedEndpoint != oldValue { onEndpointVerified(connectedEndpoint) } }
    }

    @ObservationIgnored var onConnectionChange: (Bool) -> Void = { _ in }
    /// The desktop accepted a session on this route; it becomes the preferred reconnect route.
    @ObservationIgnored var onEndpointVerified: (PairingEndpoint) -> Void = { _ in }

    @ObservationIgnored var onSyncRequest: (String) -> Void = { _ in }
    /// Playlist reconciliation is deliberately separate from asset-download requests.
    @ObservationIgnored var onPlaylistReconciliationRequest: (String) -> Void = { _ in }
    /// Signed `library.sync.aborted` notices: the desktop stopped preparing a plan.
    @ObservationIgnored var onSyncAbort: (String) -> Void = { _ in }

    @ObservationIgnored private let hello: String
    @ObservationIgnored private var sessionTask: Task<Void, Never>?
    @ObservationIgnored private var client: MQTTClient?
    @ObservationIgnored private var endpoint: PairingEndpoint?
    @ObservationIgnored private var reconnectEnabled = false
    @ObservationIgnored private var topics = Topics(request: "", playlist: "", abort: "")

    static let keepAliveSeconds: UInt16 = 15
    static let reconnectDelay: Duration = .seconds(3)

    /// Declares this build to the desktop, which refuses an incompatible session at CONNECT.
    init(hello: String = SyncSession.defaultHello) {
        self.hello = hello
    }

    nonisolated static var defaultHello: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "0"
        let build = Int32(info?["CFBundleVersion"] as? String ?? "") ?? 0
        return SyncCompatibility.shared.hello(appVersion: version, build: build)
    }

    /// Reconnects only while `reconnect` remains enabled for this in-memory route.
    func connect(desktop: PairedDesktop, endpoint: PairingEndpoint, mobileID: String, reconnect: Bool) {
        if self.endpoint == endpoint, sessionTask != nil {
            reconnectEnabled = reconnectEnabled || reconnect
            return
        }
        disconnect()
        self.endpoint = endpoint
        reconnectEnabled = reconnect
        topics = Topics(
            request: LibrarySyncProtocol.shared.requestTopic(desktopId: desktop.desktopId, mobileId: mobileID),
            playlist: PlaylistSyncProtocol.shared.requestTopic(desktopId: desktop.desktopId, mobileId: mobileID),
            abort: LibrarySyncProtocol.shared.abortTopic(desktopId: desktop.desktopId, mobileId: mobileID))
        Log.sync.info("Connecting to desktop at \(endpoint.host, privacy: .private):\(endpoint.port) (reconnect=\(reconnect))")
        let clientID = "airmedy-sync-\(desktop.desktopId)-\(mobileID)"
        sessionTask = Task { [weak self] in
            await self?.run(clientID: clientID, endpoint: endpoint)
        }
    }

    func stopReconnecting() {
        reconnectEnabled = false
    }

    func publish(topic: String, payload: String) async throws {
        guard let client else { throw MQTTError.notConnected }
        try await client.publish(topic: topic, payload: Data(payload.utf8))
    }

    func disconnect() {
        sessionTask?.cancel()
        sessionTask = nil
        endpoint = nil
        reconnectEnabled = false
        client?.disconnect()
        client = nil
        isConnected = false
        incompatibility = nil
        connectedEndpoint = nil
    }

    private func run(clientID: String, endpoint: PairingEndpoint) async {
        defer { if !Task.isCancelled { sessionTask = nil } }
        while !Task.isCancelled {
            let (closed, closedContinuation) = AsyncStream<Void>.makeStream()
            let client = MQTTClient(
                host: endpoint.host, port: Int(endpoint.port), clientID: clientID, userName: hello,
                keepAlive: Self.keepAliveSeconds,
                onMessage: { [weak self] topic, payload in
                    guard let text = String(data: payload, encoding: .utf8) else { return }
                    Task { @MainActor in self?.route(topic: topic, payload: text) }
                },
                onClose: { _ in
                    closedContinuation.yield()
                    closedContinuation.finish()
                })
            self.client = client
            do {
                try await client.connect()
                guard !Task.isCancelled else { client.disconnect(); return }
                incompatibility = nil
                isConnected = true
                connectedEndpoint = endpoint
                Log.sync.info("MQTT connected")
                do {
                    try await client.subscribe([topics.request, topics.playlist, topics.abort])
                } catch {
                    Log.sync.error("Failed to subscribe to sync topics: \(error.localizedDescription)")
                }
                for await _ in closed { break }
                Log.sync.notice("MQTT session disconnected")
            } catch MQTTError.refused(let code) {
                if let refusal = SyncCompatibility.shared.refusal(connAckReturnCode: Int32(code)) {
                    // Retrying cannot succeed until one app updates; the pairing stays intact.
                    Log.sync.notice("Desktop refused an incompatible sync session")
                    incompatibility = refusal
                    reset(client)
                    return
                }
            } catch {
                Log.sync.notice("MQTT connect failed: \(error.localizedDescription)")
            }
            reset(client)
            if Task.isCancelled || !reconnectEnabled { return }
            try? await Task.sleep(for: Self.reconnectDelay)
        }
    }

    private func reset(_ client: MQTTClient) {
        client.disconnect()
        guard self.client === client else { return }
        self.client = nil
        isConnected = false
        connectedEndpoint = nil
    }

    private func route(topic: String, payload: String) {
        switch topic {
        case topics.request: onSyncRequest(payload)
        case topics.playlist: onPlaylistReconciliationRequest(payload)
        case topics.abort: onSyncAbort(payload)
        default: break
        }
    }

    private struct Topics: Equatable {
        var request: String
        var playlist: String
        var abort: String
    }
}

enum Log {
    static let sync = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Airmedy", category: "Sync")
}
