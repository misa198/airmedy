import Foundation
import dnssd
import Network

enum MQTTError: Error, Equatable {
    /// The broker answered CONNECT with a non-zero CONNACK return code.
    case refused(returnCode: UInt8)
    case subscriptionRefused
    case timedOut
    case notConnected
    case protocolViolation
    case closed
}

/// A minimal MQTT 3.1.1 client for the desktop's embedded broker over plain TCP.
///
/// It supports exactly what the pairing and sync protocols use: a clean session with an optional
/// user name, QoS 1 subscriptions, QoS 0/1 inbound publishes, QoS 1 outbound publishes, keep-alive
/// pings and DISCONNECT. All state is confined to one serial queue.
final class MQTTClient: @unchecked Sendable {
    private let host: String
    private let port: UInt16
    private let clientID: String
    private let userName: String?
    private let keepAlive: UInt16
    private let queue = DispatchQueue(label: "me.misa198.airmedy.mqtt")
    private var connection: NWConnection?
    private var buffer = Data()
    private var nextPacketID: UInt16 = 1
    private var connectContinuation: CheckedContinuation<Void, Error>?
    private var acknowledgements: [UInt16: CheckedContinuation<Void, Error>] = [:]
    private var pingTimer: DispatchSourceTimer?
    private var awaitingPingResponse = false
    private var isConnected = false
    private var isClosed = false
    private var awaitingPermission = false
    private var connectDeadline = 0

    /// Delivered on the client's queue for every inbound PUBLISH.
    private let onMessage: @Sendable (String, Data) -> Void
    /// Delivered once, on the client's queue, when the connection ends for any reason.
    private let onClose: @Sendable (Error?) -> Void

    static let connectTimeout: TimeInterval = 10
    /// How long CONNECT waits while iOS shows the Local Network permission prompt.
    static let permissionTimeout: TimeInterval = 120
    static let maxPacket = 1 << 20

    init(host: String, port: Int, clientID: String, userName: String? = nil, keepAlive: UInt16,
         onMessage: @escaping @Sendable (String, Data) -> Void = { _, _ in },
         onClose: @escaping @Sendable (Error?) -> Void = { _ in }) {
        self.onMessage = onMessage
        self.onClose = onClose
        self.host = host
        self.port = UInt16(clamping: port)
        self.clientID = clientID
        self.userName = userName
        self.keepAlive = keepAlive
    }

