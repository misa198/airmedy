import Foundation
import Synchronization

/// Cancellation and deadline for one plugin call, shared by the Lua thread, the instruction
/// hook and an in-flight HTTP request.
nonisolated final class LuaCallControl: Sendable {
    private struct State {
        var cancelled = false
        var onCancel: (@Sendable () -> Void)?
    }

    let deadline: ContinuousClock.Instant
    private let state = Mutex(State())

    init(deadline: ContinuousClock.Instant) { self.deadline = deadline }

    var isCancelled: Bool { state.withLock { $0.cancelled } }
    var isExpired: Bool { ContinuousClock.now >= deadline }
    var shouldStop: Bool { isCancelled || isExpired }

    func cancel() {
        let handler = state.withLock { state -> (@Sendable () -> Void)? in
            state.cancelled = true
            defer { state.onCancel = nil }
            return state.onCancel
        }
        handler?()
    }

    /// Runs `handler` on cancellation, immediately if already cancelled. Nil clears it.
    func setCancelHandler(_ handler: (@Sendable () -> Void)?) {
        let runNow = state.withLock { state -> Bool in
            if state.cancelled { return true }
            state.onCancel = handler
            return false
        }
        if runNow { handler?() }
    }
}

/// Exact-host allowlist for plugin requests and every redirect (desktop `LuaProvider.checkURL`).
nonisolated struct LyricsPluginURLPolicy: Sendable {
    let allowedHosts: [String]
    var requiresHTTPS = false
    var startHTTPSRequest: (@Sendable (String, ContinuousClock.Instant, LuaCallControl, () -> Void) throws -> Void)?

    @discardableResult
    func check(_ url: URL) throws -> String {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme == "https" || (!requiresHTTPS && components.scheme == "http") else {
            throw LyricsPluginError("unsupported HTTP scheme")
        }
        guard components.user == nil, components.password == nil, components.port == nil else {
            throw LyricsPluginError("HTTP credentials or port forbidden")
        }
        let host = components.host ?? ""
        guard allowedHosts.contains(host) else { throw LyricsPluginError("HTTP host \"\(host)\" forbidden") }
        return host
    }
}

nonisolated enum PluginHTTPMethod: String, CaseIterable, Sendable {
    case get = "GET"
    case post = "POST"
    case put = "PUT"
    case patch = "PATCH"
    case delete = "DELETE"
}

/// Blocking HTTP used from a plugin's Lua thread.
nonisolated protocol LyricsPluginHTTP: Sendable {
    func request(_ method: PluginHTTPMethod, _ url: URL, body: Data?, headers: [String: String],
                 policy: LyricsPluginURLPolicy, control: LuaCallControl) throws -> (status: Int, body: Data)
}

