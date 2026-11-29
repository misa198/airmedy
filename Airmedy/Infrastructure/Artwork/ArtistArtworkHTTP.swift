import Foundation
import Synchronization

nonisolated enum ArtistArtworkHTTP {
    private static let maxBytes = 8 * 1024 * 1024

    static func download(_ url: URL, allowedHosts: [String], trace: (@Sendable (String) -> Void)? = nil) async throws -> Data {
        let started = ContinuousClock.now
        let requestID = trace == nil ? "" : UUID().uuidString
        let host = url.host() ?? ""
        var status: Int?
        var data = Data()
        var completed = false
        trace?("artist image request GET host=\(host) request_id=\(requestID)")
        defer {
            trace?("artist image response GET host=\(host) request_id=\(requestID) status=\(status.map(String.init) ?? "unavailable") bytes=\(data.count) completed=\(completed) duration=\(ContinuousClock.now - started)")
        }
        let policy = LyricsPluginURLPolicy(allowedHosts: allowedHosts, requiresHTTPS: true)
        try policy.check(url)

        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = 10
        configuration.timeoutIntervalForRequest = 10
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        var request = URLRequest(url: url)
        request.setValue("Airmedy/1.0", forHTTPHeaderField: "User-Agent")
        let (bytes, response) = try await session.bytes(for: request, delegate: Redirects(policy: policy))
        status = (response as? HTTPURLResponse)?.statusCode
        guard let status, (200..<300).contains(status) else {
            throw ArtistArtworkPluginError("Image request failed")
        }
        guard response.expectedContentLength <= maxBytes else {
            throw ArtistArtworkPluginError("Artist image response is too large")
        }
        for try await byte in bytes {
            guard data.count < maxBytes else { throw ArtistArtworkPluginError("Artist image response is too large") }
            data.append(byte)
        }
        try Task.checkCancellation()
        completed = true
        return data
    }

    private final class Redirects: NSObject, URLSessionTaskDelegate, Sendable {
        let policy: LyricsPluginURLPolicy
        private let remaining = Mutex(4)

        init(policy: LyricsPluginURLPolicy) { self.policy = policy }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            guard let url = request.url, (try? policy.check(url)) != nil,
                  remaining.withLock({ count in
                      guard count > 0 else { return false }
                      count -= 1
                      return true
                  }) else {
                completionHandler(nil)
                return
            }
            completionHandler(request)
        }
    }
}

nonisolated struct ArtistArtworkPluginHTTP: LyricsPluginHTTP {
    let transport: any LyricsPluginHTTP
    let trace: (@Sendable (String) -> Void)?

    func request(_ method: PluginHTTPMethod, _ url: URL, body: Data?, headers: [String: String],
                 policy: LyricsPluginURLPolicy, control: LuaCallControl) throws -> (status: Int, body: Data) {
        let started = ContinuousClock.now
        let requestID = trace == nil ? "" : UUID().uuidString
        let host = url.host() ?? ""
        trace?("artist plugin HTTP request \(method.rawValue) host=\(host) request_id=\(requestID)")
        do {
            let response = try transport.request(method, url, body: body, headers: headers, policy: policy, control: control)
            trace?("artist plugin HTTP response \(method.rawValue) host=\(host) request_id=\(requestID) status=\(response.status) bytes=\(response.body.count) duration=\(ContinuousClock.now - started)")
            return response
        } catch {
            let failure = error as NSError
            trace?("artist plugin HTTP failed \(method.rawValue) host=\(host) request_id=\(requestID) error=\(failure.domain):\(failure.code) duration=\(ContinuousClock.now - started)")
            throw error
        }
    }
}
