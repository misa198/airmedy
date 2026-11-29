import Foundation
import Network
import Synchronization

/// Resumes a continuation exactly once from callbacks that may fire repeatedly.
nonisolated final class ResumeOnce: Sendable {
    private let resumed = Mutex(false)

    func claim() -> Bool {
        resumed.withLock { value in
            defer { value = true }
            return !value
        }
    }
}

/// A deliberately narrow embedded MQTT 3.1.1 broker over plain TCP (desktop
/// `internal/infra/mqtt/pairing_broker.go`). Sessions are clean and non-persistent,
/// messages are never retained, QoS is capped at 1 and every client is ACL-scoped:
/// an `airmedy-sync-<desktop>-<mobile>` client may only use its own sync topics, and any
/// other client may only publish pairing requests and read one pairing response topic.
/// A sync client must declare its version in the CONNECT user name (`MobileSyncHello`); an
/// incompatible one is refused with CONNACK `0x01` (update the mobile) or `0x03` (update the desktop).
actor MQTTSyncBroker: SyncBroker {
    private static let maxPacket = 1 << 20
    private static let maxHandledPayload = 1 << 20
    private static let maxClients = 64
    private static let connectDeadline: TimeInterval = 10

    private struct Client {
        let connection: NWConnection
        var buffer = Data()
        var clientID: String?
        var supportsExtendedLyrics = false
        var closing = false
        var keepAlive: TimeInterval = 0
        var lastSeen = Date()
        var subscriptions: [String: UInt8] = [:]
        var nextPacketID: UInt16 = 1
        /// Local IPv4 address the peer reached, recorded once the connection is ready.
        var localAddress: String?
    }

    private struct Packet {
        let type: UInt8
        let flags: UInt8
        let body: Data
    }

    private struct ProtocolViolation: Error {}

    private let now: @Sendable () -> Date
    private var listener: NWListener?
    private var desktopID = ""
    private var clients: [UUID: Client] = [:]
    private var sessions: [String: UUID] = [:]
    private var handlers: [String: @Sendable (Data) -> Void] = [:]
    private var onConnection: (@Sendable (String, SyncConnectionEvent) -> Void)?
    private let local: MobileSyncPeerVersion
    private var sweeper: Task<Void, Never>?
    private let queue = DispatchQueue(label: "misa198.airmedy.mqtt")

    init(local: MobileSyncPeerVersion, now: @escaping @Sendable () -> Date = { Date() }) {
        self.local = local
        self.now = now
    }

    // MARK: SyncBroker

    func start(desktopID: String, preferredPort: Int,
               onConnection: @escaping @Sendable (String, SyncConnectionEvent) -> Void) async throws -> Int {
        if let listener, let port = listener.port { return Int(port.rawValue) }
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        let endpoint = NWEndpoint.Port(rawValue: UInt16(clamping: preferredPort)) ?? .any
        let listener = try NWListener(using: parameters, on: preferredPort == 0 ? .any : endpoint)
        let port = try await Self.ready(listener, queue: queue) { [weak self] connection in
            Task { await self?.accept(connection) }
        }
        listener.stateUpdateHandler = { [weak self] state in
            if case .failed = state { Task { await self?.stop() } }
        }
        self.listener = listener
        self.desktopID = desktopID
        self.onConnection = onConnection
        sweeper = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                await self?.sweep()
            }
        }
        return port
    }

    func stop() {
        sweeper?.cancel()
        sweeper = nil
        listener?.cancel()
        listener = nil
        for id in Array(clients.keys) { close(id) }
    }

    func isRunning() -> Bool { listener != nil }

    func supportsExtendedLyrics(deviceID: String) -> Bool {
        let clientID = MobilePairingPolicy.syncClientID(desktopID: desktopID, mobileID: deviceID)
        guard let session = sessions[clientID] else { return false }
        return clients[session]?.supportsExtendedLyrics == true
    }

    func disconnect(deviceID: String) {
        guard let id = sessions[MobilePairingPolicy.syncClientID(desktopID: desktopID, mobileID: deviceID)] else { return }
        close(id)
    }

    func publish(topic: String, payload: Data) throws {
        guard listener != nil else { throw PairingError.unavailable }
        for (id, client) in clients where client.clientID != nil {
            guard let qos = client.subscriptions.first(where: { Self.matches($0.key, topic) })?.value else { continue }
            var packetID: UInt16?
            if qos > 0 {
                packetID = client.nextPacketID
                clients[id]?.nextPacketID = client.nextPacketID == .max ? 1 : client.nextPacketID + 1
            }
            send(id, Self.publishPacket(topic: topic, payload: payload, packetID: packetID))
        }
    }

    /// One handler per filter; a restarted broker keeps the desktop's registrations.
    func subscribe(_ filter: String, handler: @escaping @Sendable (Data) -> Void) {
        handlers[filter] = handler
    }

    // MARK: Connections

    private static func ready(_ listener: NWListener, queue: DispatchQueue,
                              accept: @escaping @Sendable (NWConnection) -> Void) async throws -> Int {
        let once = ResumeOnce()
        return try await withCheckedThrowingContinuation { continuation in
            @Sendable func finish(_ result: Result<Int, Error>) {
                guard once.claim() else { return }
                continuation.resume(with: result)
            }
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: finish(.success(Int(listener.port?.rawValue ?? 0)))
                case .failed(let error), .waiting(let error):
                    listener.cancel()
                    finish(.failure(error))
                case .cancelled: finish(.failure(CancellationError()))
                default: break
                }
            }
            listener.newConnectionHandler = accept
            listener.start(queue: queue)
        }
    }

    private func accept(_ connection: NWConnection) {
        guard listener != nil, clients.count < Self.maxClients else {
            connection.cancel()
            return
        }
        let id = UUID()
        clients[id] = Client(connection: connection, lastSeen: now())
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            switch state {
            case .ready:
                let local = Self.localIPv4(connection?.currentPath?.localEndpoint)
                Task { await self?.recordLocalAddress(id, local) }
            case .failed, .cancelled: Task { await self?.close(id) }
            default: break
            }
        }
        connection.start(queue: queue)
        receive(id)
    }

    private func receive(_ id: UUID) {
        guard let connection = clients[id]?.connection else { return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 << 10) { [weak self] data, _, complete, error in
            Task { await self?.received(id, data: data, complete: complete || error != nil) }
        }
    }

    private func received(_ id: UUID, data: Data?, complete: Bool) {
        guard clients[id] != nil else { return }
        if let data, !data.isEmpty {
            clients[id]?.buffer.append(data)
            clients[id]?.lastSeen = now()
        }
        do {
            while let packet = try nextPacket(id) {
                try handle(packet, from: id)
                guard let client = clients[id], !client.closing else { return }
            }
        } catch {
            close(id)
            return
        }
        if complete { close(id) } else { receive(id) }
    }

    private func nextPacket(_ id: UUID) throws -> Packet? {
        guard let buffer = clients[id]?.buffer, let header = buffer.first else { return nil }
        var length = 0
        var multiplier = 1
        var offset = buffer.startIndex + 1
        while true {
            guard offset < buffer.endIndex else { return nil }
            let byte = buffer[offset]
            length += Int(byte & 0x7F) * multiplier
            offset += 1
            if byte & 0x80 == 0 { break }
            multiplier *= 128
            guard multiplier <= 128 * 128 * 128 else { throw ProtocolViolation() }
        }
        guard length <= Self.maxPacket else { throw ProtocolViolation() }
        guard buffer.endIndex - offset >= length else { return nil }
        let body = Data(buffer[offset..<offset + length])
        clients[id]?.buffer = Data(buffer[(offset + length)...])
        return Packet(type: header >> 4, flags: header & 0x0F, body: body)
    }

    private func handle(_ packet: Packet, from id: UUID) throws {
        guard let client = clients[id] else { return }
        guard client.clientID != nil || packet.type == 1 else { throw ProtocolViolation() }
        var reader = Reader(packet.body)
        switch packet.type {
        case 1: try connect(&reader, from: id)
        case 3: try received(publish: packet, reader: &reader, from: id)
        case 4: break // PUBACK for a desktop QoS 1 delivery; nothing is retransmitted.
        case 8:
            guard packet.flags == 0x02 else { throw ProtocolViolation() }
            let packetID = try reader.u16()
            var granted: [UInt8] = []
            while !reader.isAtEnd {
                let filter = try reader.string()
                let qos = try reader.byte()
                guard qos <= 2 else { throw ProtocolViolation() }
                if allowed(clientID: client.clientID ?? "", topic: filter, write: false) {
                    clients[id]?.subscriptions[filter] = min(qos, 1)
                    granted.append(min(qos, 1))
                } else {
                    granted.append(0x80)
                }
            }
            guard !granted.isEmpty else { throw ProtocolViolation() }
            send(id, Self.packet(0x90, Data([UInt8(packetID >> 8), UInt8(packetID & 0xFF)] + granted)))
        case 10:
            guard packet.flags == 0x02 else { throw ProtocolViolation() }
            let packetID = try reader.u16()
            while !reader.isAtEnd { clients[id]?.subscriptions[try reader.string()] = nil }
            send(id, Self.packet(0xB0, Data([UInt8(packetID >> 8), UInt8(packetID & 0xFF)])))
        case 12: send(id, Data([0xD0, 0x00]))
        case 14: close(id)
        default: throw ProtocolViolation()
        }
    }

    private func connect(_ reader: inout Reader, from id: UUID) throws {
        guard clients[id]?.clientID == nil else { throw ProtocolViolation() }
        let name = try reader.string()
        let level = try reader.byte()
        let flags = try reader.byte()
        let keepAlive = try reader.u16()
        guard name == "MQTT", level == 4 else {
            refuse(id, code: 0x01)
            return
        }
        guard flags & 0x01 == 0 else { throw ProtocolViolation() }
        let clientID = try reader.string()
        if flags & 0x04 != 0 { _ = try reader.string(); _ = try reader.binary() }
        let userName = flags & 0x80 != 0 ? try reader.string() : nil
        if flags & 0x40 != 0 { _ = try reader.binary() }
        guard !clientID.isEmpty, clientID.utf8.count <= 256 else {
            refuse(id, code: 0x02)
            return
        }
        // Refused before taking over a live session, so an outdated app never evicts a working one.
        let deviceID = syncDeviceID(clientID)
        let peer = deviceID == nil ? nil : MobileSyncHello.decode(userName)
        if let deviceID, let refusal = MobileSyncPeerVersion.incompatibility(desktop: local, mobile: peer) {
            refuse(id, code: refusal == .mobileOutdated ? 0x01 : 0x03)
            onConnection?(deviceID, .refused(refusal, appVersion: peer?.appVersion))
            return
        }
        // A reconnecting client takes over its previous session (MQTT 3.1.1 §3.1.4).
        if let previous = sessions[clientID] {
            sessions[clientID] = nil
            clients[previous]?.connection.cancel()
            clients[previous] = nil
        }
        clients[id]?.clientID = clientID
        clients[id]?.supportsExtendedLyrics = peer?.supportsExtendedLyrics == true
        clients[id]?.keepAlive = TimeInterval(keepAlive)
        sessions[clientID] = id
        send(id, Data([0x20, 0x02, 0x00, 0x00]))
        if let deviceID, let peer { onConnection?(deviceID, .connected(peer)) }
    }

    private func received(publish packet: Packet, reader: inout Reader, from id: UUID) throws {
        let qos = (packet.flags >> 1) & 0x03
        guard qos < 2 else { throw ProtocolViolation() }
        let topic = try reader.string()
        guard !topic.contains("+"), !topic.contains("#") else { throw ProtocolViolation() }
        if qos == 1 {
            let packetID = try reader.u16()
            send(id, Self.packet(0x40, Data([UInt8(packetID >> 8), UInt8(packetID & 0xFF)])))
        }
        let payload = reader.rest()
        guard let clientID = clients[id]?.clientID, allowed(clientID: clientID, topic: topic, write: true),
              payload.count <= Self.maxHandledPayload else { return }
        for (filter, handler) in handlers where Self.matches(filter, topic) { handler(payload) }
    }

    func closeSessions(unreachableFrom localAddresses: Set<String>) {
        for (id, client) in clients {
            guard let local = client.localAddress, !local.hasPrefix("127."), !localAddresses.contains(local) else { continue }
            close(id)
        }
    }

    private func recordLocalAddress(_ id: UUID, _ address: String?) { clients[id]?.localAddress = address }

    /// Dotted IPv4, also unwrapping an IPv4-mapped IPv6 endpoint from a dual-stack listener.
    nonisolated static func localIPv4(_ endpoint: NWEndpoint?) -> String? {
        guard case .hostPort(let host, _)? = endpoint else { return nil }
        let bytes: Data
        switch host {
        case .ipv4(let address): bytes = address.rawValue
        case .ipv6(let address):
            let raw = address.rawValue
            guard raw.count == 16, raw.prefix(10).allSatisfy({ $0 == 0 }), raw[raw.startIndex + 10] == 0xff,
                  raw[raw.startIndex + 11] == 0xff else { return nil }
            bytes = raw.suffix(4)
        default: return nil
        }
        return bytes.count == 4 ? bytes.map(String.init).joined(separator: ".") : nil
    }

    private func close(_ id: UUID) {
        guard let client = clients.removeValue(forKey: id) else { return }
        client.connection.cancel()
        guard let clientID = client.clientID, sessions[clientID] == id else { return }
        sessions[clientID] = nil
        if let deviceID = syncDeviceID(clientID) { onConnection?(deviceID, .disconnected) }
    }

    private func sweep() {
        let date = now()
        for (id, client) in clients {
            let limit = client.clientID == nil ? Self.connectDeadline : client.keepAlive * 1.5
            if limit > 0, date.timeIntervalSince(client.lastSeen) > limit { close(id) }
        }
    }

    private func send(_ id: UUID, _ data: Data) {
        clients[id]?.connection.send(content: data, completion: .contentProcessed { _ in })
    }

    private func refuse(_ id: UUID, code: UInt8) {
        guard let connection = clients[id]?.connection else { return }
        clients[id]?.closing = true
        connection.send(content: Data([0x20, 0x02, 0x00, code]),
                        contentContext: .finalMessage, isComplete: true,
                        completion: .contentProcessed { [weak self] _ in
            Task { await self?.close(id) }
        })
    }

    // MARK: ACL

    private func syncDeviceID(_ clientID: String) -> String? {
        let prefix = "airmedy-sync-\(desktopID)-"
        guard clientID.hasPrefix(prefix) else { return nil }
        let deviceID = String(clientID.dropFirst(prefix.count))
        return MobilePairingPolicy.isUUID(deviceID) ? deviceID : nil
    }

    private func allowed(clientID: String, topic: String, write: Bool) -> Bool {
        if let deviceID = syncDeviceID(clientID) {
            let library = "airmedy/library-sync/v1/\(desktopID)/\(deviceID)/"
            let playlists = "airmedy/playlist-sync/v1/\(desktopID)/\(deviceID)/"
            return write ? (topic == library + "receipt" || topic == playlists + "result")
                         : (topic == library + "request" || topic == library + "aborted" || topic == playlists + "request")
        }
        if write { return topic == PairingProtocol.requestTopic(desktopID: desktopID) }
        let prefix = PairingProtocol.responseTopic(desktopID: desktopID, mobileID: "")
        guard topic.hasPrefix(prefix) else { return false }
        let mobileID = topic.dropFirst(prefix.count)
        return !mobileID.isEmpty && !mobileID.contains(where: { "/+#".contains($0) })
    }

    /// MQTT filter matching where `+` is one level and a trailing `#` is the rest.
    static func matches(_ filter: String, _ topic: String) -> Bool {
        let filterLevels = filter.split(separator: "/", omittingEmptySubsequences: false)
        let topicLevels = topic.split(separator: "/", omittingEmptySubsequences: false)
        for (index, level) in filterLevels.enumerated() {
            if level == "#" { return index == filterLevels.count - 1 }
            guard index < topicLevels.count, level == "+" || level == topicLevels[index] else { return false }
        }
        return filterLevels.count == topicLevels.count
    }

    // MARK: Encoding

    private static func publishPacket(topic: String, payload: Data, packetID: UInt16?) -> Data {
        var body = encoded(topic)
        if let packetID { body.append(contentsOf: [UInt8(packetID >> 8), UInt8(packetID & 0xFF)]) }
        body.append(payload)
        return packet(packetID == nil ? 0x30 : 0x32, body)
    }

    private static func packet(_ header: UInt8, _ body: Data) -> Data {
        var data = Data([header])
        var length = body.count
        repeat {
            var byte = UInt8(length % 128)
            length /= 128
            if length > 0 { byte |= 0x80 }
            data.append(byte)
        } while length > 0
        data.append(body)
        return data
    }

    private static func encoded(_ text: String) -> Data {
        let bytes = Data(text.utf8)
        return Data([UInt8(bytes.count >> 8), UInt8(bytes.count & 0xFF)]) + bytes
    }

    private struct Reader {
        private let data: Data
        private var offset: Int

        init(_ data: Data) {
            self.data = data
            offset = data.startIndex
        }

        var isAtEnd: Bool { offset >= data.endIndex }

        mutating func byte() throws -> UInt8 {
            guard offset < data.endIndex else { throw ProtocolViolation() }
            defer { offset += 1 }
            return data[offset]
        }

        mutating func u16() throws -> UInt16 { UInt16(try byte()) << 8 | UInt16(try byte()) }

        mutating func binary() throws -> Data {
            let length = Int(try u16())
            guard data.endIndex - offset >= length else { throw ProtocolViolation() }
            defer { offset += length }
            return Data(data[offset..<offset + length])
        }

        mutating func string() throws -> String {
            let bytes = try binary()
            guard let text = String(data: bytes, encoding: .utf8), !text.contains("\0") else { throw ProtocolViolation() }
            return text
        }

        mutating func rest() -> Data {
            defer { offset = data.endIndex }
            return Data(data[offset...])
        }
    }
}
