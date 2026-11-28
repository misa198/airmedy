import Foundation

nonisolated struct MusicBrainzHTTPClient: MusicBrainzTransport {
    private let session: URLSession
    private let userAgent: String
    private let trace: (@Sendable (String) -> Void)?

    init(bundle: Bundle = .main, trace: (@Sendable (String) -> Void)? = nil) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 30
        session = URLSession(configuration: configuration)
        self.trace = trace
        let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        userAgent = "Airmedy/\(version) (https://github.com/misa198/airmedy)"
    }

    func send(_ url: URL) async throws -> MusicBrainzHTTPResponse {
        let started = ContinuousClock.now
        let requestID = trace == nil ? "" : UUID().uuidString
        let endpoint = url.path.split(separator: "/").dropFirst(2).first ?? ""
        trace?("MusicBrainz request GET endpoint=\(endpoint) request_id=\(requestID)")
        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await session.data(for: request, delegate: RejectRedirect())
            guard let http = response as? HTTPURLResponse else { throw MusicBrainzError.invalidResponse }
            trace?("MusicBrainz response GET endpoint=\(endpoint) request_id=\(requestID) status=\(http.statusCode) bytes=\(data.count) duration=\(ContinuousClock.now - started)")
            return MusicBrainzHTTPResponse(status: http.statusCode, body: data,
                                          retryAfter: http.value(forHTTPHeaderField: "Retry-After"))
        } catch {
            let failure = error as NSError
            trace?("MusicBrainz failed GET endpoint=\(endpoint) request_id=\(requestID) error=\(failure.domain):\(failure.code) duration=\(ContinuousClock.now - started)")
            throw error
        }
    }

    // Every request must start through the shared pool.
    private nonisolated final class RejectRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
