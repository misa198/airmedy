import CryptoKit
import Foundation

/// API key/secret bundled at build time from the git-ignored `LastFmSecrets.plist`
/// (desktop `internal/app/config/secrets.go`). Missing values leave Last.fm unconfigured.
nonisolated struct LastFmCredentials: Sendable, Equatable {
    let apiKey: String
    let apiSecret: String

    var isConfigured: Bool { !apiKey.isEmpty && !apiSecret.isEmpty }

    static func bundled(_ bundle: Bundle = .main) -> LastFmCredentials {
        guard let url = bundle.url(forResource: "LastFmSecrets", withExtension: "plist"),
              let data = try? Data(contentsOf: url),
              let values = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return LastFmCredentials(apiKey: "", apiSecret: "")
        }
        return LastFmCredentials(apiKey: (values["APIKey"] as? String) ?? "", apiSecret: (values["APISecret"] as? String) ?? "")
    }
}

/// Builds signed Last.fm 2.0 requests. Signature rules follow the desktop service:
/// sort parameter names, skip `format`, `callback` and `api_sig`, append the secret, MD5 hex.
nonisolated struct LastFmRequestBuilder: Sendable {
    static let apiBase = URL(string: "https://ws.audioscrobbler.com/2.0/")!
    static let authBase = URL(string: "https://www.last.fm/api/auth/")!

    let credentials: LastFmCredentials

    func authorizationURL(callback: URL) -> URL {
        var components = URLComponents(url: Self.authBase, resolvingAgainstBaseURL: false)!
        components.percentEncodedQuery = Self.encode([("api_key", credentials.apiKey), ("cb", callback.absoluteString)])
        return components.url!
    }

    func signature(_ params: [String: String]) -> String {
        var base = ""
        for key in params.keys.sorted(by: { $0.utf8.lexicographicallyPrecedes($1.utf8) })
        where key != "format" && key != "callback" && key != "api_sig" {
            base += key + params[key]!
        }
        base += credentials.apiSecret
        return Insecure.MD5.hash(data: Data(base.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func get(_ params: [String: String], signed: Bool) -> URLRequest {
        var components = URLComponents(url: Self.apiBase, resolvingAgainstBaseURL: false)!
        components.percentEncodedQuery = Self.encode(prepared(params, signed: signed))
        return URLRequest(url: components.url!)
    }

    func post(_ params: [String: String]) -> URLRequest {
        var request = URLRequest(url: Self.apiBase)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(Self.encode(prepared(params, signed: true)).utf8)
        return request
    }

    func trackParams(method: String, track: LastFmTrack, session: LastFmSession, includeDetails: Bool) -> [String: String] {
        var params = ["method": method, "sk": session.key, "artist": track.artist, "track": track.title]
        guard includeDetails else { return params }
        if let album = track.album { params["album"] = album }
        if let albumArtist = track.albumArtist { params["albumArtist"] = albumArtist }
        if let number = track.trackNumber { params["trackNumber"] = String(number) }
        if let duration = track.duration { params["duration"] = String(duration) }
        return params
    }

    private func prepared(_ params: [String: String], signed: Bool) -> [(String, String)] {
        var all = params
        all["api_key"] = credentials.apiKey
        all["format"] = "json"
        if signed { all["api_sig"] = signature(all) }
        return all.sorted { $0.key.utf8.lexicographicallyPrecedes($1.key.utf8) }.map { ($0.key, $0.value) }
    }

    /// Form encoding that escapes every reserved character, including `+`, `&` and `=`.
    static func encode(_ pairs: [(String, String)]) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        func escape(_ value: String) -> String { value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "" }
        return pairs.map { escape($0.0) + "=" + escape($0.1) }.joined(separator: "&")
    }
}

/// URLSession adapter for the Last.fm web service.
nonisolated struct LastFmHTTPClient: LastFmAPI {
    private let log: AppLog
    private let builder: LastFmRequestBuilder
    private let session: URLSession

    init(credentials: LastFmCredentials, session: URLSession = .shared, log: AppLog = AppLog("lastfm")) {
        builder = LastFmRequestBuilder(credentials: credentials)
        self.session = session
        self.log = log
    }

    var isConfigured: Bool { builder.credentials.isConfigured }

    func authorizationURL(callback: URL) throws -> URL {
        guard isConfigured else { throw LastFmError.notConfigured }
        return builder.authorizationURL(callback: callback)
    }

    func session(token: String) async throws -> LastFmSession {
        guard isConfigured else { throw LastFmError.notConfigured }
        let data = try await send(builder.get(["method": "auth.getSession", "token": token], signed: true))
        guard let body = try? JSONDecoder().decode(SessionResponse.self, from: data),
              let username = body.session?.name, !username.isEmpty,
              let key = body.session?.key, !key.isEmpty else { throw LastFmError.invalidResponse }
        return LastFmSession(username: username, key: key)
    }

    func avatarURL(username: String) async throws -> URL? {
        guard isConfigured else { throw LastFmError.notConfigured }
        let data = try await send(builder.get(["method": "user.getInfo", "user": username], signed: false))
        guard let body = try? JSONDecoder().decode(UserInfoResponse.self, from: data) else { throw LastFmError.invalidResponse }
        // Desktop uses the last (largest) image entry. Only HTTPS images are rendered.
        guard let text = body.user?.image?.last?.text, let url = URL(string: text), url.scheme == "https" else { return nil }
        return url
    }

    func updateNowPlaying(_ track: LastFmTrack, session: LastFmSession) async throws {
        try await submit(builder.trackParams(method: "track.updateNowPlaying", track: track, session: session, includeDetails: true))
    }

    func scrobble(_ track: LastFmTrack, startedAt: Date, session: LastFmSession) async throws {
        var params = builder.trackParams(method: "track.scrobble", track: track, session: session, includeDetails: true)
        params["timestamp"] = String(Int64(startedAt.timeIntervalSince1970.rounded(.down)))
        let data = try await submit(params)
        // HTTP 200 can still carry an ignored scrobble (bad timestamp, ignored artist, daily cap).
        if let code = Self.ignoredScrobbleCode(data) {
            log.warning("Last.fm track.scrobble ignored: code \(code)")
            throw LastFmError.scrobbleIgnored(code: code)
        }
    }

    /// `scrobbles.@attr.ignored > 0` → the first non-zero `ignoredMessage.code`, else nil.
    static func ignoredScrobbleCode(_ data: Data) -> Int? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let scrobbles = root["scrobbles"] as? [String: Any] else { return nil }
        func int(_ value: Any?) -> Int? { (value as? Int) ?? (value as? String).flatMap(Int.init) }
        let attr = scrobbles["@attr"] as? [String: Any]
        guard (int(attr?["ignored"]) ?? 0) > 0 else { return nil }
        let entries = (scrobbles["scrobble"] as? [[String: Any]]) ?? [scrobbles["scrobble"] as? [String: Any]].compactMap { $0 }
        let codes = entries.compactMap { int(($0["ignoredMessage"] as? [String: Any])?["code"]) }
        return codes.first { $0 != 0 } ?? -1
    }

    func setLoved(_ loved: Bool, track: LastFmTrack, session: LastFmSession) async throws {
        try await submit(builder.trackParams(method: loved ? "track.love" : "track.unlove", track: track, session: session, includeDetails: false))
    }

    @discardableResult
    private func submit(_ params: [String: String]) async throws -> Data {
        guard isConfigured else { throw LastFmError.notConfigured }
        do {
            let data = try await send(builder.post(params))
            log.debug("Last.fm \(params["method"] ?? "") sent")
            return data
        } catch {
            // Never log session keys, tokens or signatures.
            let failure = error as NSError
            log.warning("Last.fm \(params["method"] ?? "") failed: \(failure.domain) \(failure.code)")
            throw error
        }
    }

    private func send(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        if let failure = try? JSONDecoder().decode(ErrorResponse.self, from: data), let code = failure.error, code != 0 {
            throw LastFmError.api(code: code, message: failure.message ?? "")
        }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw LastFmError.invalidResponse
        }
        return data
    }

    private struct ErrorResponse: Decodable {
        let error: Int?
        let message: String?
    }

    private struct SessionResponse: Decodable {
        struct Session: Decodable {
            let name: String?
            let key: String?
        }
        let session: Session?
    }

    private struct UserInfoResponse: Decodable {
        struct User: Decodable { let image: [Image]? }
        struct Image: Decodable {
            let text: String?
            enum CodingKeys: String, CodingKey { case text = "#text" }
        }
        let user: User?
    }
}
