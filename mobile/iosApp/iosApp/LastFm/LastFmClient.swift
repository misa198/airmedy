import CryptoKit
import Foundation

struct LastFmAccount: Codable, Equatable, Sendable {
    let name: String
    let key: String

    var isValid: Bool { !name.lastFmBlank && !key.lastFmBlank }
}

struct LastFmTrack: Equatable, Sendable {
    let id: String
    let title: String
    let artist: String
    let album: String
    let albumArtist: String
    let number: Int
}

struct LastFmPlayback: Sendable {
    let id = UUID()
    private(set) var startedAt: Int64 = 0

    init(positionMs: Int64, now: Date = .now) {
        seek(positionMs: positionMs, now: now)
    }

    mutating func seek(positionMs: Int64, now: Date = .now) {
        startedAt = Int64(now.timeIntervalSince1970) - positionMs / 1000
    }
}

private extension String {
    var lastFmBlank: Bool { trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

struct LastFmClient: Sendable {
    enum Submission: String, Sendable {
        case nowPlaying = "track.updateNowPlaying"
        case scrobble = "track.scrobble"
        case love = "track.love"
        case unlove = "track.unlove"
    }

    enum Failure: Error {
        case invalidResponse, rejected
    }

    private static let callback = "airmedy://lastfm/auth"
    private static let endpoint = URL(string: "https://ws.audioscrobbler.com/2.0/")!
    private static let session = URLSession(configuration: .ephemeral)
    private let apiKey: String
    private let secret: String
    private let transport: @Sendable (URLRequest) async throws -> (Data, URLResponse)

    init(apiKey: String, secret: String,
         transport: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse) = { request in
             try await LastFmClient.session.data(for: request, delegate: LastFmRedirectPolicy())
         }) {
        self.apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.secret = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        self.transport = transport
    }

    init(bundle: Bundle) {
        let values = bundle.url(forResource: "LastFmSecrets", withExtension: "plist")
            .flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? PropertyListDecoder().decode([String: String].self, from: $0) }
        self.init(apiKey: values?["APIKey"] ?? "", secret: values?["APISecret"] ?? "")
    }

    var configured: Bool { !apiKey.isEmpty && !secret.isEmpty }

    var authorizationURL: URL? {
        guard configured else { return nil }
        return URL(string: "https://www.last.fm/api/auth/?"
                   + Self.form(["api_key": apiKey, "cb": Self.callback]))
    }

    static func isCallback(_ url: URL) -> Bool {
        url.scheme == "airmedy" && url.host == "lastfm" && url.path == "/auth"
    }

    static func token(from url: URL) -> String? {
        guard isCallback(url), url.user == nil, url.password == nil, url.port == nil, url.fragment == nil,
              let tokens = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.filter({ $0.name == "token" }),
              tokens.count == 1, let token = tokens.first?.value,
              (1...256).contains(token.utf8.count),
              token.utf8.allSatisfy({
                  (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) ||
                      [45, 46, 95, 126].contains($0)
              }) else { return nil }
        return token
    }

    func account(token: String) async throws -> LastFmAccount {
        let response = try await send("auth.getSession", fields: ["token": token], post: false)
        guard let session = response["session"] as? [String: Any],
              let name = session["name"] as? String, let key = session["key"] as? String else {
            throw Failure.invalidResponse
        }
        let account = LastFmAccount(name: name, key: key)
        guard account.isValid else { throw Failure.invalidResponse }
        return account
    }

    func avatarURL(username: String) async throws -> URL? {
        let response = try await send("user.getInfo", fields: ["user": username], post: false)
        let images = (response["user"] as? [String: Any])?["image"] as? [[String: Any]] ?? []
        return images.reversed().lazy.compactMap { image -> URL? in
            guard let value = image["#text"] as? String, let url = URL(string: value),
                  url.scheme == "https", url.host != nil, url.user == nil, url.password == nil else { return nil }
            return url
        }.first
    }

    func submit(_ method: Submission, track: LastFmTrack, account: LastFmAccount,
                durationMs: Int64 = 0, timestamp: Int64? = nil) async throws {
        guard configured, !track.title.lastFmBlank, !track.artist.lastFmBlank else { return }
        var fields = ["sk": account.key, "artist": track.artist, "track": track.title]
        if method == .nowPlaying || method == .scrobble {
            if !track.album.lastFmBlank, track.album != "Unknown Album" { fields["album"] = track.album }
            if !track.albumArtist.lastFmBlank { fields["albumArtist"] = track.albumArtist }
            if track.number > 0 { fields["trackNumber"] = String(track.number) }
            if durationMs > 0 { fields["duration"] = String(durationMs / 1000) }
        }
        if let timestamp, method == .scrobble { fields["timestamp"] = String(timestamp) }
        let response = try await send(method.rawValue, fields: fields)
        if method == .scrobble,
           let attributes = (response["scrobbles"] as? [String: Any])?["@attr"] as? [String: Any],
           Int(String(describing: attributes["ignored"] ?? 0)) ?? 0 > 0 {
            throw Failure.rejected
        }
    }

    private func request(_ method: String, fields: [String: String], post: Bool = true) -> URLRequest {
        var parameters = fields
        parameters["method"] = method
        parameters["api_key"] = apiKey
        parameters["api_sig"] = Self.signature(parameters, secret: secret)
        parameters["format"] = "json"
        let form = Self.form(parameters)
        var url = Self.endpoint
        if !post {
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
            components.percentEncodedQuery = form
            url = components.url!
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("Airmedy-iOS", forHTTPHeaderField: "User-Agent")
        if post {
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data(form.utf8)
        }
        return request
    }

    private static func signature(_ parameters: [String: String], secret: String) -> String {
        let signed = parameters.filter { !["format", "callback", "api_sig"].contains($0.key) }
        let value = signed.sorted { $0.key < $1.key }.map { $0.key + $0.value }.joined() + secret
        return Insecure.MD5.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func form(_ fields: [String: String]) -> String {
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return fields.sorted { $0.key < $1.key }.map { key, value in
            "\(key.addingPercentEncoding(withAllowedCharacters: unreserved)!)=\(value.addingPercentEncoding(withAllowedCharacters: unreserved)!)"
        }.joined(separator: "&")
    }

    private func send(_ method: String, fields: [String: String], post: Bool = true) async throws -> [String: Any] {
        let (data, response) = try await transport(request(method, fields: fields, post: post))
        guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode),
              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw Failure.invalidResponse
        }
        guard object["error"] == nil else { throw Failure.rejected }
        return object
    }
}

private final class LastFmRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        nil
    }
}
