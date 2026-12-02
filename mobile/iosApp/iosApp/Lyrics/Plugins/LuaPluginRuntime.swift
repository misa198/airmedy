import Foundation
import NativeLua
import SharedLogic

/// Runs a lyrics plugin in the app's `NativeLua` sandbox, as Android's `LuaPluginRuntime` does.
/// Each call gets a fresh state on its own thread, a deadline polled by the
/// instruction hook and HTTP, and host functions limited to the manifest's allowed hosts.
enum LuaPluginRuntime {
    static let maxScriptBytes = 1 << 20
    static let maxLyricBytes = 1 << 20
    static let callTimeout = Duration.seconds(12)
    static let validationTimeout = Duration.seconds(1)
    static let placeholderInstallationID = "00000000-0000-4000-8000-000000000000"
    private static let memoryLimit = 64 << 20
    private static let threadStackSize = 8 << 20

    struct Row: Sendable, Equatable {
        var title, artist, format, content, id, credit: String
        var durationSeconds: Int
    }

    /// Validation loads the script and checks the module interface without host HTTP.
    static func validate(script: Data, allowedHosts: [String], http: any LyricsPluginHTTP) async throws {
        _ = try await run(script: script, allowedHosts: allowedHosts, installationID: placeholderInstallationID,
                          method: nil, input: nil, timeout: validationTimeout, http: http)
    }

    /// Calls `fetch` (title, artist, album, ISRC) or `search` (title, artist, ISRC).
    static func lookup(script: Data, allowedHosts: [String], installationID: String, query: LyricsPluginQuery,
                       fetch: Bool, http: any LyricsPluginHTTP) async throws -> [Row] {
        let input = Input(title: query.title, artist: query.artist, album: fetch ? query.album : "", isrc: query.isrc,
                          hasAlbum: fetch, durationSeconds: Int64(query.durationSeconds))
        guard [input.title, input.artist, input.album, input.isrc].map(\.utf8.count).reduce(0, +) <= 8192 else {
            throw LyricsPluginError("Lyrics plugin input too large")
        }
        return try await run(script: script, allowedHosts: allowedHosts, installationID: installationID,
                             method: fetch ? "fetch" : "search", input: input, timeout: callTimeout, http: http)
    }

    private struct Input: Sendable {
        var title, artist, album, isrc: String
        var hasAlbum: Bool
        var durationSeconds: Int64
    }

