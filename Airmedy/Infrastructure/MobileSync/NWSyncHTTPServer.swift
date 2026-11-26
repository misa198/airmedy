import Foundation
import Network

/// Ephemeral LAN HTTP/1.1 server for mobile sync pulls. One request per connection
/// (`Connection: close`), bounded headers and bodies, and streamed asset responses.
/// Authorization and routing belong to the injected handler.
actor NWSyncHTTPServer: SyncHTTPServer {
    private static let maxHeader = 16 << 10
    private static let maxBody = (32 << 20) + 1
    private static let headerTimeout: Duration = .seconds(10)
    private static let chunk = 256 << 10

    private struct BadRequest: Error {}

    private var listener: NWListener?
    private var port = 0
    private var tasks: [UUID: Task<Void, Never>] = [:]
    private var connections: [UUID: NWConnection] = [:]
    private let queue = DispatchQueue(label: "misa198.airmedy.sync-http")

    func start(handler: @escaping @Sendable (SyncHTTPRequest) async -> SyncHTTPResponse) async throws -> Int {
        if listener != nil { return port }
        let listener = try NWListener(using: .tcp, on: .any)
        let once = ResumeOnce()
        let port: Int = try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if once.claim() { continuation.resume(returning: Int(listener.port?.rawValue ?? 0)) }
                case .failed(let error), .waiting(let error):
                    listener.cancel()
                    if once.claim() { continuation.resume(throwing: error) }
                case .cancelled:
                    if once.claim() { continuation.resume(throwing: CancellationError()) }
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                Task { await self?.accept(connection, handler: handler) }
            }
            listener.start(queue: queue)
        }
        listener.stateUpdateHandler = { [weak self] state in
            if case .failed = state { Task { await self?.stop() } }
        }
        self.listener = listener
        self.port = port
        return port
    }

    func stop() {
        listener?.cancel()
        listener = nil
        port = 0
        for task in tasks.values { task.cancel() }
        tasks.removeAll()
        for connection in connections.values { connection.cancel() }
        connections.removeAll()
    }

    private func accept(_ connection: NWConnection,
                        handler: @escaping @Sendable (SyncHTTPRequest) async -> SyncHTTPResponse) {
        guard listener != nil, connections.count < 32 else {
            connection.cancel()
            return
        }
        let id = UUID()
        connections[id] = connection
        connection.start(queue: queue)
        tasks[id] = Task { [weak self] in
            await Self.serve(connection, handler: handler)
            connection.cancel()
            await self?.finished(id)
        }
    }

    private func finished(_ id: UUID) {
        tasks[id] = nil
        connections[id] = nil
    }

    // MARK: Request handling

    @concurrent private static func serve(_ connection: NWConnection,
                                          handler: @Sendable (SyncHTTPRequest) async -> SyncHTTPResponse) async {
        let request: SyncHTTPRequest
        do {
            request = try await read(connection)
        } catch {
            if !(error is CancellationError) { try? await send(connection, head(status: 400, contentType: "text/plain", length: 0)) }
            return
        }
        let response = await handler(request)
        do {
            switch response {
            case .data(let status, let contentType, let headers, let body):
                try await send(connection, head(status: status, contentType: contentType, length: Int64(body.count), headers: headers) + body)
            case .error(let status):
                let body = Data((HTTPURLResponse.localizedString(forStatusCode: status) + "\n").utf8)
                try await send(connection, head(status: status, contentType: "text/plain; charset=utf-8",
                                                length: Int64(body.count)) + body)
            case .asset(let headers, let reader):
                do {
                    try await send(connection, head(status: 200, contentType: "application/octet-stream",
                                                    length: reader.size, headers: headers))
                    var sent: Int64 = 0
                    while sent < reader.size {
                        try Task.checkCancellation()
                        let data = try await reader.read(upTo: chunk)
                        guard !data.isEmpty else { break }
                        try await send(connection, data)
                        sent += Int64(data.count)
                    }
                } catch {
                    await reader.close()
                    throw error
                }
                await reader.close()
            }
        } catch {
            // The client disconnected or the server stopped; the connection is cancelled by the owner.
        }
    }

    private static func read(_ connection: NWConnection) async throws -> SyncHTTPRequest {
        let deadline = Task {
            try await Task.sleep(for: headerTimeout)
            connection.cancel()
        }
        defer { deadline.cancel() }
        var buffer = Data()
        let separator = Data("\r\n\r\n".utf8)
        var headerEnd: Range<Data.Index>?
        while headerEnd == nil {
            guard buffer.count <= maxHeader else { throw BadRequest() }
            guard let data = try await receive(connection) else { throw BadRequest() }
            buffer.append(data)
            headerEnd = buffer.range(of: separator)
        }
        deadline.cancel()
        guard let headerEnd, let text = String(data: buffer[..<headerEnd.lowerBound], encoding: .utf8) else { throw BadRequest() }
        var lines = text.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ")
        guard requestLine.count == 3, requestLine[2].hasPrefix("HTTP/1."), requestLine[1].hasPrefix("/") else { throw BadRequest() }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { throw BadRequest() }
            headers[line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()] =
                line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        guard headers["transfer-encoding"] == nil else { throw BadRequest() }
        let length = Int(headers["content-length"] ?? "0") ?? -1
        guard length >= 0, length <= maxBody else { throw BadRequest() }
        var body = Data(buffer[headerEnd.upperBound...])
        while body.count < length {
            guard let data = try await receive(connection) else { throw BadRequest() }
            body.append(data)
        }
        guard body.count == length else { throw BadRequest() }
        let target = String(requestLine[1])
        let path = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? target
        return SyncHTTPRequest(method: String(requestLine[0]), path: path, headers: headers, body: body)
    }

    private static func receive(_ connection: NWConnection) async throws -> Data? {
        try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 64 << 10) { data, _, complete, error in
                if let error { continuation.resume(throwing: error) }
                else if let data, !data.isEmpty { continuation.resume(returning: data) }
                else { continuation.resume(returning: complete ? nil : Data()) }
            }
        }
    }

    private static func send(_ connection: NWConnection, _ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            })
        }
    }

    private static func head(status: Int, contentType: String, length: Int64, headers: [(String, String)] = []) -> Data {
        var lines = ["HTTP/1.1 \(status) \(HTTPURLResponse.localizedString(forStatusCode: status).capitalized)",
                     "Content-Type: \(contentType)", "Content-Length: \(length)", "Connection: close"]
        lines += headers.map { "\($0.0): \($0.1)" }
        return Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
    }
}
