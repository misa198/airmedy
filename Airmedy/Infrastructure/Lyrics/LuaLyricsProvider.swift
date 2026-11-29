import Foundation
import NativeLua

/// `plugin.json` (plugin API v1, see `catalog/lyrics-plugins/README.md`).
nonisolated struct LyricsPluginManifest: Decodable, Sendable {
    static let maxBytes = LuaPluginFiles.maxManifestBytes

    var apiVersion: Int
    var type: String
    var id: String
    var name: String
    var version: String?
    var homepage: String?
    var entry: String
    var allowedHosts: [String]
    var formats: [String]

    private enum CodingKeys: String, CodingKey {
        case apiVersion = "api_version", type, id, name, version, homepage, entry, allowedHosts = "allowed_hosts", formats
    }

    var supportedFormats: [LyricsFormat] { formats.compactMap(LyricsFormat.init(rawValue:)) }

    static func decode(_ data: Data, directoryName: String) throws -> LyricsPluginManifest {
        guard data.count <= maxBytes else { throw LyricsPluginError("plugin manifest too large") }
        let manifest: LyricsPluginManifest
        do {
            manifest = try JSONDecoder().decode(LyricsPluginManifest.self, from: data)
        } catch {
            throw LyricsPluginError("parse plugin manifest: \(error.localizedDescription)")
        }
        guard manifest.version?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != true,
              manifest.apiVersion == 1, manifest.type == "lyrics_provider", LuaPluginID.isValid(manifest.id),
              !manifest.name.isEmpty, manifest.entry == "main.lua", !manifest.allowedHosts.isEmpty,
              !manifest.formats.isEmpty, manifest.id == directoryName else {
            throw LyricsPluginError("unsupported or invalid lyrics plugin manifest")
        }
        for host in manifest.allowedHosts {
            guard !host.isEmpty, host.rangeOfCharacter(from: CharacterSet(charactersIn: "/:@")) == nil,
                  host.lowercased() == host else {
                throw LyricsPluginError("invalid allowed host")
            }
        }
        guard Set(manifest.formats).count == manifest.formats.count else {
            throw LyricsPluginError("duplicate manifest format")
        }
        guard manifest.supportedFormats.count == manifest.formats.count else {
            throw LyricsPluginError("invalid lyric format")
        }
        return manifest
    }
}

