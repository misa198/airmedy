import Foundation
import NativeLua

/// `plugin.json` (plugin API v1, see `catalog/lyrics-plugins/README.md`).
nonisolated struct LyricsPluginManifest: Decodable, Sendable {
    static let maxBytes = 16 << 10

    var apiVersion: Int
    var type: String
    var id: String
    var name: String
    var entry: String
    var allowedHosts: [String]
    var formats: [String]

    private enum CodingKeys: String, CodingKey {
        case apiVersion = "api_version", type, id, name, entry, allowedHosts = "allowed_hosts", formats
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
        guard manifest.apiVersion == 1, manifest.type == "lyrics_provider", LyricsPolicy.isValidPluginID(manifest.id),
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
        guard manifest.formats.allSatisfy({ ["PLAIN_TEXT", "LRC", "TTML"].contains($0) }) else {
            throw LyricsPluginError("invalid lyric format")
        }
        return manifest
    }
}

/// Lua lyrics provider (desktop `infra/lyrics/plugin.go`). Each call gets a fresh sandboxed
/// state on its own thread, a 12-second deadline and caller cancellation; the provider value is
/// an immutable snapshot of the manifest and script.
nonisolated struct LuaLyricsProvider: LyricsProvider {
    static let maxScriptBytes = 1 << 20
    static let callTimeout = Duration.seconds(12)
    static let validationTimeout = Duration.seconds(1)
    static let memoryLimit = 64 << 20
    static let placeholderInstallationID = "00000000-0000-4000-8000-000000000000"
    private static let threadStackSize = 8 << 20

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
            _ = try await run(method: nil, input: nil, timeout: Self.validationTimeout)
        } catch let error as LyricsPluginError {
            throw LyricsPluginError("validate plugin interface: \(error.message)")
        }
    }

    func fetch(_ track: LyricsTrackQuery) async throws -> [LyricsSearchResult] {
        guard [track.title, track.artist, track.album, track.isrc].map(\.utf8.count).reduce(0, +) <= 8192 else {
            throw LyricsPluginError("track input too large")
        }
        let raw = try await run(method: "fetch", input: track, timeout: Self.callTimeout)
        var seen = Set<String>()
        var results: [LyricsSearchResult] = []
        for lyric in raw {
            guard seen.insert(lyric.format).inserted else { throw LyricsPluginError("duplicate lyric format") }
            results.append(try parse(lyric))
        }
        return results
    }

    func search(title: String, artist: String, duration: Int, isrc: String) async throws -> [LyricsSearchResult] {
        guard title.utf8.count + artist.utf8.count + isrc.utf8.count <= 8192 else {
            throw LyricsPluginError("search input too large")
        }
        let query = LyricsTrackQuery(title: title, artist: artist, isrc: isrc, durationSeconds: duration)
        return try await run(method: "search", input: query, timeout: Self.callTimeout).map(parse)
    }

    // MARK: Results

    struct RawLyric: Sendable {
        var title, artist, format, content: String
        var id: String?
        var credit: String?
        var contentBytes: Int
        var duration: Double
    }

    private func parse(_ lyric: RawLyric) throws -> LyricsSearchResult {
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
        }
    }

    // MARK: Execution

    private func run(method: String?, input: LyricsTrackQuery?, timeout: Duration) async throws -> [RawLyric] {
        let control = LuaCallControl(deadline: .now + timeout)
        let trace = trace.map { sink in
            let callID = UUID().uuidString
            return { @Sendable (message: String) in sink("plugin=\(id) call=\(callID) method=\(method ?? "validate") \(message)") }
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                // A dedicated thread: Lua blocks in host.get and needs more stack than GCD gives.
                let thread = Thread {
                    continuation.resume(with: Result {
                        if let method, let input {
                            trace?("request title=\(input.title.debugDescription) artist=\(input.artist.debugDescription) isrc=\(input.isrc.debugDescription) duration_seconds=\(input.durationSeconds)\(method == "fetch" ? " album=\(input.album.debugDescription)" : "")")
                        }
                        do {
                            let results = try execute(method: method, input: input, control: control, trace: trace)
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
                    })
                }
                thread.stackSize = Self.threadStackSize
                thread.name = "lyrics-plugin.\(id)"
                thread.start()
            }
        } onCancel: {
            control.cancel()
        }
    }

    private func execute(method: String?, input: LyricsTrackQuery?, control: LuaCallControl,
                         trace: (@Sendable (String) -> Void)?) throws -> [RawLyric] {
        let validation = method == nil
        let host = LuaHost(policy: LyricsPluginURLPolicy(allowedHosts: manifest.allowedHosts), http: http,
                           control: control, trace: trace)
        let context = Unmanaged.passRetained(host)
        defer { context.release() }
        var callbacks = am_lua_host(
            context: context.toOpaque(),
            should_stop: { context in LuaHost.from(context).control.shouldStop },
            transform: { context, kind, input, output in LuaHost.from(context).transform(kind, input, output) },
            get: { context, url, names, values, count, status, output in
                LuaHost.from(context).get(url, names, values, Int(count), status, output)
            },
            score: { context, title, artist, duration, wantTitle, wantArtist, wantDuration in
                LuaHost.score(title, artist, duration, wantTitle, wantArtist, wantDuration)
            })
        let identity = Array((validation ? Self.placeholderInstallationID : installationID).utf8)
        let state = identity.withUnsafeBufferPointer { identity in
            am_lua_open(&callbacks, Self.bytes(identity), validation, Self.memoryLimit)
        }
        guard let state else { throw LyricsPluginError("could not create plugin state") }
        defer { am_lua_close(state) }

        var error = [CChar](repeating: 0, count: 2048)
        let fields = [input?.title ?? "", input?.artist ?? "", input?.album ?? "", input?.isrc ?? ""].map { Array($0.utf8) }
        let succeeded = script.withUnsafeBytes { script in
            fields[0].withUnsafeBufferPointer { title in
                fields[1].withUnsafeBufferPointer { artist in
                    fields[2].withUnsafeBufferPointer { album in
                        fields[3].withUnsafeBufferPointer { isrc in
                            var value = am_lua_input(title: Self.bytes(title), artist: Self.bytes(artist),
                                                     album: Self.bytes(album), isrc: Self.bytes(isrc),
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
            throw LyricsPluginError(Self.message(error))
        }
        guard let method else { return [] }

        let capacity = method == "fetch" ? 3 : 50
        var output = [am_lua_lyric](repeating: am_lua_lyric(), count: capacity)
        var count: Int32 = 0
        let errorCapacity = error.count
        let status = am_lua_results(state, &output, Int32(capacity), &count, &error, errorCapacity)
        switch status {
        case AM_LUA_RESULTS_OK:
            return output.prefix(Int(count)).map { lyric in
                RawLyric(title: Self.string(lyric.title), artist: Self.string(lyric.artist),
                         format: Self.string(lyric.format), content: Self.string(lyric.content),
                         id: lyric.has_id ? Self.string(lyric.id) : nil,
                         credit: lyric.has_credit ? Self.string(lyric.credit) : nil,
                         contentBytes: lyric.content.length, duration: lyric.duration_seconds)
            }
        case AM_LUA_RESULTS_SHAPE:
            if control.isCancelled { throw CancellationError() }
            throw LyricsPluginError(method == "fetch" ? "fetch must return at most three variants"
                                    : "search must return an array of at most 50 results")
        default:
            throw LyricsPluginError(Self.message(error))
        }
    }

    private static func message(_ buffer: [CChar]) -> String {
        String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    fileprivate static func bytes(_ buffer: UnsafeBufferPointer<UInt8>) -> am_lua_bytes {
        am_lua_bytes(data: UnsafeRawPointer(buffer.baseAddress)?.assumingMemoryBound(to: CChar.self), length: buffer.count)
    }

    fileprivate static func string(_ bytes: am_lua_bytes) -> String {
        guard let data = bytes.data, bytes.length > 0 else { return "" }
        return String(decoding: UnsafeRawBufferPointer(start: data, count: bytes.length), as: UTF8.self)
    }

    fileprivate static func data(_ bytes: am_lua_bytes) -> Data {
        guard let data = bytes.data, bytes.length > 0 else { return Data() }
        return Data(bytes: data, count: bytes.length)
    }
}

/// Callback target for one Lua call. Callbacks run synchronously on the plugin thread.
private nonisolated final class LuaHost: Sendable {
    let policy: LyricsPluginURLPolicy
    let http: any LyricsPluginHTTP
    let control: LuaCallControl
    let trace: (@Sendable (String) -> Void)?

    init(policy: LyricsPluginURLPolicy, http: any LyricsPluginHTTP, control: LuaCallControl,
         trace: (@Sendable (String) -> Void)?) {
        self.policy = policy
        self.http = http
        self.control = control
        self.trace = trace
    }

    static func from(_ context: UnsafeMutableRawPointer?) -> LuaHost {
        Unmanaged<LuaHost>.fromOpaque(context!).takeUnretainedValue()
    }

    private static func write(_ text: String, to output: UnsafeMutablePointer<am_lua_owned>?) {
        write(Data(text.utf8), to: output)
    }

    private static func write(_ data: Data, to output: UnsafeMutablePointer<am_lua_owned>?) {
        guard let output else { return }
        let buffer = malloc(max(data.count, 1))?.assumingMemoryBound(to: CChar.self)
        if let buffer { data.withUnsafeBytes { _ = memcpy(buffer, $0.baseAddress, data.count) } }
        output.pointee = am_lua_owned(data: buffer, length: buffer == nil ? 0 : data.count)
    }

    func transform(_ kind: Int32, _ input: am_lua_bytes, _ output: UnsafeMutablePointer<am_lua_owned>?) -> Bool {
        let bytes = LuaLyricsProvider.data(input)
        let text = { String(decoding: bytes, as: UTF8.self) }
        switch am_lua_transform(rawValue: UInt32(kind)) {
        case AM_LUA_URLENCODE:
            Self.write(LyricsText.queryEscape(bytes), to: output)
        case AM_LUA_BASE64_DECODE:
            guard let decoded = Data(base64Encoded: bytes) else {
                Self.write("Base64: illegal base64 data", to: output)
                return false
            }
            Self.write(decoded, to: output)
        case AM_LUA_HTML_UNESCAPE:
            Self.write(LyricsText.htmlUnescape(text()), to: output)
        case AM_LUA_NORMALIZE:
            Self.write(LyricsText.normalize(text()), to: output)
        case AM_LUA_CLEAN_TITLE:
            Self.write(LyricsText.cleanTitle(text()), to: output)
        default:
            Self.write("unknown host function", to: output)
            return false
        }
        return true
    }

    private static let allowedHeaders = ["user-agent": "User-Agent", "x-client-id": "X-Client-Id"]

    func get(_ url: am_lua_bytes, _ names: UnsafePointer<am_lua_bytes>?, _ values: UnsafePointer<am_lua_bytes>?,
             _ count: Int, _ status: UnsafeMutablePointer<Int>?, _ output: UnsafeMutablePointer<am_lua_owned>?) -> Bool {
        var headers: [String: String] = [:]
        for index in 0..<count {
            let name = LuaLyricsProvider.string(names![index]).lowercased()
            let value = LuaLyricsProvider.string(values![index])
            guard let canonical = Self.allowedHeaders[name], !value.isEmpty, values![index].length <= 1024,
                  !value.contains(where: { $0 == "\r" || $0 == "\n" || $0 == "\r\n" }) else {
                Self.write("invalid plugin HTTP header", to: output)
                return false
            }
            headers[canonical] = value
        }
        do {
            guard let target = URL(string: LuaLyricsProvider.string(url)) else {
                throw LyricsPluginError("invalid URL")
            }
            try policy.check(target)
            trace?("HTTP request GET \(target.absoluteString) headers=\(headers)")
            let response = try http.get(target, headers: headers, policy: policy, control: control)
            trace?("HTTP response GET \(target.absoluteString) status=\(response.status) bytes=\(response.body.count) body=\(String(decoding: response.body, as: UTF8.self).debugDescription)")
            guard response.body.count <= URLSessionLyricsPluginHTTP.maxResponseBytes else {
                throw LyricsPluginError("HTTP response too large")
            }
            status?.pointee = response.status
            Self.write(response.body, to: output)
            return true
        } catch {
            trace?("HTTP failed: \(error)")
            Self.write("HTTP: \(error.localizedDescription)", to: output)
            return false
        }
    }

    static func score(_ title: am_lua_bytes, _ artist: am_lua_bytes, _ duration: Double,
                      _ wantTitle: am_lua_bytes, _ wantArtist: am_lua_bytes, _ wantDuration: Int64) -> Double {
        guard [title, artist, wantTitle, wantArtist].allSatisfy({ $0.length <= 512 }) else { return -1 }
        let want = wantDuration > Int64(Int.max) ? Int.max : wantDuration < Int64(Int.min) ? Int.min : Int(wantDuration)
        return LyricsText.score(title: LuaLyricsProvider.string(title), artist: LuaLyricsProvider.string(artist),
                                duration: duration, wantTitle: LuaLyricsProvider.string(wantTitle),
                                wantArtist: LuaLyricsProvider.string(wantArtist), wantDuration: want)
    }
}