    private static func run(script: Data, allowedHosts: [String], installationID: String, method: String?,
                            input: Input?, timeout: Duration, http: any LyricsPluginHTTP) async throws -> [Row] {
        guard script.count <= maxScriptBytes else { throw LyricsPluginError("Plugin script too large") }
        let control = LuaCallControl(deadline: .now + timeout)
        let host = LuaHost(policy: LyricsPluginURLPolicy(allowedHosts: allowedHosts), http: http, control: control)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                // Lua blocks during HTTP calls and needs more stack than GCD gives.
                let thread = Thread {
                    continuation.resume(with: Result {
                        let rows = try execute(host: host, script: script, installationID: installationID,
                                               method: method, input: input)
                        if control.shouldStop { throw LyricsPluginError.timedOut }
                        return rows
                    })
                }
                thread.stackSize = threadStackSize
                thread.name = "lyrics-plugin"
                thread.start()
            }
        } onCancel: {
            control.cancel()
        }
    }

    private static func execute(host: LuaHost, script: Data, installationID: String, method: String?,
                                input: Input?) throws -> [Row] {
        let context = Unmanaged.passRetained(host)
        defer { context.release() }
        var callbacks = am_lua_host(
            context: context.toOpaque(),
            should_stop: { context in LuaHost.from(context).control.shouldStop },
            transform: { context, kind, input, output in LuaHost.from(context).transform(kind, input, output) },
            request: { context, method, url, body, names, values, count, status, output in
                LuaHost.from(context).request(method, url, body, names, values, Int(count), status, output)
            },
            score: { _, title, artist, duration, wantTitle, wantArtist, wantDuration in
                LuaHost.score(title, artist, duration, wantTitle, wantArtist, wantDuration)
            })
        let validation = method == nil
        let identity = Array(installationID.utf8)
        let state = identity.withUnsafeBufferPointer { identity in
            am_lua_open(&callbacks, bytes(identity), validation, memoryLimit)
        }
        guard let state else { throw LyricsPluginError("Could not create sandboxed Lua state") }
        defer { am_lua_close(state) }

        var error = [CChar](repeating: 0, count: 1024)
        let fields = [input?.title ?? "", input?.artist ?? "", input?.album ?? "", input?.isrc ?? ""].map { Array($0.utf8) }
        let succeeded = script.withUnsafeBytes { script in
            fields[0].withUnsafeBufferPointer { title in
                fields[1].withUnsafeBufferPointer { artist in
                    fields[2].withUnsafeBufferPointer { album in
                        fields[3].withUnsafeBufferPointer { isrc in
                            var value = am_lua_input(title: bytes(title), artist: bytes(artist), album: bytes(album),
                                                     isrc: bytes(isrc), has_album: input?.hasAlbum ?? false,
                                                     duration_seconds: input?.durationSeconds ?? 0)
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
            if host.control.shouldStop { throw LyricsPluginError.timedOut }
            throw LyricsPluginError(message(error))
        }
        guard let method else { return [] }

        let capacity = method == "fetch" ? LyricsFormat.entries.count : 50
        var output = [am_lua_lyric](repeating: am_lua_lyric(), count: capacity)
        var count: Int32 = 0
        let errorCapacity = error.count
        guard am_lua_results(state, &output, Int32(capacity), &count, &error, errorCapacity) == AM_LUA_RESULTS_OK else {
            if host.control.shouldStop { throw LyricsPluginError.timedOut }
            throw LyricsPluginError(message(error))
        }
        return try output.prefix(Int(count)).map { lyric in
            guard lyric.title.length + lyric.artist.length <= 8192, lyric.content.length <= maxLyricBytes,
                  lyric.id.length <= 1024, lyric.credit.length <= 1024, lyric.format.length <= 10,
                  lyric.duration_seconds.isFinite else {
                throw LyricsPluginError("Invalid or oversized lyric result")
            }
            // The public duration is an integer number of seconds.
            let duration = Int(Swift.max(Swift.min(lyric.duration_seconds, Double(Int32.max)), Double(Int32.min)))
            return Row(title: string(lyric.title), artist: string(lyric.artist), format: string(lyric.format),
                       content: string(lyric.content), id: string(lyric.id), credit: string(lyric.credit),
                       durationSeconds: duration)
        }
    }

    static func message(_ buffer: [CChar]) -> String {
        String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    static func bytes(_ buffer: UnsafeBufferPointer<UInt8>) -> am_lua_bytes {
        am_lua_bytes(data: UnsafeRawPointer(buffer.baseAddress)?.assumingMemoryBound(to: CChar.self), length: buffer.count)
    }

    static func string(_ bytes: am_lua_bytes) -> String {
        String(decoding: data(bytes), as: UTF8.self)
    }

    static func data(_ bytes: am_lua_bytes) -> Data {
        guard let data = bytes.data, bytes.length > 0 else { return Data() }
        return Data(bytes: data, count: bytes.length)
    }
}

/// Callback target for one Lua call. Callbacks run synchronously on the plugin thread.
final class LuaHost: Sendable {
    let policy: LyricsPluginURLPolicy
    let http: any LyricsPluginHTTP
    let control: LuaCallControl

    init(policy: LyricsPluginURLPolicy, http: any LyricsPluginHTTP, control: LuaCallControl) {
        self.policy = policy
        self.http = http
        self.control = control
    }

    static func from(_ context: UnsafeMutableRawPointer?) -> LuaHost {
        Unmanaged<LuaHost>.fromOpaque(context!).takeUnretainedValue()
    }

    private static func write(_ data: Data, to output: UnsafeMutablePointer<am_lua_owned>?) {
        guard let output else { return }
        let buffer = malloc(max(data.count, 1))?.assumingMemoryBound(to: CChar.self)
        if let buffer { data.withUnsafeBytes { _ = memcpy(buffer, $0.baseAddress, data.count) } }
        output.pointee = am_lua_owned(data: buffer, length: buffer == nil ? 0 : data.count)
    }

    /// Writes a host result or its failure message, the contract of every bridge callback.
    private static func respond(_ output: UnsafeMutablePointer<am_lua_owned>?, _ action: () throws -> Data) -> Bool {
        do {
            write(try action(), to: output)
            return true
        } catch {
            write(Data(((error as? LocalizedError)?.errorDescription ?? "Plugin host call failed").utf8), to: output)
            return false
        }
    }

    func transform(_ kind: Int32, _ input: am_lua_bytes, _ output: UnsafeMutablePointer<am_lua_owned>?) -> Bool {
        Self.respond(output) {
            guard input.length <= 1 << 20 else { throw LyricsPluginError("Plugin host input too large") }
            let bytes = LuaPluginRuntime.data(input)
            let text = { String(decoding: bytes, as: UTF8.self) }
            switch am_lua_transform(rawValue: UInt32(bitPattern: kind)) {
            case AM_LUA_URLENCODE:
                return Data(LyricsPluginText.queryEscape(bytes).utf8)
            case AM_LUA_BASE64_DECODE:
                return try LyricsPluginText.base64Decode(bytes)
            case AM_LUA_HTML_UNESCAPE:
                return Data(LyricsPluginText.htmlUnescape(text()).utf8)
            case AM_LUA_NORMALIZE:
                return Data(LyricsMatchingKt.normalizeLyricsText(value: text()).utf8)
            case AM_LUA_CLEAN_TITLE:
                return Data(LyricsMatchingKt.normalizeLyricsText(value: LyricsMatchingKt.removeFeaturedLyricsTitle(value: text())).utf8)
            default:
                throw LyricsPluginError("Unknown plugin host function")
            }
        }
    }

    private static let allowedHeaders = [
        "user-agent": "User-Agent", "x-client-id": "X-Client-ID", "content-type": "Content-Type",
    ]

    func request(_ verb: am_lua_bytes, _ url: am_lua_bytes, _ payload: am_lua_bytes,
                 _ names: UnsafePointer<am_lua_bytes>?, _ values: UnsafePointer<am_lua_bytes>?,
                 _ count: Int, _ status: UnsafeMutablePointer<Int>?, _ output: UnsafeMutablePointer<am_lua_owned>?) -> Bool {
        Self.respond(output) {
            guard verb.length <= 6, url.length <= 1 << 20,
                  let method = PluginHTTPMethod(rawValue: LuaPluginRuntime.string(verb)) else {
                throw LyricsPluginError("Unsupported plugin HTTP method")
            }
            guard method != .get || payload.data == nil else { throw LyricsPluginError("GET cannot have a request body") }
            guard payload.length <= URLSessionLyricsPluginHTTP.maxRequestBytes else {
                throw LyricsPluginError("HTTP request body too large")
            }
            var headers: [String: String] = [:]
            for index in 0..<count {
                guard let names, let values,
                      let name = Self.allowedHeaders[LuaPluginRuntime.string(names[index]).lowercased()] else {
                    throw LyricsPluginError("Invalid plugin HTTP header")
                }
                let raw = LuaPluginRuntime.data(values[index])
                guard (1...1024).contains(raw.count), raw.allSatisfy({ $0 == 9 || ($0 >= 32 && $0 != 127) }) else {
                    throw LyricsPluginError("Invalid plugin HTTP header")
                }
                headers[name] = String(decoding: raw, as: UTF8.self)
            }
            let body = payload.data.map { _ in LuaPluginRuntime.data(payload) }
            if body != nil, headers["Content-Type"] == nil { headers["Content-Type"] = "application/octet-stream" }
            guard let target = URL(string: LuaPluginRuntime.string(url)) else {
                throw LyricsPluginError("Plugin HTTP URL is not allowed")
            }
            try policy.check(target)
            let response = try http.request(method, target, body: body, headers: headers, policy: policy, control: control)
            guard response.body.count <= URLSessionLyricsPluginHTTP.maxResponseBytes, (100...599).contains(response.status) else {
                throw LyricsPluginError("Invalid plugin HTTP response")
            }
            status?.pointee = response.status
            return response.body
        }
    }

    static func score(_ title: am_lua_bytes, _ artist: am_lua_bytes, _ duration: Double,
                      _ wantTitle: am_lua_bytes, _ wantArtist: am_lua_bytes, _ wantDuration: Int64) -> Double {
        guard duration.isFinite, [title, artist, wantTitle, wantArtist].allSatisfy({ $0.length <= 512 }) else { return -1 }
        let want = Int32(clamping: wantDuration)
        let candidate = LyricsCandidate(title: LuaPluginRuntime.string(title), artist: LuaPluginRuntime.string(artist),
                                        durationSeconds: duration, providerScore: 0)
        return LyricsMatchingKt.lyricsCandidateScore(candidate: candidate, title: LuaPluginRuntime.string(wantTitle),
                                                     artist: LuaPluginRuntime.string(wantArtist), durationSeconds: want)
    }
}

/// Host text helpers whose results must match Android's `LuaPluginHost.transform`.
enum LyricsPluginText {
    /// Form encoding: unreserved bytes stay, space becomes `+`, every other byte is `%XX`.
    static func queryEscape(_ input: Data) -> String {
        let hex = Array("0123456789ABCDEF")
        var output = ""
        output.reserveCapacity(input.count)
        for byte in input {
            switch byte {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
                 UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"), UInt8(ascii: "_"), UInt8(ascii: "."),
                 UInt8(ascii: "~"):
                output.append(Character(UnicodeScalar(byte)))
            case UInt8(ascii: " "):
                output.append("+")
            default:
                output.append("%")
                output.append(hex[Int(byte >> 4)])
                output.append(hex[Int(byte & 15)])
            }
        }
        return output
    }

    /// Standard padded Base64; line breaks are ignored.
    static func base64Decode(_ input: Data) throws -> Data {
        let encoded = input.filter { $0 != 13 && $0 != 10 }
        guard encoded.count % 4 == 0, let decoded = Data(base64Encoded: encoded) else {
            throw LyricsPluginError("Invalid Base64")
        }
        return decoded
    }

    private static let names: [String: String] = [
        "amp": "&", "apos": "'", "lt": "<", "gt": ">", "quot": "\"", "nbsp": " ",
        "ndash": "–", "mdash": "—", "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”",
        "hellip": "…", "middot": "·", "copy": "©", "reg": "®", "trade": "™", "laquo": "«", "raquo": "»",
    ]
    private static let reference = #/&(#(?:[xX][0-9a-fA-F]+|[0-9]+)|[a-zA-Z][a-zA-Z0-9]*);/#

    /// Numeric references and a fixed set of named entities; unknown names stay as written.
    static func htmlUnescape(_ input: String) -> String {
        input.replacing(reference) { match in
            let name = String(match.output.1)
            guard name.hasPrefix("#") else { return names[name] ?? String(match.output.0) }
            let isHex = name.dropFirst().first.map { $0 == "x" || $0 == "X" } ?? false
            let digits = name.dropFirst(isHex ? 2 : 1)
            guard let value = UInt32(digits, radix: isHex ? 16 : 10), (1...0x10FFFF).contains(value),
                  let scalar = UnicodeScalar(value) else { return "\u{FFFD}" }
            return String(Character(scalar))
        }
    }
}
