import Foundation
import Network
import Synchronization

/// One plain-HTTP request for a plugin over `NWConnection`.
///
/// App Transport Security governs the URL loading system only, so `URLSession` keeps ATS for the
/// rest of the app while this client serves `http://` URLs that already passed the plugin's
/// exact-host policy. HTTP/1.1 with `Connection: close` and identity encoding; bodies are framed
/// by `Content-Length`, chunked encoding or connection close. Redirects are not followed here.
nonisolated struct PlainHTTPPluginClient: Sendable {
    static let maxHeaderBytes = 64 << 10

    struct Response: Sendable, Equatable {
        var status: Int
        var location: String?
        var body: Data
    }

    /// Port used for `http://` URLs; tests point it at a loopback server.
    var port: UInt16 = 80

    func send(_ method: PluginHTTPMethod, _ url: URL, body: Data?, headers: [String: String],
              deadline: ContinuousClock.Instant, limit: Int, control: LuaCallControl) throws -> Response {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false), components.scheme == "http",
              let host = components.host, !host.isEmpty, let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw LyricsPluginError("unsupported HTTP scheme")
        }
        let request = try Self.request(components: components, host: host, headers: headers, method: method, body: body)
        let exchange = Exchange(limit: limit)
        let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
        let queue = DispatchQueue(label: "airmedy.lyrics.plain-http")
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready:
                connection.send(content: request, completion: .contentProcessed { error in
                    if let error { exchange.finish(.failure(LyricsPluginError("HTTP send failed: \(error)"))) }
                })
                Self.receive(on: connection, exchange: exchange)
            case let .waiting(error), let .failed(error):
                exchange.finish(.failure(LyricsPluginError("HTTP connection failed: \(error)")))
            case .cancelled:
                exchange.finish(.failure(CancellationError()))
            default:
                break
            }
        }
        control.setCancelHandler { exchange.finish(.failure(CancellationError())) }
        defer {
            control.setCancelHandler(nil)
            connection.stateUpdateHandler = nil
            connection.cancel()
        }
        connection.start(queue: queue)

        let remaining = max(.zero, deadline - ContinuousClock.now)
        let nanoseconds = remaining.components.seconds * 1_000_000_000 + remaining.components.attoseconds / 1_000_000_000
        if exchange.done.wait(timeout: .now() + .nanoseconds(Int(min(nanoseconds, Int64(Int.max))))) == .timedOut {
            throw LyricsPluginError("HTTP request timed out")
        }
        if control.isCancelled { throw CancellationError() }
        return try exchange.result()
    }

    private static func receive(on connection: NWConnection, exchange: Exchange) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 << 10) { data, _, isComplete, error in
            if let error {
                exchange.finish(.failure(LyricsPluginError("HTTP receive failed: \(error)")))
                return
            }
            if exchange.append(data ?? Data(), atEnd: isComplete) { return }
            receive(on: connection, exchange: exchange)
        }
    }

    static func request(components: URLComponents, host: String, headers: [String: String],
                        method: PluginHTTPMethod = .get, body: Data? = nil) throws -> Data {
        var target = components.percentEncodedPath.isEmpty ? "/" : components.percentEncodedPath
        if let query = components.percentEncodedQuery { target += "?" + query }
        var fields = [("Host", host), ("User-Agent", "Airmedy/1.0")]
        for (name, value) in headers.sorted(by: { $0.key < $1.key }) {
            if let index = fields.firstIndex(where: { $0.0.caseInsensitiveCompare(name) == .orderedSame }) {
                fields[index].1 = value
            } else {
                fields.append((name, value))
            }
        }
        fields += [("Accept-Encoding", "identity"), ("Connection", "close")]
        if method != .get { fields.append(("Content-Length", String(body?.count ?? 0))) }
        let unsafe: (Character) -> Bool = { $0 == "\r" || $0 == "\n" || $0 == "\r\n" || $0 == "\0" }
        guard !target.contains(where: { unsafe($0) || $0 == " " }),
              fields.allSatisfy({ !$0.0.contains(where: unsafe) && !$0.0.contains(":") && !$0.1.contains(where: unsafe) }) else {
            throw LyricsPluginError("invalid plugin HTTP request")
        }
        let text = "\(method.rawValue) \(target) HTTP/1.1\r\n" + fields.map { "\($0.0): \($0.1)\r\n" }.joined() + "\r\n"
        var request = Data(text.utf8)
        if let body { request.append(body) }
        return request
    }

    /// Parses a complete response, nil while more bytes are needed. `atEnd` means the peer closed.
    static func parse(_ raw: Data, atEnd: Bool, limit: Int) throws -> Response? {
        let bytes = [UInt8](raw)
        var bodyStart = 0
        var lines: [String]
        var status: Int
        repeat {
            guard let headerEnd = find([13, 10, 13, 10], in: bytes, from: bodyStart) else {
                guard bytes.count <= maxHeaderBytes else { throw LyricsPluginError("HTTP headers too large") }
                if atEnd { throw LyricsPluginError("HTTP response truncated") }
                return nil
            }
            guard headerEnd <= maxHeaderBytes else { throw LyricsPluginError("HTTP headers too large") }
            lines = String(decoding: bytes[bodyStart..<headerEnd], as: UTF8.self).components(separatedBy: "\r\n")
            let statusParts = lines[0].split(separator: " ", maxSplits: 2)
            guard statusParts.count >= 2, statusParts[0].hasPrefix("HTTP/1."), statusParts[1].count == 3,
                  let code = Int(statusParts[1]), (100...599).contains(code), code != 101 else {
                throw LyricsPluginError("invalid HTTP response")
            }
            status = code
            bodyStart = headerEnd + 4
        } while status < 200
        var fields: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { throw LyricsPluginError("invalid HTTP header") }
            let name = line[..<colon].lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            fields[name] = fields[name].map { "\($0), \(value)" } ?? value
        }
        let response = { (body: Data) in Response(status: status, location: fields["location"], body: body) }
        if status == 204 || status == 304 { return response(Data()) }

        if let encoding = fields["transfer-encoding"] {
            guard encoding.lowercased() == "chunked" else { throw LyricsPluginError("unsupported HTTP transfer encoding") }
            var body = Data()
            var offset = bodyStart
            while true {
                guard let lineEnd = find([13, 10], in: bytes, from: offset) else {
                    if atEnd { throw LyricsPluginError("HTTP response truncated") }
                    return nil
                }
                let sizeText = String(decoding: bytes[offset..<lineEnd], as: UTF8.self)
                    .split(separator: ";", maxSplits: 1).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
                guard !sizeText.isEmpty, sizeText.count <= 8, let size = Int(sizeText, radix: 16), size >= 0 else {
                    throw LyricsPluginError("invalid HTTP chunk")
                }
                offset = lineEnd + 2
                if size == 0 {
                    // Optional trailers end with an empty line.
                    if bytes.count >= offset + 2, bytes[offset] == 13, bytes[offset + 1] == 10 { return response(body) }
                    if find([13, 10, 13, 10], in: bytes, from: offset) != nil { return response(body) }
                    if atEnd { throw LyricsPluginError("HTTP response truncated") }
                    return nil
                }
                guard body.count + size <= limit else { throw LyricsPluginError("HTTP response too large") }
                guard bytes.count >= offset + size + 2 else {
                    if atEnd { throw LyricsPluginError("HTTP response truncated") }
                    return nil
                }
                guard bytes[offset + size] == 13, bytes[offset + size + 1] == 10 else {
                    throw LyricsPluginError("invalid HTTP chunk")
                }
                body.append(contentsOf: bytes[offset..<(offset + size)])
                offset += size + 2
            }
        }
        if let lengthText = fields["content-length"] {
            guard let length = Int(lengthText), length >= 0 else { throw LyricsPluginError("invalid HTTP content length") }
            guard length <= limit else { throw LyricsPluginError("HTTP response too large") }
            guard bytes.count - bodyStart >= length else {
                if atEnd { throw LyricsPluginError("HTTP response truncated") }
                return nil
            }
            return response(Data(bytes[bodyStart..<(bodyStart + length)]))
        }
        guard bytes.count - bodyStart <= limit else { throw LyricsPluginError("HTTP response too large") }
        return atEnd ? response(Data(bytes[bodyStart...])) : nil
    }

    private static func find(_ needle: [UInt8], in bytes: [UInt8], from start: Int) -> Int? {
        guard bytes.count >= needle.count, start <= bytes.count - needle.count else { return nil }
        for index in start...(bytes.count - needle.count) where bytes[index] == needle[0] {
            if bytes[index..<(index + needle.count)].elementsEqual(needle) { return index }
        }
        return nil
    }

    /// Bytes received so far and the single outcome, guarded for the connection queue and caller.
    private final class Exchange: Sendable {
        private struct State {
            var raw = Data()
            var outcome: Result<Response, Error>?
        }

        let done = DispatchSemaphore(value: 0)
        private let limit: Int
        private let state = Mutex(State())

        init(limit: Int) { self.limit = limit }

        /// Returns true once the exchange is finished and no more reads are needed.
        func append(_ data: Data, atEnd: Bool) -> Bool {
            let parsed: Result<Response, Error>?
            do {
                parsed = try state.withLock { state -> Result<Response, Error>? in
                    guard state.outcome == nil else { return nil }
                    state.raw.append(data)
                    // Headers, chunk framing and the capped body together.
                    guard state.raw.count <= limit + PlainHTTPPluginClient.maxHeaderBytes * 2 else {
                        throw LyricsPluginError("HTTP response too large")
                    }
                    return try PlainHTTPPluginClient.parse(state.raw, atEnd: atEnd, limit: limit).map { .success($0) }
                }
            } catch {
                parsed = .failure(error)
            }
            if let parsed { finish(parsed) }
            return parsed != nil || atEnd || isFinished
        }

        private var isFinished: Bool { state.withLock { $0.outcome != nil } }

        func finish(_ outcome: Result<Response, Error>) {
            let first = state.withLock { state -> Bool in
                guard state.outcome == nil else { return false }
                state.outcome = outcome
                return true
            }
            if first { done.signal() }
        }

        func result() throws -> Response {
            try state.withLock { state in
                guard let outcome = state.outcome else { throw LyricsPluginError("HTTP request did not finish") }
                return try outcome.get()
            }
        }
    }
}