/// Lua lyrics provider (desktop `infra/lyrics/plugin.go`). Each call gets a fresh sandboxed
/// state on its own thread, a 12-second deadline and caller cancellation; the provider value is
/// an immutable snapshot of the manifest and script.
nonisolated struct LuaLyricsProvider: LyricsProvider {
    static let maxScriptBytes = LuaPluginRuntime.maxScriptBytes
    static let placeholderInstallationID = LuaPluginRuntime.placeholderInstallationID

    let manifest: LyricsPluginManifest
    let script: Data
    let installationID: String
    private let http: any LyricsPluginHTTP
    private let trace: (@Sendable (String) -> Void)?

    var id: String { manifest.id }

    /// Validates the manifest, script size, compilation and module interface without network.
    init(manifest data: Data, script: Data, directoryName: String, installationID: String,
         http: any LyricsPluginHTTP, trace: (@Sendable (String) -> Void)? = nil) async throws {
        manifest = try LyricsPluginManifest.decode(data, directoryName: directoryName)
        guard script.count <= Self.maxScriptBytes else { throw LyricsPluginError("plugin entry too large") }
        self.script = script
        self.installationID = installationID
        self.http = http
        self.trace = trace
        do {
            _ = try await run(method: nil, input: nil, timeout: LuaPluginRuntime.validationTimeout)
        } catch let error as LyricsPluginError {
            throw LyricsPluginError("validate plugin interface: \(error.message)")
        }
    }

    @concurrent func fetch(_ track: LyricsTrackQuery) async throws -> [LyricsSearchResult] {
        guard [track.title, track.artist, track.album, track.isrc].map(\.utf8.count).reduce(0, +) <= 8192 else {
            throw LyricsPluginError("track input too large")
        }
        let raw = try await run(method: "fetch", input: track, timeout: LuaPluginRuntime.callTimeout)
        var seen = Set<String>()
        var results: [LyricsSearchResult] = []
        for lyric in raw {
            guard seen.insert(lyric.format).inserted else { throw LyricsPluginError("duplicate lyric format") }
            if let result = try parse(lyric) { results.append(result) }
        }
        return results
    }

    @concurrent func search(title: String, artist: String, duration: Int, isrc: String) async throws -> [LyricsSearchResult] {
        guard title.utf8.count + artist.utf8.count + isrc.utf8.count <= 8192 else {
            throw LyricsPluginError("search input too large")
        }
        let query = LyricsTrackQuery(title: title, artist: artist, isrc: isrc, durationSeconds: duration)
        return try await run(method: "search", input: query, timeout: LuaPluginRuntime.callTimeout).compactMap(parse)
    }

    // MARK: Results

    struct RawLyric: Sendable {
        var title, artist, format, content: String
        var id: String?
        var credit: String?
        var contentBytes: Int
        var duration: Double
    }

    private func parse(_ lyric: RawLyric) throws -> LyricsSearchResult? {
        guard lyric.contentBytes <= Self.maxScriptBytes else { throw LyricsPluginError("lyric too large") }
        guard manifest.formats.contains(lyric.format) else { throw LyricsPluginError("undeclared lyric format") }
        guard let format = LyricsFormat(rawValue: lyric.format) else {
            throw LyricsPluginError("invalid lyrics format \"\(lyric.format)\"")
        }
        try LyricsPolicy.validate(content: lyric.content)
        guard lyric.title.utf8.count + lyric.artist.utf8.count <= 8192 else {
            throw LyricsPluginError("lyric metadata too large")
        }
        guard (lyric.id?.utf8.count ?? 0) <= 1024 else { throw LyricsPluginError("lyric id too large") }
        guard (lyric.credit?.utf8.count ?? 0) <= 1024 else { throw LyricsPluginError("invalid lyric credit") }
        guard try NativeLyricsContentParser().matchesFormat(lyric.content, format: format) else {
            trace?("plugin=\(id) dropped result format=\(format.rawValue): invalid timed lyrics")
            return nil
        }
        let duration = lyric.duration < Double(Int.max) ? Int(lyric.duration) : Int.max
        return LyricsSearchResult(format: format, provider: id, id: lyric.id ?? "", trackName: lyric.title,
                                  artistName: lyric.artist, duration: duration, content: lyric.content,
                                  source: Self.source(id: id, format: format), credit: lyric.credit ?? "")
    }

    /// Desktop source names: `<id>-synced`, `<id>-plain`, `<id>-ttml`.
    static func source(id: String, format: LyricsFormat) -> String {
        switch format {
        case .lrc: "\(id)-synced"
        case .plainText: "\(id)-plain"
        case .ttml: "\(id)-ttml"
        default: "\(id)-\(format.sidecarExtension)"
        }
    }

    // MARK: Execution

    private func run(method: String?, input: LyricsTrackQuery?, timeout: Duration) async throws -> [RawLyric] {
        let control = LuaCallControl(deadline: .now + timeout)
        let trace = trace.map { sink in
            let callID = UUID().uuidString
            return { @Sendable (message: String) in sink("plugin=\(id) call=\(callID) method=\(method ?? "validate") \(message)") }
        }
        return try await LuaPluginRuntime.run(name: "lyrics-plugin.\(id)", control: control,
                                              policy: LyricsPluginURLPolicy(allowedHosts: manifest.allowedHosts),
                                              installationID: method == nil ? Self.placeholderInstallationID : installationID,
                                              validation: method == nil, http: http, trace: trace) { state in
            if let method, let input {
                trace?("request title=\(input.title.debugDescription) artist=\(input.artist.debugDescription) isrc=\(input.isrc.debugDescription) duration_seconds=\(input.durationSeconds)\(method == "fetch" ? " album=\(input.album.debugDescription)" : "")")
            }
            do {
                let results = try execute(state: state, method: method, input: input, control: control)
                if method != nil, let trace {
                    trace("response count=\(results.count)")
                    for (index, result) in results.enumerated() {
                        trace("response[\(index)]=\(String(reflecting: result))")
                    }
                }
                return results
            } catch {
                trace?("failed: \(error)")
                throw error
            }
        }
    }

    private func execute(state: OpaquePointer, method: String?, input: LyricsTrackQuery?,
                         control: LuaCallControl) throws -> [RawLyric] {
        var error = [CChar](repeating: 0, count: 2048)
        let fields = [input?.title ?? "", input?.artist ?? "", input?.album ?? "", input?.isrc ?? ""].map { Array($0.utf8) }
        let succeeded = script.withUnsafeBytes { script in
            fields[0].withUnsafeBufferPointer { title in
                fields[1].withUnsafeBufferPointer { artist in
                    fields[2].withUnsafeBufferPointer { album in
                        fields[3].withUnsafeBufferPointer { isrc in
                            var value = am_lua_input(title: LuaPluginRuntime.bytes(title), artist: LuaPluginRuntime.bytes(artist),
                                                     album: LuaPluginRuntime.bytes(album), isrc: LuaPluginRuntime.bytes(isrc),
                                                     has_album: method == "fetch",
                                                     duration_seconds: Int64(input?.durationSeconds ?? 0))
                            let chunk = am_lua_bytes(data: script.baseAddress?.assumingMemoryBound(to: CChar.self),
                                                     length: script.count)
                            return error.withUnsafeMutableBufferPointer { error in
                                if let method {
                                    method.withCString { am_lua_run(state, chunk, $0, &value, error.baseAddress, error.count) }
                                } else {
                                    am_lua_run(state, chunk, nil, &value, error.baseAddress, error.count)
                                }
                            }
                        }
                    }
                }
            }
        }
        guard succeeded else {
            if control.isCancelled { throw CancellationError() }
            if control.isExpired { throw LyricsPluginError.timedOut }
            throw LyricsPluginError(LuaPluginRuntime.message(error))
        }
        guard let method else { return [] }

        let capacity = method == "fetch" ? LyricsFormat.allCases.count : 50
        var output = [am_lua_lyric](repeating: am_lua_lyric(), count: capacity)
        var count: Int32 = 0
        let errorCapacity = error.count
        let status = am_lua_results(state, &output, Int32(capacity), &count, &error, errorCapacity)
        switch status {
        case AM_LUA_RESULTS_OK:
            return output.prefix(Int(count)).map { lyric in
                RawLyric(title: LuaPluginRuntime.string(lyric.title), artist: LuaPluginRuntime.string(lyric.artist),
                         format: LuaPluginRuntime.string(lyric.format), content: LuaPluginRuntime.string(lyric.content),
                         id: lyric.has_id ? LuaPluginRuntime.string(lyric.id) : nil,
                         credit: lyric.has_credit ? LuaPluginRuntime.string(lyric.credit) : nil,
                         contentBytes: lyric.content.length, duration: lyric.duration_seconds)
            }
        case AM_LUA_RESULTS_SHAPE:
            if control.isCancelled { throw CancellationError() }
            throw LyricsPluginError(method == "fetch" ? "fetch must return an array of at most \(capacity) variants"
                                    : "search must return an array of at most 50 results")
        default:
            throw LyricsPluginError(LuaPluginRuntime.message(error))
        }
    }
}
