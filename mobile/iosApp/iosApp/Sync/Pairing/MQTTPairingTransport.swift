import Foundation
import SharedLogic

/// One short MQTT exchange for pairing: subscribe to the response topic, publish the signed
/// request, then wait for a single response. Validation stays in `MobilePairingUseCase`.
final class MQTTPairingTransport: NSObject, PairingTransport {
    static let responseTimeout: TimeInterval = 135

    func exchange(endpoint: DesktopDiscovery, responseTopic: String, requestTopic: String,
                  requestPayload: String) async throws -> any TransportResult {
        let response = ResponseBox()
        let client = MQTTClient(
            host: endpoint.host, port: Int(endpoint.port),
            clientID: "airmedy-pairing-\(UUID().uuidString.lowercased())", keepAlive: 60,
            onMessage: { topic, payload in
                guard topic == responseTopic, let text = String(data: payload, encoding: .utf8) else { return }
                response.resolve(.response(text))
            },
            onClose: { _ in response.resolve(.closed) })
        defer { client.disconnect() }
        do {
            try await client.connect()
            try await client.subscribe([responseTopic])
            try await client.publish(topic: requestTopic, payload: Data(requestPayload.utf8))
        } catch {
            return TransportResultFailure(reason: "Unable to connect to desktop")
        }
        switch await response.wait(timeout: Self.responseTimeout) {
        case .response(let payload): return TransportResultResponse(payload: payload)
        case .timeout: return TransportResultTimeout.shared
        case .closed: return TransportResultFailure(reason: "The desktop closed the connection")
        }
    }
}

/// Resolves once with the first response, a closed connection or a timeout.
private final class ResponseBox: @unchecked Sendable {
    enum Outcome { case response(String), timeout, closed }

    private let lock = NSLock()
    private var outcome: Outcome?
    private var continuation: CheckedContinuation<Outcome, Never>?

    func resolve(_ value: Outcome) {
        lock.lock()
        guard outcome == nil else { lock.unlock(); return }
        outcome = value
        let continuation = continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume(returning: value)
    }

    func wait(timeout: TimeInterval) async -> Outcome {
        let timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(timeout))
            if !Task.isCancelled { self?.resolve(.timeout) }
        }
        defer { timer.cancel() }
        return await withCheckedContinuation { continuation in
            lock.lock()
            if let outcome {
                lock.unlock()
                continuation.resume(returning: outcome)
            } else {
                self.continuation = continuation
                lock.unlock()
            }
        }
    }
}