/// Plugin transport: 10-second total timeout, at most four redirects that each pass the policy,
/// and a 1 MiB response cap. HTTPS uses an ephemeral `URLSession` (no cookies or cache) under App
/// Transport Security; plain HTTP to a declared host uses `PlainHTTPPluginClient`, so ATS stays
/// on for the rest of the app. Redirects are followed here so either hop may change scheme.
nonisolated struct URLSessionLyricsPluginHTTP: LyricsPluginHTTP {
    static let maxRequestBytes = 1 << 20
    static let maxResponseBytes = 1 << 20
    static let maxRedirects = 4
    static let redirectStatuses: Set<Int> = [301, 302, 303, 307, 308]

    var timeout: TimeInterval = 10
    var plainHTTP = PlainHTTPPluginClient()

    func request(_ method: PluginHTTPMethod, _ url: URL, body: Data?, headers: [String: String],
                 policy: LyricsPluginURLPolicy, control: LuaCallControl) throws -> (status: Int, body: Data) {
        let deadline = min(control.deadline, ContinuousClock.now + .milliseconds(Int(timeout * 1000)))
        var current = url
        var redirects = 0
        while true {
            let host = try policy.check(current)
            if control.isCancelled { throw CancellationError() }
            let response = current.scheme == "http"
                ? try plainHTTP.send(method, current, body: body, headers: headers, deadline: deadline,
                                     limit: Self.maxResponseBytes, control: control)
                : try secureRequest(method, current, host: host, body: body, headers: headers, policy: policy,
                                    deadline: deadline, control: control)
            // Return redirects for writes so they cannot replay a mutation or forward its body.
            guard method == .get, Self.redirectStatuses.contains(response.status), let location = response.location else {
                return (response.status, response.body)
            }
            // Desktop CheckRedirect refuses once five requests were made.
            redirects += 1
            guard redirects <= Self.maxRedirects else { throw LyricsPluginError("too many redirects") }
            guard let next = URL(string: location, relativeTo: current)?.absoluteURL else {
                throw LyricsPluginError("invalid redirect location")
            }
            current = next
        }
    }

    private func secureRequest(_ method: PluginHTTPMethod, _ url: URL, host: String, body: Data?,
                               headers: [String: String], policy: LyricsPluginURLPolicy,
                               deadline: ContinuousClock.Instant, control: LuaCallControl) throws -> PlainHTTPPluginClient.Response {
        let seconds = Self.secondsUntil(deadline)
        guard seconds > 0 else { throw LyricsPluginError("HTTP request timed out") }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = seconds
        configuration.timeoutIntervalForRequest = seconds
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        let delegate = RequestDelegate(limit: Self.maxResponseBytes)
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        request.httpMethod = method.rawValue
        request.httpBody = body
        request.setValue("Airmedy/1.0", forHTTPHeaderField: "User-Agent")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        let task = session.dataTask(with: request)
        let start = {
            control.setCancelHandler { task.cancel() }
            task.resume()
        }
        defer { control.setCancelHandler(nil) }
        if let limit = policy.startHTTPSRequest {
            try limit(host, deadline, control, start)
        } else {
            start()
        }
        let requestTime = Self.secondsUntil(deadline)
        if requestTime <= 0 || delegate.done.wait(timeout: .now() + requestTime) == .timedOut {
            task.cancel()
            throw LyricsPluginError("HTTP request timed out")
        }
        if control.isCancelled { throw CancellationError() }
        return try delegate.result()
    }

    private static func secondsUntil(_ deadline: ContinuousClock.Instant) -> Double {
        let remaining = (deadline - ContinuousClock.now).components
        return Double(remaining.seconds) + Double(remaining.attoseconds) / 1e18
    }

    private final class RequestDelegate: NSObject, URLSessionDataDelegate, Sendable {
        private struct State {
            var status = 0
            var location: String?
            var body = Data()
            var failure: Error?
        }

        let done = DispatchSemaphore(value: 0)
        private let limit: Int
        private let state = Mutex(State())

        init(limit: Int) { self.limit = limit }

        func result() throws -> PlainHTTPPluginClient.Response {
            try state.withLock { state in
                if let failure = state.failure { throw failure }
                return PlainHTTPPluginClient.Response(status: state.status, location: state.location, body: state.body)
            }
        }

        private func fail(_ error: Error, task: URLSessionTask) {
            state.withLock { if $0.failure == nil { $0.failure = error } }
            task.cancel()
        }

        /// Hands the redirect response back to the shared redirect policy.
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
            let http = response as? HTTPURLResponse
            state.withLock {
                $0.status = http?.statusCode ?? 0
                $0.location = http?.value(forHTTPHeaderField: "Location")
            }
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            let exceeded = state.withLock { state -> Bool in
                state.body.append(data)
                return state.body.count > limit
            }
            if exceeded { fail(LyricsPluginError("HTTP response too large"), task: dataTask) }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if let error { state.withLock { if $0.failure == nil { $0.failure = error } } }
            done.signal()
        }
    }
}
