import Network
import Synchronization
import XCTest
@testable import Airmedy

/// Loopback HTTP server: answers each request with the handler's raw response, or never when it
/// returns nil. `close: false` leaves the connection open to prove framing ends the read.
private final class LoopbackServer: Sendable {
    struct Reply: Sendable {
        var raw: String
        var close = true
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "airmedy.tests.loopback-http")
    private final class Log: Sendable {
        let requests = Mutex<[String]>([])
        let connections = Mutex<[NWConnection]>([])
    }

    private let log = Log()
    let port: UInt16

    init(_ handler: @escaping @Sendable (String) -> Reply?) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        let log = log, queue = queue
        listener.newConnectionHandler = { connection in
            log.connections.withLock { $0.append(connection) }
            connection.start(queue: queue)
            Self.read(connection, buffer: Data()) { request in
                log.requests.withLock { $0.append(request) }
                guard let reply = handler(request) else { return }
                connection.send(content: Data(reply.raw.utf8), isComplete: reply.close, completion: .contentProcessed { _ in
                    if reply.close { connection.cancel() }
                })
            }
        }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 5) == .success, let port = listener.port?.rawValue else {
            throw LyricsPluginError("loopback server did not start")
        }
        self.port = port
    }

    var received: [String] { log.requests.withLock { $0 } }

    func stop() {
        listener.cancel()
        log.connections.withLock { $0.forEach { $0.cancel() } }
    }

    private static func read(_ connection: NWConnection, buffer: Data, done: @escaping @Sendable (String) -> Void) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
            var buffer = buffer
            buffer.append(data ?? Data())
            if let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                done(String(decoding: buffer[..<end.lowerBound], as: UTF8.self))
            } else if error == nil, !isComplete {
                read(connection, buffer: buffer, done: done)
            }
        }
    }
}

final class PlainHTTPPluginClientTests: XCTestCase {
    private let policy = LyricsPluginURLPolicy(allowedHosts: ["127.0.0.1"])

    private func server(_ handler: @escaping @Sendable (String) -> LoopbackServer.Reply?) throws -> LoopbackServer {
        let server = try LoopbackServer(handler)
        addTeardownBlock { server.stop() }
        return server
    }

    private func transport(_ server: LoopbackServer, timeout: TimeInterval = 5) -> URLSessionLyricsPluginHTTP {
        URLSessionLyricsPluginHTTP(timeout: timeout, plainHTTP: PlainHTTPPluginClient(port: server.port))
    }

    private func control() -> LuaCallControl { LuaCallControl(deadline: .now + .seconds(30)) }

    private func ok(_ body: String, extra: String = "") -> LoopbackServer.Reply {
        .init(raw: "HTTP/1.1 200 OK\r\nContent-Length: \(body.utf8.count)\r\n\(extra)\r\n\(body)", close: false)
    }

    func testFetchesDeclaredHostOverPlainHTTPAndSendsHeaders() throws {
        let server = try server { _ in self.ok("Tiếng Việt") }
        let response = try transport(server).get(URL(string: "http://127.0.0.1/search?q=a%20b&x=1")!,
                                                 headers: ["X-Client-Id": "abc"], policy: policy, control: control())
        XCTAssertEqual(response.status, 200)
        XCTAssertEqual(String(decoding: response.body, as: UTF8.self), "Tiếng Việt")
        let request = try XCTUnwrap(server.received.first)
        XCTAssertTrue(request.hasPrefix("GET /search?q=a%20b&x=1 HTTP/1.1\r\n"), request)
        XCTAssertTrue(request.contains("\r\nHost: 127.0.0.1"))
        XCTAssertTrue(request.contains("\r\nUser-Agent: Airmedy/1.0"))
        XCTAssertTrue(request.contains("\r\nX-Client-Id: abc"))
        XCTAssertTrue(request.contains("\r\nConnection: close"))
    }

    func testFollowsRedirectsThroughPolicyAndLimitsThem() throws {
        let server = try server { request in
            if request.hasPrefix("GET /start ") { return .init(raw: "HTTP/1.1 302 Found\r\nLocation: /final\r\nContent-Length: 0\r\n\r\n") }
            if request.hasPrefix("GET /final ") { return self.ok("done") }
            if request.hasPrefix("GET /away ") { return .init(raw: "HTTP/1.1 301 Moved\r\nLocation: http://forbidden.test/\r\n\r\n") }
            return .init(raw: "HTTP/1.1 307 Again\r\nLocation: /loop\r\nContent-Length: 0\r\n\r\n")
        }
        let http = transport(server)
        let followed = try http.get(URL(string: "http://127.0.0.1/start")!, headers: [:], policy: policy, control: control())
        XCTAssertEqual(followed.status, 200)
        XCTAssertEqual(followed.body, Data("done".utf8))
        XCTAssertThrowsError(try http.get(URL(string: "http://127.0.0.1/away")!, headers: [:], policy: policy, control: control())) {
            XCTAssertTrue("\($0)".contains("forbidden"), "\($0)")
        }
        let before = server.received.count
        XCTAssertThrowsError(try http.get(URL(string: "http://127.0.0.1/loop")!, headers: [:], policy: policy, control: control())) {
            XCTAssertTrue("\($0)".contains("too many redirects"), "\($0)")
        }
        XCTAssertEqual(server.received.count - before, 5)
    }

