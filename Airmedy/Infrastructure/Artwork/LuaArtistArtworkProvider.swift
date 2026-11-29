import Foundation
import NativeLua

nonisolated struct ArtistArtworkPluginManifest: Decodable, Sendable {
    struct HostRateLimit: Decodable, Sendable {
        let minIntervalMilliseconds: Int

        private enum CodingKeys: String, CodingKey {
            case minIntervalMilliseconds = "min_interval_ms"
        }
    }

    let apiVersion: Int
    let type: String
    let id: String
    let name: String
    let version: String?
    let homepage: String?
    let entry: String
    let allowedHosts: [String]
    let imageHosts: [String]?
    let requiresMusicBrainz: Bool?
    let rateLimits: [String: HostRateLimit]?

    private enum CodingKeys: String, CodingKey {
        case apiVersion = "api_version", type, id, name, version, homepage, entry, allowedHosts = "allowed_hosts"
        case requiresMusicBrainz = "requires_musicbrainz"
        case rateLimits = "rate_limits"
        case imageHosts = "image_hosts"
    }

    static func decode(_ data: Data) throws -> Self {
        guard data.count <= LuaPluginFiles.maxManifestBytes else {
            throw ArtistArtworkPluginError("Plugin manifest is too large")
        }
        let manifest = try JSONDecoder().decode(Self.self, from: data)
        guard manifest.version?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != true,
              manifest.apiVersion == 1, manifest.type == "artist_artwork_provider", manifest.entry == "main.lua",
              LuaPluginID.isValid(manifest.id), !manifest.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !manifest.allowedHosts.isEmpty,
              (manifest.allowedHosts + (manifest.imageHosts ?? [])).allSatisfy({
                  $0.wholeMatch(of: #/[a-z0-9](?:[a-z0-9-]*[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]*[a-z0-9])?)*/#) != nil
              }) else {
            throw ArtistArtworkPluginError("Invalid or unsupported artist artwork plugin manifest")
        }
        for (host, limit) in manifest.rateLimits ?? [:] {
            guard manifest.allowedHosts.contains(host),
                  limit.minIntervalMilliseconds > 0 else {
                throw ArtistArtworkPluginError("Invalid artist artwork plugin rate limit")
            }
        }
        return manifest
    }
}

nonisolated struct LuaArtistArtworkProvider: ArtistArtworkProvider {
    private static let maxResults = 50
    private static let maxFieldBytes = 8192

    let manifest: ArtistArtworkPluginManifest
    var name: String { manifest.name }
    var requiresMusicBrainz: Bool { manifest.requiresMusicBrainz ?? false }
    var imageHosts: [String] { manifest.imageHosts ?? manifest.allowedHosts }
    private let script: Data
    private let installationID: String
    private let http: any LyricsPluginHTTP
    private let limiter: ArtistArtworkRequestLimiter

    init(manifest: ArtistArtworkPluginManifest, script: Data, installationID: String, http: any LyricsPluginHTTP,
         limiter: ArtistArtworkRequestLimiter) async throws {
        guard script.count <= LuaPluginRuntime.maxScriptBytes else {
            throw ArtistArtworkPluginError("Plugin script is too large")
        }
        self.manifest = manifest
        self.script = script
        self.installationID = installationID
        self.http = http
        self.limiter = limiter
        _ = try await run(query: nil)
    }

    func search(_ query: ArtistArtworkQuery) async throws -> [ArtistArtworkCandidate] {
        let name = query.artistName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard name.utf8.count <= Self.maxFieldBytes, !name.isEmpty || query.musicBrainzArtistID != nil else {
            throw ArtistArtworkPluginError("Supply an artist name or MusicBrainz artist ID")
        }
        var input = query
        input.artistName = name.isEmpty ? nil : name
        return try await run(query: input)
    }

    private func run(query: ArtistArtworkQuery?) async throws -> [ArtistArtworkCandidate] {
        let timeout = query == nil ? LuaPluginRuntime.validationTimeout : LuaPluginRuntime.callTimeout
        let control = LuaCallControl(deadline: .now + timeout)
        let policy = LyricsPluginURLPolicy(allowedHosts: manifest.allowedHosts, requiresHTTPS: true,
                                          startHTTPSRequest: { host, deadline, control, start in
            guard let limit = manifest.rateLimits?[host] else { return start() }
            try limiter.startRequest(pluginID: manifest.id, host: host, interval: .milliseconds(limit.minIntervalMilliseconds),
                                     deadline: deadline, control: control, start: start)
        })
        let id = query == nil ? LuaPluginRuntime.placeholderInstallationID : installationID
        let results = try await LuaPluginRuntime.run(name: "artist-artwork-plugin.\(manifest.id)", control: control,
                                                     policy: policy, installationID: id,
                                                     validation: query == nil, http: http) { state in
            try execute(state: state, query: query, control: control)
        }
        try Task.checkCancellation()
        return results
    }

    private func execute(state: OpaquePointer, query: ArtistArtworkQuery?, control: LuaCallControl) throws -> [ArtistArtworkCandidate] {
        var error = [CChar](repeating: 0, count: 2048)
        let success = error.withUnsafeMutableBufferPointer { error in
            script.withUnsafeBytes { script in
                let chunk = am_lua_bytes(data: script.baseAddress?.assumingMemoryBound(to: CChar.self), length: script.count)
                guard let query else { return am_lua_run_artist(state, chunk, nil, error.baseAddress, error.count) }
                let name = Array((query.artistName ?? "").utf8)
                let mbid = Array((query.musicBrainzArtistID?.uuidString.lowercased() ?? "").utf8)
                let disambiguation = Array((query.disambiguation ?? "").utf8)
                let wikidataID = Array((query.wikidataID ?? "").utf8)
                return name.withUnsafeBufferPointer { name in
                    mbid.withUnsafeBufferPointer { mbid in
                        disambiguation.withUnsafeBufferPointer { disambiguation in
                            wikidataID.withUnsafeBufferPointer { wikidataID in
                                var input = am_lua_artist_query(
                                    artist_name: LuaPluginRuntime.bytes(name),
                                    musicbrainz_artist_id: LuaPluginRuntime.bytes(mbid),
                                    disambiguation: LuaPluginRuntime.bytes(disambiguation),
                                    wikidata_id: LuaPluginRuntime.bytes(wikidataID)
                                )
                                return am_lua_run_artist(state, chunk, &input, error.baseAddress, error.count)
                            }
                        }
                    }
                }
            }
        }
        if control.isCancelled { throw CancellationError() }
        if control.isExpired { throw ArtistArtworkPluginError("Artist artwork plugin timed out") }
        guard success else { throw ArtistArtworkPluginError(LuaPluginRuntime.message(error)) }
        guard query != nil else { return [] }

        var output = [am_lua_artist_image](repeating: am_lua_artist_image(), count: Self.maxResults)
        var count: Int32 = 0
        let status = error.withUnsafeMutableBufferPointer {
            am_lua_artist_results(state, &output, Int32(Self.maxResults), &count, $0.baseAddress, $0.count)
        }
        guard status == AM_LUA_RESULTS_OK else {
            throw ArtistArtworkPluginError(status == AM_LUA_RESULTS_SHAPE
                ? "Search must return an array of up to \(Self.maxResults) artist images"
                : LuaPluginRuntime.message(error))
        }
        return try output.prefix(Int(count)).map(Self.candidate)
    }

    private static func candidate(_ image: am_lua_artist_image) throws -> ArtistArtworkCandidate {
        let artistName = try field(image.artist_name)
        let externalID = try field(image.external_id)
        let imageURL = try httpsURL(image.image_url)
        let sourceURL = try httpsURL(image.source_url)
        let disambiguation = image.disambiguation.data == nil ? nil : try field(image.disambiguation)
        var mbid: UUID?
        if image.musicbrainz_artist_id.data != nil {
            mbid = UUID(uuidString: try field(image.musicbrainz_artist_id))
            guard mbid != nil else { throw ArtistArtworkPluginError("Invalid MusicBrainz artist ID") }
        }
        return ArtistArtworkCandidate(artistName: artistName, externalID: externalID, imageURL: imageURL,
                                      sourceURL: sourceURL, musicBrainzArtistID: mbid, disambiguation: disambiguation)
    }

    private static func field(_ bytes: am_lua_bytes) throws -> String {
        guard bytes.length <= maxFieldBytes, let value = String(data: LuaPluginRuntime.data(bytes), encoding: .utf8),
              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !value.utf8.contains(0) else {
            throw ArtistArtworkPluginError("Invalid artist image field")
        }
        return value
    }

    private static func httpsURL(_ bytes: am_lua_bytes) throws -> URL {
        guard let url = URL(string: try field(bytes), encodingInvalidCharacters: false),
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "https", let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.port == nil else {
            throw ArtistArtworkPluginError("Artist image URLs must use HTTPS")
        }
        return url
    }
}
