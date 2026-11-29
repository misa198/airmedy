import Foundation
import NativeLua

nonisolated enum LuaPluginRuntime {
    static let maxScriptBytes = 1 << 20
    static let callTimeout = Duration.seconds(12)
    static let validationTimeout = Duration.seconds(1)
    static let placeholderInstallationID = "00000000-0000-4000-8000-000000000000"
    private static let memoryLimit = 64 << 20
    private static let threadStackSize = 8 << 20

    static func run<T: Sendable>(name: String, control: LuaCallControl, policy: LyricsPluginURLPolicy,
                                 installationID: String, validation: Bool, http: any LyricsPluginHTTP,
                                 trace: (@Sendable (String) -> Void)? = nil,
                                 execute: @escaping @Sendable (OpaquePointer) throws -> T) async throws -> T {
        let host = LuaHost(policy: policy, http: http, control: control, trace: trace)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                // Lua blocks during HTTP calls and needs more stack than GCD gives.
                let thread = Thread {
                    continuation.resume(with: Result {
                        try withState(host: host, installationID: installationID, validation: validation, execute: execute)
                    })
                }
                thread.stackSize = Self.threadStackSize
                thread.name = name
                thread.start()
            }
        } onCancel: {
            control.cancel()
        }
    }

    private static func withState<T>(host: LuaHost, installationID: String, validation: Bool,
                                     execute: (OpaquePointer) throws -> T) throws -> T {
        let context = Unmanaged.passRetained(host)
        defer { context.release() }
        var callbacks = am_lua_host(
            context: context.toOpaque(),
            should_stop: { context in LuaHost.from(context).control.shouldStop },
            transform: { context, kind, input, output in LuaHost.from(context).transform(kind, input, output) },
            request: { context, method, url, body, names, values, count, status, output in
                LuaHost.from(context).request(method, url, body, names, values, Int(count), status, output)
            },
            score: { context, title, artist, duration, wantTitle, wantArtist, wantDuration in
                LuaHost.score(title, artist, duration, wantTitle, wantArtist, wantDuration)
            })
        let identity = Array(installationID.utf8)
        let state = identity.withUnsafeBufferPointer { identity in
            am_lua_open(&callbacks, Self.bytes(identity), validation, Self.memoryLimit)
        }
        guard let state else { throw LyricsPluginError("could not create plugin state") }
        defer { am_lua_close(state) }

        return try execute(state)
    }

    static func message(_ buffer: [CChar]) -> String {
        String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    static func bytes(_ buffer: UnsafeBufferPointer<UInt8>) -> am_lua_bytes {
        am_lua_bytes(data: UnsafeRawPointer(buffer.baseAddress)?.assumingMemoryBound(to: CChar.self), length: buffer.count)
    }

    static func string(_ bytes: am_lua_bytes) -> String {
        guard let data = bytes.data, bytes.length > 0 else { return "" }
        return String(decoding: UnsafeRawBufferPointer(start: data, count: bytes.length), as: UTF8.self)
    }

    static func data(_ bytes: am_lua_bytes) -> Data {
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
        let bytes = LuaPluginRuntime.data(input)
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

    private static let allowedHeaders = [
        "user-agent": "User-Agent", "x-client-id": "X-Client-Id", "content-type": "Content-Type",
    ]

    func request(_ verb: am_lua_bytes, _ url: am_lua_bytes, _ payload: am_lua_bytes,
                 _ names: UnsafePointer<am_lua_bytes>?, _ values: UnsafePointer<am_lua_bytes>?,
                 _ count: Int, _ status: UnsafeMutablePointer<Int>?, _ output: UnsafeMutablePointer<am_lua_owned>?) -> Bool {
        guard verb.length <= 6, let method = PluginHTTPMethod(rawValue: LuaPluginRuntime.string(verb)) else {
            Self.write("unsupported plugin HTTP method", to: output)
            return false
        }
        guard method != .get || payload.data == nil else {
            Self.write("GET cannot have a request body", to: output)
            return false
        }
        guard payload.length <= URLSessionLyricsPluginHTTP.maxRequestBytes else {
            Self.write("HTTP request body too large", to: output)
            return false
        }
        var headers: [String: String] = [:]
        for index in 0..<count {
            let name = LuaPluginRuntime.string(names![index]).lowercased()
            let value = LuaPluginRuntime.string(values![index])
            guard let canonical = Self.allowedHeaders[name], !value.isEmpty, values![index].length <= 1024,
                  value.utf8.allSatisfy({ $0 == 9 || ($0 >= 32 && $0 != 127) }) else {
                Self.write("invalid plugin HTTP header", to: output)
                return false
            }
            headers[canonical] = value
        }
        let body = payload.data.map { _ in LuaPluginRuntime.data(payload) }
        if body != nil, headers["Content-Type"] == nil {
            headers["Content-Type"] = "application/octet-stream"
        }
        do {
            guard let target = URL(string: LuaPluginRuntime.string(url)) else {
                throw LyricsPluginError("invalid URL")
            }
            try policy.check(target)
            trace?("HTTP request \(method.rawValue) \(target.absoluteString) headers=\(headers)")
            let response = try http.request(method, target, body: body, headers: headers, policy: policy, control: control)
            if method == .get {
                trace?("HTTP response GET \(target.absoluteString) status=\(response.status) bytes=\(response.body.count) body=\(String(decoding: response.body, as: UTF8.self).debugDescription)")
            } else {
                trace?("HTTP response \(method.rawValue) \(target.absoluteString) status=\(response.status) bytes=\(response.body.count)")
            }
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
        return LyricsText.score(title: LuaPluginRuntime.string(title), artist: LuaPluginRuntime.string(artist),
                                duration: duration, wantTitle: LuaPluginRuntime.string(wantTitle),
                                wantArtist: LuaPluginRuntime.string(wantArtist), wantDuration: want)
    }
}