    func testRejectsUndeclaredHostBeforeConnecting() throws {
        let server = try server { _ in self.ok("no") }
        XCTAssertThrowsError(try transport(server).get(URL(string: "http://localhost/")!, headers: [:], policy: policy,
                                                       control: control()))
        XCTAssertTrue(server.received.isEmpty)
    }

    func testTimesOutAndCancelsStalledResponses() throws {
        let server = try server { _ in nil }
        let started = ContinuousClock.now
        XCTAssertThrowsError(try transport(server, timeout: 0.5).get(URL(string: "http://127.0.0.1/hang")!, headers: [:],
                                                                     policy: policy, control: control())) {
            XCTAssertTrue("\($0)".contains("timed out"), "\($0)")
        }
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(3))

        let call = control()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { call.cancel() }
        XCTAssertThrowsError(try transport(server).get(URL(string: "http://127.0.0.1/hang")!, headers: [:], policy: policy,
                                                       control: call)) {
            XCTAssertTrue($0 is CancellationError, "\($0)")
        }
    }

    func testParsesFramingAndRejectsMalformedOrOversizedResponses() throws {
        func parse(_ raw: String, atEnd: Bool = false, limit: Int = 100) throws -> PlainHTTPPluginClient.Response? {
            try PlainHTTPPluginClient.parse(Data(raw.utf8), atEnd: atEnd, limit: limit)
        }
        XCTAssertEqual(try parse("HTTP/1.1 200 OK\r\nContent-Length: 3\r\n\r\nabcdef")?.body, Data("abc".utf8))
        XCTAssertNil(try parse("HTTP/1.1 200 OK\r\nContent-Length: 3\r\n\r\nab"))
        XCTAssertNil(try parse("HTTP/1.1 200 OK\r\nContent-Le"))
        XCTAssertEqual(try parse("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n3;ext=1\r\nabc\r\n2\r\nde\r\n0\r\nX-T: 1\r\n\r\n")?.body,
                       Data("abcde".utf8))
        XCTAssertNil(try parse("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n3\r\nab"))
        XCTAssertEqual(try parse("HTTP/1.0 200 OK\r\n\r\nuntil close", atEnd: true)?.body, Data("until close".utf8))
        XCTAssertNil(try parse("HTTP/1.0 200 OK\r\n\r\nuntil close"))
        XCTAssertEqual(try parse("HTTP/1.1 204 No Content\r\n\r\n")?.status, 204)
        XCTAssertEqual(try parse("HTTP/1.1 302 Found\r\nLocation: /next\r\nContent-Length: 0\r\n\r\n")?.location, "/next")

        let failures = [
            ("HTTP/1.1 200 OK\r\nContent-Length: 3\r\n\r\nab", true, 100),
            ("HTTP/1.1 200 OK\r\nContent-Length: 101\r\n\r\n", false, 100),
            ("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n65\r\n", false, 100),
            ("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\nzz\r\n", false, 100),
            ("HTTP/1.1 200 OK\r\nTransfer-Encoding: gzip\r\n\r\n", false, 100),
            ("HTTP/1.1 200 OK\r\n\r\n" + String(repeating: "a", count: 101), true, 100),
            ("SSH-2.0 nope\r\n\r\n", false, 100),
            ("HTTP/1.1 200 OK\r\nbroken header\r\n\r\n", false, 100),
            ("HTTP/1.1 200", true, 100),
        ]
        for (raw, atEnd, limit) in failures {
            XCTAssertThrowsError(try parse(raw, atEnd: atEnd, limit: limit), raw.debugDescription)
        }
    }

    func testRequestRejectsHeaderInjection() throws {
        let components = URLComponents(string: "http://example.com/a")!
        XCTAssertThrowsError(try PlainHTTPPluginClient.request(components: components, host: "example.com",
                                                               headers: ["X-Client-Id": "a\r\nInjected: 1"]))
        XCTAssertThrowsError(try PlainHTTPPluginClient.request(components: components, host: "example.com",
                                                               headers: ["Bad: Name": "a"]))
        let request = String(decoding: try PlainHTTPPluginClient.request(components: URLComponents(string: "http://example.com")!,
                                                                         host: "example.com", headers: [:]), as: UTF8.self)
        XCTAssertTrue(request.hasPrefix("GET / HTTP/1.1\r\nHost: example.com\r\n"), request)
    }
}