    /// Opens TCP, sends CONNECT and waits for an accepting CONNACK.
    func connect() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                guard !isClosed, connection == nil, let nwPort = NWEndpoint.Port(rawValue: port) else {
                    continuation.resume(throwing: MQTTError.closed)
                    return
                }
                connectContinuation = continuation
                let tcp = NWProtocolTCP.Options()
                tcp.noDelay = true
                let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort,
                                              using: NWParameters(tls: nil, tcp: tcp))
                self.connection = connection
                connection.stateUpdateHandler = { [weak self] state in self?.handle(state) }
                connection.start(queue: queue)
                scheduleConnectDeadline(Self.connectTimeout)
            }
        }
    }

    func subscribe(_ filters: [String]) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                guard isConnected else { continuation.resume(throwing: MQTTError.notConnected); return }
                let id = allocatePacketID()
                var body = Data()
                body.appendUInt16(id)
                for filter in filters {
                    body.appendMQTTString(filter)
                    body.append(1)
                }
                acknowledgements[id] = continuation
                send(Self.packet(0x82, body))
            }
        }
    }

    /// Publishes with QoS 1 and returns after the broker's PUBACK.
    func publish(topic: String, payload: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                guard isConnected else { continuation.resume(throwing: MQTTError.notConnected); return }
                let id = allocatePacketID()
                var body = Data()
                body.appendMQTTString(topic)
                body.appendUInt16(id)
                body.append(payload)
                acknowledgements[id] = continuation
                send(Self.packet(0x32, body))
            }
        }
    }

    /// Sends DISCONNECT when connected, then closes. Safe to call repeatedly.
    func disconnect() {
        queue.async { [self] in
            guard !isClosed else { return }
            if isConnected, let connection {
                connection.send(content: Data([0xE0, 0x00]), completion: .contentProcessed { [weak self] _ in
                    self?.close(nil)
                })
            } else {
                close(nil)
            }
        }
    }

    // MARK: Connection

    private func handle(_ state: NWConnection.State) {
        switch state {
        case .ready:
            if awaitingPermission {
                awaitingPermission = false
                scheduleConnectDeadline(Self.connectTimeout)
            }
            sendConnect()
            receive()
        case .failed(let error):
            close(error)
        case .waiting(let error):
            Log.sync.debug("MQTT connection waiting: \(String(describing: error)), path: \(String(describing: self.connection?.currentPath?.unsatisfiedReason))")
            if Self.isLocalNetworkPolicyDenial(error, path: connection?.currentPath) {
                // iOS is asking for (or was refused) Local Network access. The connection proceeds
                // by itself once the user allows it, so wait for the answer instead of failing.
                if !awaitingPermission {
                    awaitingPermission = true
                    scheduleConnectDeadline(Self.permissionTimeout)
                }
            } else {
                // A route that is not reachable now; fail fast so the caller can try another.
                close(error)
            }
        case .cancelled:
            close(nil)
        default:
            break
        }
    }

    /// Replaces any earlier deadline; only the latest one can close a pending CONNECT.
    private func scheduleConnectDeadline(_ timeout: TimeInterval) {
        connectDeadline += 1
        let deadline = connectDeadline
        queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
            guard let self, deadline == connectDeadline, connectContinuation != nil else { return }
            close(MQTTError.timedOut)
        }
    }

    /// While iOS shows the Local Network prompt (or after a refusal), a LAN connection waits with
    /// the path reason `localNetworkDenied`, usually reported as POSIX "Network is down"; a
    /// resolved name reports the DNS `PolicyDenied` error instead.
    static func isLocalNetworkPolicyDenial(_ error: NWError, path: NWPath?) -> Bool {
        if path?.unsatisfiedReason == .localNetworkDenied { return true }
        if case .dns(let code) = error { return code == DNSServiceErrorType(kDNSServiceErr_PolicyDenied) }
        return false
    }

    private func sendConnect() {
        var body = Data()
        body.appendMQTTString("MQTT")
        body.append(4)
        var flags: UInt8 = 0x02 // clean session
        if userName != nil { flags |= 0x80 }
        body.append(flags)
        body.appendUInt16(keepAlive)
        body.appendMQTTString(clientID)
        if let userName { body.appendMQTTString(userName) }
        send(Self.packet(0x10, body))
    }

    private func receive() {
        connection?.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                buffer.append(data)
                do {
                    while let packet = try nextPacket() { try handle(packet) }
                } catch {
                    close(error)
                    return
                }
            }
            if let error { close(error); return }
            if isComplete { close(MQTTError.closed); return }
            if !isClosed { receive() }
        }
    }

    private func nextPacket() throws -> (header: UInt8, body: Data)? {
        guard let header = buffer.first else { return nil }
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
            guard multiplier <= 128 * 128 * 128 else { throw MQTTError.protocolViolation }
        }
        guard length <= Self.maxPacket else { throw MQTTError.protocolViolation }
        guard buffer.endIndex - offset >= length else { return nil }
        let body = Data(buffer[offset..<offset + length])
        buffer = Data(buffer[(offset + length)...])
        return (header, body)
    }

    private func handle(_ packet: (header: UInt8, body: Data)) throws {
        let body = [UInt8](packet.body)
        switch packet.header >> 4 {
        case 2: // CONNACK
            guard body.count == 2, let continuation = connectContinuation else { throw MQTTError.protocolViolation }
            connectContinuation = nil
            if body[1] == 0 {
                isConnected = true
                startKeepAlive()
                continuation.resume()
            } else {
                continuation.resume(throwing: MQTTError.refused(returnCode: body[1]))
                close(MQTTError.refused(returnCode: body[1]))
            }
        case 3: // PUBLISH
            let qos = (packet.header >> 1) & 0x03
            guard qos < 2, body.count >= 2 else { throw MQTTError.protocolViolation }
            let topicLength = Int(body[0]) << 8 | Int(body[1])
            var index = 2 + topicLength
            guard body.count >= index, let topic = String(bytes: body[2..<index], encoding: .utf8) else {
                throw MQTTError.protocolViolation
            }
            if qos == 1 {
                guard body.count >= index + 2 else { throw MQTTError.protocolViolation }
                send(Data([0x40, 0x02, body[index], body[index + 1]]))
                index += 2
            }
            onMessage(topic, Data(body[index...]))
        case 4: // PUBACK
            guard body.count == 2 else { throw MQTTError.protocolViolation }
            acknowledgements.removeValue(forKey: UInt16(body[0]) << 8 | UInt16(body[1]))?.resume()
        case 9: // SUBACK
            guard body.count >= 3 else { throw MQTTError.protocolViolation }
            let continuation = acknowledgements.removeValue(forKey: UInt16(body[0]) << 8 | UInt16(body[1]))
            if body[2...].contains(0x80) {
                continuation?.resume(throwing: MQTTError.subscriptionRefused)
            } else {
                continuation?.resume()
            }
        case 13: // PINGRESP
            awaitingPingResponse = false
        default:
            throw MQTTError.protocolViolation
        }
    }

    /// Pings every keep-alive interval; a ping still unanswered at the next tick closes the session.
    private func startKeepAlive() {
        guard keepAlive > 0 else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .seconds(Int(keepAlive)), repeating: .seconds(Int(keepAlive)))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            if awaitingPingResponse {
                close(MQTTError.timedOut)
                return
            }
            awaitingPingResponse = true
            send(Data([0xC0, 0x00]))
        }
        pingTimer = timer
        timer.resume()
    }

    private func send(_ data: Data) {
        connection?.send(content: data, completion: .contentProcessed { [weak self] error in
            guard let self, let error else { return }
            close(error)
        })
    }

    private func close(_ error: Error?) {
        guard !isClosed else { return }
        isClosed = true
        isConnected = false
        pingTimer?.cancel()
        pingTimer = nil
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        connection = nil
        let failure = error ?? MQTTError.closed
        connectContinuation?.resume(throwing: failure)
        connectContinuation = nil
        let pending = acknowledgements.values
        acknowledgements.removeAll()
        pending.forEach { $0.resume(throwing: failure) }
        onClose(error)
    }

    private func allocatePacketID() -> UInt16 {
        let id = nextPacketID
        nextPacketID = nextPacketID == .max ? 1 : nextPacketID + 1
        return id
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
}

private extension Data {
    mutating func appendUInt16(_ value: UInt16) {
        append(UInt8(value >> 8))
        append(UInt8(value & 0xFF))
    }

    mutating func appendMQTTString(_ value: String) {
        let bytes = Data(value.utf8)
        appendUInt16(UInt16(clamping: bytes.count))
        append(bytes)
    }
}
