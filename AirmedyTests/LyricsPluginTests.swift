import Synchronization
import UniformTypeIdentifiers
import XCTest
@testable import Airmedy

// Ported from desktop internal/infra/lyrics/{plugin,lrc_red,plugin_store,unescape}_test.go
// and internal/app/lyrics/{provider_lookup,plugin_service}_test.go.

final class FakeHTTP: LyricsPluginHTTP, Sendable {
    struct Call: Sendable {
        var url: URL
        var headers: [String: String]
        var method: PluginHTTPMethod
        var body: Data?
    }

    private let handler: @Sendable (URL) throws -> (Int, String)
    private let log = Mutex<[Call]>([])

    init(_ handler: @escaping @Sendable (URL) throws -> (Int, String) = { _ in (404, "") }) { self.handler = handler }

    var calls: [Call] { log.withLock { $0 } }

    func request(_ method: PluginHTTPMethod, _ url: URL, body: Data?, headers: [String: String],
                 policy: LyricsPluginURLPolicy, control: LuaCallControl) throws -> (status: Int, body: Data) {
        let start = { self.log.withLock { $0.append(Call(url: url, headers: headers, method: method, body: body)) } }
        if let limit = policy.startHTTPSRequest {
            try limit(policy.check(url), control.deadline, control, start)
        } else {
            start()
        }
        let (status, response) = try handler(url)
        return (status, Data(response.utf8))
    }
}

/// Form-decoded query value (`+` is a space, as Go's QueryEscape produces).
private func query(_ url: URL, _ name: String) -> String? {
    for pair in (url.query(percentEncoded: true) ?? "").split(separator: "&") {
        let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
        if parts.first == name {
            return (parts.count > 1 ? parts[1] : "").replacingOccurrences(of: "+", with: " ").removingPercentEncoding
        }
    }
    return nil
}

private let installationID = "11111111-1111-4111-8111-111111111111"

private func plugin(_ script: String, formats: [String] = ["PLAIN_TEXT", "LRC", "TTML"],
                    http: FakeHTTP = FakeHTTP(), trace: (@Sendable (String) -> Void)? = nil,
                    edit: (inout [String: Any]) -> Void = { _ in }) async throws -> LuaLyricsProvider {
    var manifest: [String: Any] = ["api_version": 1, "type": "lyrics_provider", "id": "test", "name": "Test",
                                   "entry": "main.lua", "allowed_hosts": ["example.com"], "formats": formats]
    edit(&manifest)
    return try await LuaLyricsProvider(manifest: try JSONSerialization.data(withJSONObject: manifest),
                                       script: Data(script.utf8), directoryName: "test",
                                       installationID: installationID, http: http, trace: trace)
}

private var bundledPluginDirectory: URL? {
    let host = Bundle(for: LyricsPluginTests.self).bundleURL
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    return FileLyricsPluginStore.bundledDirectory ?? Bundle(url: host)?.url(forResource: "LyricsPlugins", withExtension: "bundle")
}

private func bundled(_ id: String, http: FakeHTTP) async throws -> LuaLyricsProvider {
    let directory = try XCTUnwrap(bundledPluginDirectory).appendingPathComponent(id)
    return try await LuaLyricsProvider(manifest: try Data(contentsOf: directory.appendingPathComponent("plugin.json")),
                                       script: try Data(contentsOf: directory.appendingPathComponent("main.lua")),
                                       directoryName: id, installationID: installationID, http: http)
}

private let validScript = "return {fetch=function() return {} end,search=function() return {} end}"

func assertThrows<T>(_ work: () async throws -> T, contains text: String? = nil,
                             file: StaticString = #filePath, line: UInt = #line) async {
    do {
        _ = try await work()
        XCTFail("expected an error", file: file, line: line)
    } catch {
        if let text {
            XCTAssertTrue(error.localizedDescription.contains(text), "\(error.localizedDescription)", file: file, line: line)
        }
    }
}

final class LyricsPluginTests: XCTestCase {
    // MARK: Lua provider

    func testLegacyManifestWithoutVersionStillLoads() async throws {
        let provider = try await plugin(validScript)
        XCTAssertNil(provider.manifest.version)
        XCTAssertNil(provider.manifest.homepage)
    }

    func testPluginHomepageLinks() async throws {
        let provider = try await plugin(validScript) { $0["homepage"] = "https://example.com/project" }
        XCTAssertEqual(provider.manifest.homepage, "https://example.com/project")
        XCTAssertNotNil(pluginHomepageURL(provider.manifest.homepage))
        for value in ["", "file:///tmp/file", "https://", "https://user@example.com"] {
            XCTAssertNil(pluginHomepageURL(value))
        }
    }

    func testLoaderRejectsInvalidManifestsAndScripts() async throws {
        let edits: [(inout [String: Any]) -> Void] = [
            { $0["api_version"] = 2 }, { $0["type"] = "artwork_provider" }, { $0["id"] = "../bad" },
            { $0["allowed_hosts"] = ["example.com:80"] }, { $0["formats"] = ["LRC", "LRC"] },
            { $0["entry"] = "other.lua" }, { $0["formats"] = ["XML"] },
            { $0["version"] = "   " }, { $0["version"] = 123 },
        ]
        for edit in edits {
            await assertThrows { try await plugin(validScript, edit: edit) }
        }
        await assertThrows({ try await plugin("return {") }, contains: "plugin load")
        await assertThrows({ try await plugin("return {}") }, contains: "plugin missing fetch")
        // Bytecode chunks are refused; only text is loaded.
        await assertThrows({ try await plugin("\u{1B}Lua") }, contains: "plugin load")
        // Validation is offline and bounded to one second.
        await assertThrows({ try await plugin("host.request(\"GET\", 'https://example.com/'); " + validScript) }, contains: "network unavailable")
        await assertThrows({ try await plugin("while true do end") }, contains: "timed out")
    }

    func testCallGuardsRejectMalformedResultsAndSandboxEscapes() async throws {
        let track = LyricsTrackQuery()
        for script in [
            #"return {fetch=function() return "bad" end,search=function() return {} end}"#,
            #"return {fetch=function() return {{title="x",artist="y",duration_seconds=1,format="LRC",content=string.rep("x",1048577)}} end,search=function() return {} end}"#,
            #"return {fetch=function() return io.open("/etc/passwd") end,search=function() return {} end}"#,
            #"return {fetch=function() return os.execute("true") end,search=function() return {} end}"#,
            #"return {fetch=function() return require("os") end,search=function() return {} end}"#,
            #"return {fetch=function() return load("return 1")() end,search=function() return {} end}"#,
            #"return {fetch=function() return {[1]={},[3]={}} end,search=function() return {} end}"#,
            #"return {fetch=function() local v={title="x",artist="y",duration_seconds=1,format="LRC",content="[00:01]a"}; return {v,v,v,v} end,search=function() return {} end}"#,
            #"return {fetch=function() local v={title="x",artist="y",duration_seconds=1,format="LRC",content="[00:01]a"}; return {v,v} end,search=function() return {} end}"#,
            #"return {fetch=function() return {{title="x",artist="y",duration_seconds=-1,format="LRC",content="a"}} end,search=function() return {} end}"#,
            #"return {fetch=function() return {{title=1,artist="y",duration_seconds=1,format="LRC",content="a"}} end,search=function() return {} end}"#,
            #"return {fetch=function() return {{title="x",artist="y",duration_seconds=1,format="LRC",content="   "}} end,search=function() return {} end}"#,
        ] {
            let provider = try await plugin(script, formats: ["LRC"])
            await assertThrows { try await provider.fetch(track) }
        }
        let memory = try await plugin(#"return {fetch=function() local s=string.rep("x",100*1024*1024); return {} end,search=function() return {} end}"#)
        await assertThrows({ try await memory.fetch(track) }, contains: "memory")
        let undeclared = try await plugin(#"return {fetch=function() return {{title="x",artist="y",duration_seconds=1,format="PLAIN_TEXT",content="a"}} end,search=function() return {} end}"#, formats: ["LRC"])
        await assertThrows({ try await undeclared.fetch(track) }, contains: "undeclared")
    }

    func testInfiniteLoopStopsOnCancellation() async throws {
        let provider = try await plugin("return {fetch=function() while true do end end,search=function() return {} end}")
        let task = Task { try await provider.fetch(LyricsTrackQuery()) }
        try await Task.sleep(for: .milliseconds(50))
        task.cancel()
        let started = ContinuousClock.now
        do {
            _ = try await task.value
            XCTFail("expected cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(2))
    }

    func testTTMLVariantsAreReturnedWithExplicitFormat() async throws {
        let ttml = #"<tt xmlns="http://www.w3.org/ns/ttml"><body><div><p begin="1s" end="2s">Hi</p></div></body></tt>"#
        let script = #"""
        local function result() return {
          {title="Song",artist="Artist",duration_seconds=1,format="TTML",content=[=[\#(ttml)]=]},
          {title="Song",artist="Artist",duration_seconds=239.6,format="LRC",content="[00:01.00]Hi",id="c1"},
        } end
        return {fetch=result,search=result}
        """#
        let provider = try await plugin(script)
        let fetched = try await provider.fetch(LyricsTrackQuery())
        XCTAssertEqual(fetched, [
            LyricsSearchResult(format: .ttml, provider: "test", trackName: "Song", artistName: "Artist", duration: 1,
                               content: ttml, source: "test-ttml"),
            LyricsSearchResult(format: .lrc, provider: "test", id: "c1", trackName: "Song", artistName: "Artist",
                               duration: 239, content: "[00:01.00]Hi", source: "test-synced"),
        ])
        let searched = try await provider.search(title: "Song", artist: "Artist", duration: 1, isrc: "")
        XCTAssertEqual(searched.map(\.format), [.ttml, .lrc])
        let duplicateTTML = try await plugin(#"local v={title="x",artist="y",duration_seconds=1,format="TTML",content="<tt/>"}; return {fetch=function() return {v,v} end,search=function() return {} end}"#)
        await assertThrows({ try await duplicateTTML.fetch(LyricsTrackQuery()) }, contains: "duplicate lyric format")
        let undeclared = try await plugin(#"local function r() return {{title="x",artist="y",duration_seconds=1,format="TTML",content="<tt/>"}} end; return {fetch=r,search=r}"#, formats: ["LRC"])
        await assertThrows({ try await undeclared.fetch(LyricsTrackQuery()) }, contains: "undeclared")
    }

    func testFetchAndSearchDropContentThatDoesNotMatchItsFormat() async throws {
        let script = #"""
        local function lyric(format, content)
          return {title="Song",artist="Artist",duration_seconds=2,format=format,content=content}
        end
        local invalid = {
          lyric("TTML", "<tt>"),
          lyric("LYL", "[1000,2000]Hi(1000,500)"),
          lyric("YRC", "[1000,1000](1000,500,0)"),
          lyric("LYS", "[lyrics: format@Lyricify Syllable]\n[4]Hi(1000,500)"),
        }
        local function results()
          return {invalid[1], invalid[2], invalid[3], invalid[4], lyric("LRC", "[00:01.00]Hi")}
        end
        return {fetch=results,search=function(query)
          if query.title == "invalid only" then return invalid end
          return results()
        end}
        """#
        let provider = try await plugin(script, formats: ["TTML", "LYL", "YRC", "LYS", "LRC"])
        let fetched = try await provider.fetch(LyricsTrackQuery())
        let searched = try await provider.search(title: "Song", artist: "Artist", duration: 2, isrc: "")
        let rejected = try await provider.search(title: "invalid only", artist: "Artist", duration: 2, isrc: "")
        XCTAssertEqual(fetched.map(\.format), [.lrc])
        XCTAssertEqual(searched, fetched)
        XCTAssertTrue(rejected.isEmpty)
    }

    func testPluginReceivesISRCAndInputLimits() async throws {
        let script = #"""
        local function result(input)
          assert(type(input.isrc) == "string", "isrc must always be a string")
          assert(math.type(input.duration_seconds) == "integer")
          local album = input.album == nil and "none" or input.album
          return {{title="Song",artist="Artist",duration_seconds=1,format="PLAIN_TEXT",
                   content="isrc:" .. input.isrc .. ";album:" .. album .. ";d=" .. input.duration_seconds}}
        end
        return {fetch=result,search=result}
        """#
        let provider = try await plugin(script)
        for isrc in ["USRC17607839", ""] {
            let fetched = try await provider.fetch(LyricsTrackQuery(title: "Song", album: "Album", isrc: isrc, durationSeconds: 239))
            XCTAssertEqual(fetched.first?.content, "isrc:\(isrc);album:Album;d=239")
            let searched = try await provider.search(title: "Song", artist: "Artist", duration: 239, isrc: isrc)
            XCTAssertEqual(searched.first?.content, "isrc:\(isrc);album:none;d=239")
        }
        let isrc = String(repeating: "X", count: 8193)
        await assertThrows({ try await provider.fetch(LyricsTrackQuery(isrc: isrc)) }, contains: "input too large")
        await assertThrows({ try await provider.search(title: "", artist: "", duration: 0, isrc: isrc) }, contains: "input too large")
    }

    func testPluginTracePreservesInputsAndLogsFullResponsesAndErrors() async throws {
        let messages = Mutex<[String]>([])
        let body = "First line\n" + String(repeating: "lyrics ", count: 1000) + "END"
        let http = FakeHTTP { _ in (200, body) }
        let script = #"""
        local function result(input)
          assert(input.title == "  Song  " and input.artist == "Artist & Co")
          assert(input.isrc == "gbaye9200070" and input.duration_seconds == 239)
          assert(input.album == nil or input.album == "  Album  ")
          local status, content = host.request("GET", "https://example.com/lyrics?q=Song", nil, {["User-Agent"]="Plugin/Test"})
          assert(status == 200)
          return {{title=input.title,artist=input.artist,duration_seconds=input.duration_seconds,
                   format="PLAIN_TEXT",content=content}}
        end
        return {fetch=result,search=result}
        """#
        let provider = try await plugin(script, http: http, trace: { message in messages.withLock { $0.append(message) } })
        let fetched = try await provider.fetch(LyricsTrackQuery(title: "  Song  ", artist: "Artist & Co", album: "  Album  ",
                                                              isrc: "gbaye9200070", durationSeconds: 239))
        let searched = try await provider.search(title: "  Song  ", artist: "Artist & Co", duration: 239, isrc: "gbaye9200070")
        XCTAssertEqual(fetched.first?.content, body)
        XCTAssertEqual(searched, fetched)
        XCTAssertEqual(http.calls.first?.headers, ["User-Agent": "Plugin/Test"])
        let log = messages.withLock { $0.joined(separator: "\n") }
        XCTAssertTrue(log.contains("method=fetch request"))
        XCTAssertTrue(log.contains("method=search request"))
        XCTAssertTrue(log.contains("album=\"  Album  \""))
        XCTAssertTrue(log.contains("isrc=\"gbaye9200070\""))
        XCTAssertTrue(log.contains("HTTP request GET https://example.com/lyrics?q=Song"))
        XCTAssertTrue(log.contains("status=200"))
        XCTAssertTrue(log.contains("body=\(body.debugDescription)"))
        XCTAssertTrue(log.contains("response[0]="))
        XCTAssertTrue(log.contains("content: \(body.debugDescription)"))

        let failing = try await plugin(#"return {fetch=function() local s,b=host.request("GET", 'https://example.com/fail'); error(b) end,search=function() return {} end}"#,
                                       http: FakeHTTP { _ in throw LyricsPluginError("network unavailable") },
                                       trace: { message in messages.withLock { $0.append(message) } })
        await assertThrows({ try await failing.fetch(LyricsTrackQuery()) }, contains: "network unavailable")
        let errors = messages.withLock { $0.joined(separator: "\n") }
        XCTAssertTrue(errors.contains("HTTP failed:"))
        XCTAssertTrue(errors.contains("method=fetch failed:"))
    }

    func testPluginCredit() async throws {
        for (field, expected, invalid) in [("", "", false), (#",credit="Provider credit""#, "Provider credit", false),
                                           (",credit=42", "", true), (#",credit=string.rep("x",1025)"#, "", true)] {
            let provider = try await plugin(#"local function result() return {{title="x",artist="y",duration_seconds=1,format="LRC",content="[00:01]Hi""# + field + "}} end; return {fetch=result,search=result}")
            if invalid {
                await assertThrows { try await provider.fetch(LyricsTrackQuery()) }
                await assertThrows { try await provider.search(title: "x", artist: "y", duration: 1, isrc: "") }
            } else {
                let fetched = try await provider.fetch(LyricsTrackQuery())
                let searched = try await provider.search(title: "x", artist: "y", duration: 1, isrc: "")
                XCTAssertEqual(fetched.first?.credit, expected)
                XCTAssertEqual(searched.first?.credit, expected)
            }
        }
    }

    func testHostHelpers() async throws {
        let script = #"""
        local function result()
          local v = host.json_decode('{"n":239,"f":238.64,"a":[1,null,2],"s":"\\u00e9\\ud83d\\ude00","t":true,' ..
            '"deep":[[[[[[[[[[[[[[[[[[1]]]]]]]]]]]]]]]]]]}')
          local x, n = v.deep, 0
          while type(x) == "table" and x[1] ~= nil do x = x[1]; n = n + 1 end
          local ok, err = pcall(host.json_decode, "{")
          local b64ok = pcall(host.base64_decode, "%%%")
          local parts = {
            "n=" .. v.n, "f=" .. v.f, "a=" .. #v.a, "s=" .. v.s, "t=" .. tostring(v.t), "deep=" .. n,
            "json=" .. tostring(ok) .. ":" .. tostring(err):match("JSON") ,
            "url=" .. host.urlencode("Creep & / Ráдио ~x"),
            "b64=" .. host.base64_decode("WzAwOjAxLjAwXUhp") .. ":" .. tostring(b64ok),
            "html=" .. host.html_unescape("don&apos;t &amp; &quot;x&quot; &#39;y&#39; &#x41; &unknown;"),
            "norm=" .. host.normalize("  Hello   (Official Video) World [feat. X]  "),
            "clean=" .. host.clean_title("Song (feat. Someone) [Live]"),
            "score=" .. string.format("%.2f", host.score("Hello", "Adele", 295, "hello", "adele", 295)),
            "reject=" .. host.score("Other", "Adele", 295, "hello", "adele", 295),
            "far=" .. host.score("Hello", "Adele", 301, "hello", "adele", 295),
            "id=" .. host.installation_id,
            "unpack=" .. select("#", unpack({1, 2, 3})),
          }
          return {{title="x",artist="y",duration_seconds=1,format="PLAIN_TEXT",content=table.concat(parts, "\n")}}
        end
        print("ignored")
        return {fetch=result,search=result}
        """#
        let provider = try await plugin(script)
        let lines = try await provider.fetch(LyricsTrackQuery()).first?.content.split(separator: "\n").map(String.init)
        XCTAssertEqual(lines, [
            "n=239", "f=238.64", "a=2", "s=é😀", "t=true", "deep=15", "json=false:JSON",
            "url=Creep+%26+%2F+R%C3%A1%D0%B4%D0%B8%D0%BE+~x", "b64=[00:01.00]Hi:false",
            "html=don't & \"x\" 'y' A &unknown;", "norm=hello world", "clean=song [live]",
            "score=1.00", "reject=-1", "far=-1", "id=\(installationID)", "unpack=3",
        ])
    }

    func testHTMLEntitiesUnescaping() {
        for (input, expected) in [("don&apos;t", "don't"), ("d&apos;accord", "d'accord"), ("A &amp; B", "A & B"),
                                  ("&quot;Hello&quot;", "\"Hello\""), ("&#39;test&#39;", "'test'"), ("a & b", "a & b"),
                                  ("&#0;", "\u{FFFD}")] {
            XCTAssertEqual(LyricsText.htmlUnescape(input), expected, input)
        }
    }

    // MARK: HTTP guards

    func testHTTPMethodsBodiesAndGuards() async throws {
        let http = FakeHTTP { _ in (422, "response") }
        let provider = try await plugin(#"""
            return {fetch=function()
              assert(host.get == nil)
              local url = "https://example.com/resource"
              for _, method in ipairs({"GET", "POST", "PUT", "PATCH", "DELETE"}) do
                local body = method ~= "GET" and method ~= "DELETE" and "a\0b" or nil
                local status, response = host.request(method, url, body, {["content-type"]="application/json"})
                assert(status == 422 and response == "response")
              end
              assert(not pcall(host.request, "TRACE", url))
              assert(not pcall(host.request, "GET", url, ""))
              assert(not pcall(host.request, "POST", url, {}))
              assert(not pcall(host.request, "POST", url, string.rep("x", 1048577)))
              assert(not pcall(host.request, "POST", "https://forbidden.example/", "data"))
              return {}
            end, search=function() return {} end}
            """#, http: http)
        _ = try await provider.fetch(LyricsTrackQuery())
        XCTAssertEqual(http.calls.map(\.method), [.get, .post, .put, .patch, .delete])
        let payload = Data([97, 0, 98])
        XCTAssertEqual(http.calls.map(\.body), [nil, payload, payload, payload, nil])
        XCTAssertTrue(http.calls.allSatisfy { $0.headers["Content-Type"] == "application/json" })

        let invalid = #"""
            host.request("POST", "https://example.com/", "data")
            return { fetch=function() return {} end, search=function() return {} end }
            """#
        await assertThrows({ try await plugin(invalid, http: http) }, contains: "network unavailable during validation")
        XCTAssertEqual(http.calls.count, 5)
    }

    func testHTTPHeaders() async throws {
        let cases: [(arguments: String, userAgent: String?, clientID: String?, invalid: Bool)] = [
            ("", nil, nil, false),
            (#", nil, {["x-client-id"]="App (https://example.com; contact@example.com)"}"#, nil, "App (https://example.com; contact@example.com)", false),
            (#", nil, {["User-Agent"]="Custom/1.0"}"#, "Custom/1.0", nil, false),
            (#", nil, {Host="other.example"}"#, nil, nil, true),
            (#", nil, {Authorization="secret"}"#, nil, nil, true),
            (#", nil, {["X-Client-ID"]="app\r\nInjected: yes"}"#, nil, nil, true),
            (#", nil, {["X-Client-ID"]=42}"#, nil, nil, true),
            (#", nil, "headers""#, nil, nil, true),
            (#", nil, {["X-Client-ID"]=""}"#, nil, nil, true),
            (#", nil, {["X-Client-ID"]=string.rep("x", 1025)}"#, nil, nil, true),
        ]
        for item in cases {
            let http = FakeHTTP { _ in (200, "ok") }
            let provider = try await plugin(#"return {fetch=function() host.request("GET", "https://example.com/""# + item.arguments + "); return {} end,search=function() return {} end}", http: http)
            if item.invalid {
                await assertThrows { try await provider.fetch(LyricsTrackQuery()) }
                XCTAssertTrue(http.calls.isEmpty, item.arguments)
            } else {
                _ = try await provider.fetch(LyricsTrackQuery())
                XCTAssertEqual(http.calls.count, 1)
                XCTAssertEqual(http.calls.first?.headers["User-Agent"], item.userAgent)
                XCTAssertEqual(http.calls.first?.headers["X-Client-Id"], item.clientID)
            }
        }
    }

    func testURLPolicyGuardsRequestsAndRedirects() async throws {
        let policy = LyricsPluginURLPolicy(allowedHosts: ["example.com"])
        XCTAssertNoThrow(try policy.check(URL(string: "https://example.com/a?b=c")!))
        XCTAssertNoThrow(try policy.check(URL(string: "http://example.com/")!))
        for url in ["https://forbidden.example/", "https://example.com:8443/", "https://user:pw@example.com/",
                    "ftp://example.com/", "file:///etc/passwd", "https://sub.example.com/"] {
            XCTAssertThrowsError(try policy.check(URL(string: url)!), url)
        }
        let http = FakeHTTP { _ in (200, "ok") }
        let provider = try await plugin(#"return {fetch=function() host.request("GET", "https://forbidden.example/a"); return {} end,search=function() return {} end}"#, http: http)
        await assertThrows({ try await provider.fetch(LyricsTrackQuery()) }, contains: "forbidden")
        XCTAssertTrue(http.calls.isEmpty)
        let failing = try await plugin(#"return {fetch=function() host.request("GET", "https://example.com/a"); return {} end,search=function() return {} end}"#,
                                       http: FakeHTTP { _ in throw LyricsPluginError("HTTP response too large") })
        await assertThrows({ try await failing.fetch(LyricsTrackQuery()) }, contains: "HTTP: HTTP response too large")
    }

    // MARK: Bundled providers

    func testBundledLrclib() async throws {
        let track = LyricsTrackQuery(title: "Hello", artist: "Adele", durationSeconds: 295)
        let handlers: [(String, String, @Sendable (URL) -> (Int, String))] = [
            ("lrclib", "lrclib-synced", { url in
                switch url.path {
                case "/api/search": (200, #"[{"trackName":"Hello","artistName":"Adele","duration":295,"syncedLyrics":"[00:01.00]Hi &amp; bye"}]"#)
                default: (404, "")
                }
            }),
        ]
        for (id, source, handler) in handlers {
            let provider = try await bundled(id, http: FakeHTTP(handler))
            let fetched = try await provider.fetch(track)
            XCTAssertEqual(fetched.first?.source, source, id)
            let searched = try await provider.search(title: "Hello", artist: "Adele", duration: 295, isrc: "")
            XCTAssertEqual(searched.map(\.source), [source], id)
        }
        let lrclib = try await bundled("lrclib", http: FakeHTTP { _ in (200, #"{"trackName":"Hello","artistName":"Adele","duration":295,"syncedLyrics":"[00:01.00]Hi &amp; bye"}"#) })
        let unescaped = try await lrclib.fetch(track)
        XCTAssertEqual(unescaped.first?.content, "[00:01.00]Hi & bye")
        XCTAssertEqual(unescaped.first?.format, .lrc)
    }

    func testBundledProviderHTTPError() async throws {
        for id in ["lrclib"] {
            let provider = try await bundled(id, http: FakeHTTP { _ in (500, "error") })
            await assertThrows({ try await provider.fetch(LyricsTrackQuery(title: "Hello", artist: "Adele", durationSeconds: 295)) },
                               contains: "HTTP 500")
        }
    }

    func testLrclibExactFallbackWithoutAlbum() async throws {
        let http = FakeHTTP { url in
            if url.path == "/api/get", query(url, "album_name") == nil {
                return (200, #"{"trackName":"Hello","artistName":"Adele","duration":295,"plainLyrics":"Hello"}"#)
            }
            return (404, "")
        }
        let provider = try await bundled("lrclib", http: http)
        let fetched = try await provider.fetch(LyricsTrackQuery(title: "Hello", artist: "Adele", album: "Compilation", durationSeconds: 295))
        XCTAssertEqual(fetched.map(\.source), ["lrclib-plain"])
        XCTAssertEqual(http.calls.count, 2)
        XCTAssertTrue(http.calls[0].url.absoluteString.contains("album_name=Compilation"))
        XCTAssertTrue(http.calls[0].url.absoluteString.contains("duration=295&"))
        XCTAssertFalse(http.calls[1].url.absoluteString.contains("album_name"))
    }

    private static let redISRC = "GBAYE9200070"
    private static let redTrack = #"{"isrc":"GBAYE9200070","title":"Creep","artist":"Radiohead","duration":238.64,"files":{"lrc":"https://lrc.red/s/GBAYE9200070.lrc","ttml":"https://lrc.red/s/GBAYE9200070.ttml"}}"#
    private static let redHits = #"{"hits":[{"isrc":"GBAYE9200071","title":"Wrong","artist":"Other","duration":20},{"isrc":"GBAYE9200070","title":"Creep","artist":"Radiohead","duration":238.64}],"next":"p24"}"#
    private static let redTTML = """
        <tt xmlns="http://www.w3.org/ns/ttml" xmlns:lrc="http://lrc.red/lyric-ttml-internal" lrc:timing="Word">
          <head><metadata><sourceMetadata xmlns="http://lrc.red/lyric-ttml-internal" leadingSilence="0">
            <translations><translation xml:lang="en"><text for="L1">Hi &amp; bye</text></translation></translations>
          </sourceMetadata></metadata></head>
          <body><div lrc:songPart="Chorus"><p lrc:key="L1" begin="1s" end="2s"><span begin="1s" end="2s">Hi &amp; bye</span></p></div></body>
        </tt>
        """
    private static let appleTTML = """
        <tt xmlns="http://www.w3.org/ns/ttml" xmlns:itunes="http://music.apple.com/lyric-ttml-internal" itunes:timing="Word">
          <head><metadata><iTunesMetadata xmlns="http://music.apple.com/lyric-ttml-internal" leadingSilence="0">
            <translations><translation xml:lang="en"><text for="L1">Hi &amp; bye</text></translation></translations>
          </iTunesMetadata></metadata></head>
          <body><div itunes:songPart="Chorus"><p itunes:key="L1" begin="1s" end="2s"><span begin="1s" end="2s">Hi &amp; bye</span></p></div></body>
        </tt>
        """

    private static func redBody(_ url: URL) -> (Int, String) {
        switch url.path {
        case "/s/\(redISRC).json": (200, redTrack)
        case "/s/\(redISRC).lrc": (200, "[00:01.00]Hi &amp; bye")
        case "/s/\(redISRC).ttml": (200, redTTML)
        case "/search.json": (200, redHits)
        default: (404, "")
        }
    }

    func testLrcRedLookup() async throws {
        for isrc in [Self.redISRC, ""] {
            let http = FakeHTTP(Self.redBody)
            let provider = try await bundled("lrc-red", http: http)
            let fetched = try await provider.fetch(LyricsTrackQuery(title: "Creep", artist: "Radiohead", isrc: isrc, durationSeconds: 239))
            XCTAssertEqual(fetched, [
                LyricsSearchResult(format: .lrc, provider: "lrc-red", id: Self.redISRC, trackName: "Creep",
                                   artistName: "Radiohead", duration: 238, content: "[00:01.00]Hi &amp; bye",
                                   source: "lrc-red-synced", credit: "[lrc.red](https://lrc.red)"),
                LyricsSearchResult(format: .ttml, provider: "lrc-red", id: Self.redISRC, trackName: "Creep",
                                   artistName: "Radiohead", duration: 238, content: Self.appleTTML,
                                   source: "lrc-red-ttml", credit: "[lrc.red](https://lrc.red)"),
            ])
            XCTAssertEqual(http.calls.count, isrc.isEmpty ? 4 : 3)
            for call in http.calls {
                XCTAssertEqual(call.url.host, "lrc.red")
                XCTAssertEqual(call.url.scheme, "https")
                let client = call.headers["X-Client-Id"] ?? ""
                XCTAssertTrue(client.contains("airmedy@proton.me") && client.contains("installation=\(installationID)"), client)
            }
            if isrc.isEmpty { XCTAssertEqual(query(http.calls[0].url, "q"), "Creep Radiohead") }
            let searched = try await provider.search(title: "Creep", artist: "Radiohead", duration: 239, isrc: isrc)
            XCTAssertEqual(searched, fetched)
        }
    }

    func testLrcRedChecksLRCContentBeforeReturningFormat() async throws {
        let cases: [(String, LyricsFormat)] = [
            ("Hi & bye\nSecond line", .plainText),
            ("[ar:Radiohead]\n[ti:Creep]\nHi & bye", .plainText),
            ("[00:01.]Hi\n[1234:01]Bye\n[00:001]Wrong\n[00:01.1234567]Too precise", .plainText),
            ("[00:01.00]Hi & bye", .lrc),
            ("[ar:Radiohead]\r\n[0:1]Hi & bye", .lrc),
            ("\u{FEFF}[123:45:123456]Hi & bye", .lrc),
            ("<00:01.123>Hi & bye", .lrc),
        ]
        for (content, format) in cases {
            let http = FakeHTTP { url in
                if url.path.hasSuffix(".lrc") { return (200, content) }
                if url.path.hasSuffix(".ttml") { return (404, "") }
                return Self.redBody(url)
            }
            let provider = try await bundled("lrc-red", http: http)
            let fetched = try await provider.fetch(LyricsTrackQuery(isrc: Self.redISRC))
            let searched = try await provider.search(title: "Creep", artist: "Radiohead", duration: 239, isrc: "")
            XCTAssertEqual(fetched, searched)
            XCTAssertEqual(fetched.count, 1)
            XCTAssertEqual(fetched.first?.format, format, content)
            XCTAssertEqual(fetched.first?.source, format == .lrc ? "lrc-red-synced" : "lrc-red-plain")
            XCTAssertEqual(fetched.first?.content, content)
        }
    }

    func testLrcRedAddsMissingKeysToLineTimedParagraphs() async throws {
        let source = """
        <tt xmlns="http://www.w3.org/ns/ttml" xmlns:lrc="http://lrc.red/lyric-ttml-internal" lrc:timing="Line">
          <head><metadata><sourceMetadata xmlns="http://lrc.red/lyric-ttml-internal">
            <translations><translation xml:lang="en"><text for="lrc-red-line-1">Existing translation</text></translation></translations>
          </sourceMetadata></metadata></head>
          <body><div>
            <!-- <p begin="1s" end="2s">Comment</p> -->
            <p begin="00:00:04.041" end="00:00:05.973" label="a > b">One, two</p>
            <p
              lrc:key = 'lrc-red-line-1' begin="6s" end="7s">Existing key</p>
            <p lrc:key="" begin="7s" end="8s">Empty key</p>
          </div></body>
        </tt>
        """
        let http = FakeHTTP { url in
            url.path.hasSuffix(".ttml") ? (200, source) : Self.redBody(url)
        }
        let provider = try await bundled("lrc-red", http: http)
        let variants = try await provider.fetch(LyricsTrackQuery(isrc: Self.redISRC))
        let converted = try XCTUnwrap(variants.first { $0.format == .ttml })
        XCTAssertTrue(converted.content.contains(#"<!-- <p begin="1s" end="2s">Comment</p> -->"#))
        XCTAssertTrue(converted.content.contains("itunes:key = 'lrc-red-line-1'"))
        XCTAssertTrue(converted.content.contains(#"<p itunes:key="lrc-red-line-2""#))
        XCTAssertTrue(converted.content.contains(#"<p itunes:key="lrc-red-line-3""#))

        let lines = try TTMLLyricsParser.parse(converted.content).lines
        XCTAssertEqual(lines.map(\.startTime), [4_041, 6_000, 7_000])
        XCTAssertEqual(lines.map(\.endTime), [5_973, 7_000, 8_000])
        XCTAssertEqual(lines.map { $0.words.first?.word }, ["One, two", "Existing key", "Empty key"])
        XCTAssertEqual(lines.map(\.translatedLyric), ["", "Existing translation", ""])
    }

    func testLrcRedReturnsUntimedTTMLAsPlainText() async throws {
        let source = """
        <tt xmlns="http://www.w3.org/ns/ttml" xmlns:lrc="http://lrc.red/lyric-ttml-internal" lrc:timing='None'>
          <head><metadata><sourceMetadata><translations><translation><text>Skip metadata</text></translation></translations></sourceMetadata></metadata></head>
          <body><div><p>Hi &amp; <span>bye</span></p><p/></div>
          <div><p>Second line<!-- skip comment --><br/>Next line</p><p><![CDATA[A &amp; B]]></p></div></body>
        </tt>
        """
        let http = FakeHTTP { url in
            url.path.hasSuffix(".ttml") ? (200, source) : Self.redBody(url)
        }
        let provider = try await bundled("lrc-red", http: http)
        let fetched = try await provider.fetch(LyricsTrackQuery(isrc: Self.redISRC))
        let searched = try await provider.search(title: "Creep", artist: "Radiohead", duration: 239, isrc: Self.redISRC)
        XCTAssertEqual(fetched, searched)
        XCTAssertEqual(fetched.map(\.format), [.lrc, .plainText])
        let plain = try XCTUnwrap(fetched.last)
        XCTAssertEqual(plain.source, "lrc-red-plain")
        XCTAssertEqual(plain.content, "Hi & bye\n\nSecond line\nNext line\nA &amp; B")
    }

    func testLrcRedMissesAndErrors() async throws {
        let cases: [(path: String, status: Int, body: String, isrc: String, error: String?, want: Int)] = [
            ("/s/\(Self.redISRC).json", 404, "", Self.redISRC, nil, 0),
            ("/search.json", 200, #"{"hits":[]}"#, "", nil, 0),
            ("/search.json", 200, #"{"hits":[{"isrc":"GBAYE9200070","title":"Wrong","artist":"Other","duration":20}]}"#, "", nil, 0),
            ("/s/\(Self.redISRC).lrc", 404, "", Self.redISRC, nil, 1),
            ("/s/\(Self.redISRC).json", 200, #"{"isrc":"GBAYE9200070","files":{}}"#, Self.redISRC, nil, 0),
            ("/search.json", 200, "{", "", "JSON", 0),
            ("/search.json", 200, #""bad""#, "", "search", 0),
            ("/search.json", 429, "", "", "HTTP 429", 0),
            ("/s/\(Self.redISRC).ttml", 503, "", Self.redISRC, "HTTP 503", 0),
            ("/s/\(Self.redISRC).json", 200, #"{"files":{"lrc":"https://other.example/song.lrc"}}"#, Self.redISRC, "URL", 0),
        ]
        for item in cases {
            let http = FakeHTTP { url in
                XCTAssertFalse(item.isrc == Self.redISRC && url.path == "/search.json")
                return url.path == item.path ? (item.status, item.body) : Self.redBody(url)
            }
            let provider = try await bundled("lrc-red", http: http)
            let track = LyricsTrackQuery(title: "Creep", artist: "Radiohead", isrc: item.isrc, durationSeconds: 239)
            if let error = item.error {
                await assertThrows({ try await provider.fetch(track) }, contains: error)
            } else {
                let fetched = try await provider.fetch(track)
                XCTAssertEqual(fetched.count, item.want, item.path)
            }
        }
        let bounded = FakeHTTP { url in
            if url.path == "/search.json" {
                XCTAssertEqual(query(url, "q"), "Creep & / Radiohead")
                return (200, #"{"hits":[{"isrc":"GBAYE9200070"},{"isrc":"GBAYE9200070"},{"isrc":"GBAYE9200070"},{"isrc":"GBAYE9200070"}]}"#)
            }
            return Self.redBody(url)
        }
        let provider = try await bundled("lrc-red", http: bounded)
        let found = try await provider.search(title: "Creep & /", artist: "Radiohead", duration: 239, isrc: "")
        XCTAssertEqual(found.count, 6)
        XCTAssertEqual(bounded.calls.count, 10)
        await assertThrows({ try await provider.search(title: "Creep", artist: "Radiohead", duration: 239, isrc: "../bad") }, contains: "ISRC")
    }

    // MARK: Store

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    /// Stored (uncompressed) ZIP with arbitrary entry names. Content follows the file name:
    /// `plugin.json` gets the manifest, `main.lua` the script, folders nothing, others their path.
    private func zip(id: String, script: String, names: [String] = ["plugin.json", "main.lua"]) throws -> URL {
        let manifest = try JSONSerialization.data(withJSONObject: [
            "api_version": 1, "type": "lyrics_provider", "id": id, "name": "Test", "version": "2.3.4-beta.1", "entry": "main.lua",
            "allowed_hosts": ["example.com"], "formats": ["LRC"],
        ] as [String: Any])
        var local = Data(), central = Data()
        func le16(_ value: Int) -> Data { withUnsafeBytes(of: UInt16(value).littleEndian) { Data($0) } }
        func le32(_ value: UInt32) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        for name in names {
            let data = switch (name as NSString).lastPathComponent {
            case _ where name.hasSuffix("/"): Data()
            case "plugin.json": manifest
            case "main.lua": Data(script.utf8)
            default: Data(name.utf8)
            }
            let crc = LyricsPluginArchive.crc32(data)
            let offset = UInt32(local.count)
            let nameData = Data(name.utf8)
            let size = le32(UInt32(data.count))
            let fields: [Data] = [le32(0x0403_4B50), le16(20), le16(0), le16(0), le32(0), le32(crc), size, size,
                                  le16(nameData.count), le16(0), nameData, data]
            fields.forEach { local.append($0) }
            let directory: [Data] = [le32(0x0201_4B50), le16(20), le16(20), le16(0), le16(0), le32(0), le32(crc), size, size,
                                     le16(nameData.count), le16(0), le16(0), le16(0), le16(0), le32(0), le32(offset), nameData]
            directory.forEach { central.append($0) }
        }
        var archive = local
        archive.append(central)
        let trailer: [Data] = [le32(0x0605_4B50), le16(0), le16(0), le16(names.count), le16(names.count),
                               le32(UInt32(central.count)), le32(UInt32(local.count)), le16(0)]
        trailer.forEach { archive.append($0) }
        let url = try temporaryDirectory().appendingPathComponent("plugin.zip")
        try archive.write(to: url)
        return url
    }

    func testInstallLifecycle() async throws {
        let root = try temporaryDirectory().appendingPathComponent("plugins")
        let store = FileLyricsPluginStore(bundled: FileLyricsPluginStore.bundledDirectory, root: root, http: FakeHTTP())
        let archive = try zip(id: "custom", script: validScript)
        let id = try await store.install(archive: archive)
        XCTAssertEqual(id, "custom")
        var inspection = await store.inspect(id: id)
        XCTAssertEqual(inspection.plugin.status, .ready)
        XCTAssertEqual(inspection.plugin.formats, [.lrc])
        XCTAssertEqual(inspection.plugin.version, "2.3.4-beta.1")
        XCTAssertFalse(inspection.plugin.bundled)
        XCTAssertNotNil(inspection.provider)
        await assertThrows({ try await store.install(archive: archive) }, contains: "already installed")

        try Data("return {".utf8).write(to: root.appendingPathComponent("custom/main.lua"))
        inspection = await store.inspect(id: id)
        XCTAssertEqual(inspection.plugin.status, .invalid)
        XCTAssertNil(inspection.provider)
        try FileManager.default.removeItem(at: root.appendingPathComponent("custom/main.lua"))
        inspection = await store.inspect(id: id)
        XCTAssertEqual(inspection.plugin.status, .missing)

        try await store.remove(id: id)
        try await store.remove(id: id)
        await assertThrows { try await store.remove(id: "lrclib") }
        await assertThrows { try await store.remove(id: "../outside") }
        _ = try await store.install(archive: archive)
        let entries = try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
        XCTAssertEqual(entries, [".installation-id", "custom"])
    }

    func testSearchResultUsesProviderNameFromManifest() async throws {
        let store = FileLyricsPluginStore(bundled: nil, root: try temporaryDirectory(), http: FakeHTTP())
        let script = """
        local function lyrics()
            return {{title="Song", artist="Artist", duration_seconds=1, format="LRC", content="[00:01]Words"}}
        end
        return {fetch=lyrics, search=lyrics}
        """
        let id = try await store.install(archive: zip(id: "custom", script: script))
        let lookup = LyricsProviderLookup(store: store, preferences: {
            LyricsPluginPreferences(providers: [.init(id: id, enabled: true)], formats: LyricsPluginPreferences.defaultFormats)
        })
        let result = try await lookup.search(title: "Song", artist: "Artist", duration: 1, isrc: "")
        XCTAssertEqual(result.first?.providerName, "Test")
        XCTAssertEqual(result.first?.provider, "custom")
    }

    func testZipValidationLeavesNoFiles() async throws {
        let cases: [(id: String, script: String, names: [String])] = [
            ("test", validScript, ["plugin.json", "../main.lua"]),
            ("test", validScript, ["plugin.json", "plugin.json"]),
            ("test", validScript, ["plugin.json", "/main.lua"]),
            ("test", validScript, ["plugin.json", "main.lua", "lib/../../escape.txt"]),
            ("test", validScript, ["plugin.json", "main.lua", "README.md", "readme.md"]),
            ("test", validScript, ["plugin.json", "main.lua", "lib", "lib/util.lua"]),
            ("test", validScript, ["a/plugin.json", "a/main.lua", "b/plugin.json", "b/main.lua"]),
            ("test", validScript, ["outer/inner/plugin.json", "outer/inner/main.lua"]),
            ("test", validScript, ["plugin.json", "pkg/main.lua"]),
            ("test", validScript, ["pkg/plugin.json", "pkg/../main.lua"]),
            ("lrclib", validScript, ["plugin.json", "main.lua"]),
            ("lrc-red", validScript, ["plugin.json", "main.lua"]),
            ("test", "return {", ["plugin.json", "main.lua"]),
            ("test", "return {}", ["plugin.json", "main.lua"]),
            ("test", #"host.request("GET", "https://example.com/"); "# + validScript, ["plugin.json", "main.lua"]),
            ("test", String(repeating: " ", count: LuaLyricsProvider.maxScriptBytes + 1), ["plugin.json", "main.lua"]),
        ]
        for item in cases {
            let root = try temporaryDirectory().appendingPathComponent("plugins")
            let store = FileLyricsPluginStore(bundled: nil, root: root, http: FakeHTTP())
            let archive = try zip(id: item.id, script: item.script, names: item.names)
            await assertThrows { try await store.install(archive: archive) }
            let entries = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
            XCTAssertTrue(entries.isEmpty, "\(item.names) \(entries)")
        }
        let corrupt = try temporaryDirectory().appendingPathComponent("corrupt.zip")
        try Data("not a zip".utf8).write(to: corrupt)
        let store = FileLyricsPluginStore(bundled: nil, root: try temporaryDirectory(), http: FakeHTTP())
        await assertThrows { try await store.install(archive: corrupt) }
    }

    func testInstallCopiesExtraFilesAndUnwrapsOneTopLevelFolder() async throws {
        let cases: [(names: [String], copied: [String])] = [
            (["plugin.json", "main.lua", "README.md", "lib/", "lib/util.lua"], ["README.md", "lib/util.lua", "main.lua", "plugin.json"]),
            (["pkg/", "pkg/plugin.json", "pkg/main.lua", "pkg/assets/icon.txt", "__MACOSX/pkg/._main.lua", "pkg/.DS_Store", "notes.txt"],
             ["assets/icon.txt", "main.lua", "plugin.json"]),
        ]
        for item in cases {
            let root = try temporaryDirectory().appendingPathComponent("plugins")
            let store = FileLyricsPluginStore(bundled: nil, root: root, http: FakeHTTP())
            let id = try await store.install(archive: zip(id: "custom", script: validScript, names: item.names))
            let directory = root.appendingPathComponent(id)
            let enumerator = try XCTUnwrap(FileManager.default.enumerator(atPath: directory.path))
            let copied = enumerator.compactMap { $0 as? String }.filter {
                var isDirectory: ObjCBool = false
                FileManager.default.fileExists(atPath: directory.appendingPathComponent($0).path, isDirectory: &isDirectory)
                return !isDirectory.boolValue
            }.sorted()
            XCTAssertEqual(copied, item.copied, "\(item.names)")
            let extra = item.copied.first { $0 != "main.lua" && $0 != "plugin.json" }!
            let original = item.names.first { $0.hasSuffix(extra) }!
            XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent(extra)), Data(original.utf8))
            let inspection = await store.inspect(id: id)
            XCTAssertEqual(inspection.plugin.status, .ready)
        }
    }

    func testSymlinkedPluginFileIsRejected() async throws {
        let root = try temporaryDirectory()
        let store = FileLyricsPluginStore(bundled: nil, root: root, http: FakeHTTP())
        _ = try await store.install(archive: try zip(id: "test", script: validScript))
        let path = root.appendingPathComponent("test/main.lua")
        try FileManager.default.removeItem(at: path)
        try FileManager.default.createSymbolicLink(atPath: path.path, withDestinationPath: "/etc/passwd")
        let inspection = await store.inspect(id: "test")
        XCTAssertEqual(inspection.plugin.status, .invalid)
        XCTAssertNil(inspection.provider)
        try await store.remove(id: "test")
    }

    func testBundledPluginsAndInstallationID() async throws {
        let root = try temporaryDirectory()
        let store = FileLyricsPluginStore(bundled: bundledPluginDirectory, root: root, http: FakeHTTP())
        var ids: [String] = []
        for (id, name, formats) in [("lrc-red", "lrc.red", [LyricsFormat.lrc, .ttml, .plainText]), ("lrclib", "LRCLIB", [.plainText, .lrc])] {
            let inspection = await store.inspect(id: id)
            XCTAssertEqual(inspection.plugin, LyricsPlugin(id: id, name: name, version: "1.0.0", homepage: "https://github.com/misa198/airmedy", bundled: true, formats: formats, status: .ready))
            ids.append(try XCTUnwrap(inspection.provider as? LuaLyricsProvider).installationID)
            await assertThrows { try await store.remove(id: id) }
        }
        XCTAssertEqual(Set(ids).count, 1)
        XCTAssertNotNil(UUID(uuidString: ids[0]))
        let reopened = await FileLyricsPluginStore(bundled: bundledPluginDirectory, root: root).inspect(id: "lrclib")
        XCTAssertEqual((reopened.provider as? LuaLyricsProvider)?.installationID, ids[0])
        let other = await FileLyricsPluginStore(bundled: bundledPluginDirectory,
                                                root: try temporaryDirectory()).inspect(id: "lrclib")
        XCTAssertNotEqual((other.provider as? LuaLyricsProvider)?.installationID, ids[0])
        let unknown = await store.inspect(id: "absent")
        XCTAssertEqual(unknown.plugin.status, .missing)
    }

    // MARK: Preferences and persistence

    func testPreferencesValidationAndPersistence() async throws {
        XCTAssertEqual(LyricsPluginPreferences.default.providers.map(\.id), ["lrc-red", "lrclib"])
        XCTAssertEqual(LyricsPluginPreferences.default.formats, [.ttml, .lqe, .lys, .yrc, .qrc, .spl, .lrc, .lyl, .plainText])
        let invalid = [
            LyricsPluginPreferences(providers: Array(LyricsPluginPreferences.defaultProviders.prefix(1)), formats: LyricsPluginPreferences.defaultFormats),
            LyricsPluginPreferences(providers: LyricsPluginPreferences.defaultProviders + [.init(id: "lrclib", enabled: true)], formats: LyricsPluginPreferences.defaultFormats),
            LyricsPluginPreferences(providers: LyricsPluginPreferences.defaultProviders + [.init(id: "../x", enabled: true)], formats: LyricsPluginPreferences.defaultFormats),
            LyricsPluginPreferences(providers: LyricsPluginPreferences.defaultProviders, formats: [.lrc, .lrc, .ttml]),
            LyricsPluginPreferences(providers: LyricsPluginPreferences.defaultProviders, formats: [.lrc]),
            LyricsPluginPreferences(providers: LyricsPluginPreferences.defaultProviders, formats: [.lrc, .plainText]),
        ]
        for value in invalid { XCTAssertThrowsError(try value.validate()) }

        let url = try temporaryDirectory().appendingPathComponent("airmedy.sqlite")
        let store = SQLiteStore()
        try await store.open(url: url)
        let loaded = try await store.lyricsPluginPreferences()
        XCTAssertEqual(loaded, .default)
        let changed = LyricsPluginPreferences(providers: [.init(id: "custom", enabled: true), .init(id: "lrclib", enabled: false),
                                                         .init(id: "lrc-red", enabled: true)],
                                              formats: [.plainText, .lrc, .qrc, .ttml, .lqe, .yrc, .lys, .spl, .lyl])
        try await store.saveLyricsPluginPreferences(changed)
        for value in invalid {
            do { try await store.saveLyricsPluginPreferences(value); XCTFail("saved invalid preferences") } catch {}
        }
        await store.close()
        let reopened = SQLiteStore()
        try await reopened.open(url: url)
        let persisted = try await reopened.lyricsPluginPreferences()
        XCTAssertEqual(persisted, changed)
        // An older saved order keeps its priorities while missing formats are appended.
        try SQLiteConnection(url: url).run(#"UPDATE app_settings SET lyrics_format_order='["PLAIN_TEXT","LRC","LRC"]' WHERE id=1"#)
        let completed = try await reopened.lyricsPluginPreferences()
        XCTAssertEqual(completed.formats, [.plainText, .lrc, .ttml, .lqe, .lys, .yrc, .qrc, .spl, .lyl])
        await reopened.close()
    }

    func testPluginManagementPreservesReinstalledPreferences() async throws {
        let settings = MemorySettings(LyricsPluginPreferences(
            providers: LyricsPluginPreferences.defaultProviders + [.init(id: "custom", enabled: false)], formats: LyricsPluginPreferences.defaultFormats))
        let store = ManagementStore()
        let service = LyricsPluginService(store: store, settings: settings)
        try await service.install(archive: URL(fileURLWithPath: "/plugin.zip"))
        var value = await settings.value
        XCTAssertEqual(value.providers.count, 3)
        XCTAssertEqual(value.providers[2], .init(id: "custom", enabled: false))
        try await service.remove(id: "custom")
        value = await settings.value
        XCTAssertEqual(value.providers.count, 2)
        await assertThrows { try await service.remove(id: "lrclib") }
        value = await settings.value
        XCTAssertEqual(value.providers.count, 2)
        try await service.install(archive: URL(fileURLWithPath: "/plugin.zip"))
        value = await settings.value
        XCTAssertEqual(value.providers.last, .init(id: "custom", enabled: true))
        let list = try await service.list()
        XCTAssertEqual(list.map(\.id), ["lrc-red", "lrclib", "custom"])
        await assertThrows { try await service.update(LyricsPluginPreferences(providers: [], formats: LyricsPluginPreferences.defaultFormats)) }
    }

    func testPluginManagementCleansFailedInstallAndRetainsMissingEntry() async throws {
        let settings = MemorySettings(.default, failSave: true)
        let store = ManagementStore()
        let service = LyricsPluginService(store: store, settings: settings)
        await assertThrows({ try await service.install(archive: URL(fileURLWithPath: "/plugin.zip")) }, contains: "disk full")
        var installed = await store.installed
        var removed = await store.removed
        XCTAssertFalse(installed)
        XCTAssertEqual(removed, ["custom"])
        var value = await settings.value
        XCTAssertEqual(value.providers.count, 2)
        await settings.setFailSave(false)
        try await service.install(archive: URL(fileURLWithPath: "/plugin.zip"))
        await settings.setFailSave(true)
        await assertThrows { try await service.remove(id: "custom") }
        value = await settings.value
        installed = await store.installed
        removed = await store.removed
        XCTAssertEqual(value.providers.count, 3)
        XCTAssertFalse(installed)
        XCTAssertEqual(removed, ["custom", "custom"])
    }

    // MARK: Lookup scheduling

    private func lookup(_ providers: [FakeProvider], formats: [LyricsFormat] = LyricsPluginPreferences.defaultFormats,
                        preferences: [LyricsProviderPreference]? = nil, budget: Duration = .seconds(34),
                        report: (@Sendable (String, String) -> Void)? = nil) -> LyricsProviderLookup {
        let preferences = preferences ?? providers.map { LyricsProviderPreference(id: $0.id, enabled: true) }
        let settings = MemorySettings(LyricsPluginPreferences(providers: preferences, formats: formats))
        return LyricsProviderLookup(store: LookupStore(providers: providers),
                                    preferences: settings.lyricsPluginPreferences,
                                    budget: budget, report: report)
    }

    func testPriorityIndependentOfArrival() async throws {
        var results = try await lookup([FakeProvider("first", .plainText), FakeProvider("second", .lrc, delay: .milliseconds(10))])
            .fetch(LyricsTrackQuery())
        XCTAssertEqual(results.first?.provider, "second")
        results = try await lookup([FakeProvider("first", .lrc, delay: .milliseconds(10)), FakeProvider("second", .lrc)])
            .fetch(LyricsTrackQuery())
        XCTAssertEqual(results.first?.provider, "first")
        results = try await lookup([FakeProvider("first", .lrc), FakeProvider("second", .plainText)], formats: [.plainText, .lrc])
            .search(title: "song", artist: "artist", duration: 1, isrc: "")
        XCTAssertEqual(results.map(\.provider), ["second", "first"])
    }

    func testTTMLWinsByDefaultAndSearchUsesSameOrder() async throws {
        let subject = lookup([FakeProvider("first", .lrc), FakeProvider("second", .ttml)])
        let fetched = try await subject.fetch(LyricsTrackQuery())
        XCTAssertEqual(fetched.first?.format, .ttml)
        let searched = try await subject.search(title: "song", artist: "artist", duration: 1, isrc: "")
        XCTAssertEqual(searched.map(\.provider), ["second", "first"])
        let lrcFirst = try await lookup([FakeProvider("first", .ttml), FakeProvider("second", .lrc)],
                                        formats: [.lrc, .plainText, .ttml]).fetch(LyricsTrackQuery())
        XCTAssertEqual(lrcFirst.first?.format, .lrc)
    }

    func testNewProviderFormatsUseGlobalPriority() async throws {
        let formats: [LyricsFormat] = [.lrc, .qrc, .lqe, .ttml, .lys, .yrc, .spl, .lyl, .plainText]
        let results = try await lookup([FakeProvider("line", .lrc), FakeProvider("yrc", .yrc),
                                        FakeProvider("qrc", .qrc), FakeProvider("quick", .lqe)], formats: formats)
            .search(title: "song", artist: "artist", duration: 1, isrc: "")
        XCTAssertEqual(results.map(\.format), [.lrc, .qrc, .lqe, .yrc])
    }

    func testSearchUsesSavedProviderOrderWhenResultsArrive() async throws {
        let started = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        defer { release.continuation.finish() }
        var lrclib = FakeProvider("lrclib", .lrc)
        lrclib.beforeLookup = {
            started.continuation.yield(())
            var gate = release.stream.makeAsyncIterator()
            _ = await gate.next()
        }
        let plugins = LookupStore(providers: [lrclib, FakeProvider("lrc-red", .lrc)])
        let database = SQLiteStore()
        try await database.open(url: temporaryDirectory().appendingPathComponent("airmedy.sqlite"))
        let settings = LyricsPluginService(store: plugins, settings: database)
        let lookup = LyricsProviderLookup(store: plugins, preferences: settings.preferences)
        let search = Task {
            defer { started.continuation.finish() }
            return try await lookup.search(title: "song", artist: "artist", duration: 1, isrc: "")
        }
        var start = started.stream.makeAsyncIterator()
        let providerStarted = await start.next() != nil
        XCTAssertTrue(providerStarted)

        var preferences = LyricsPluginPreferences.default
        preferences.providers.reverse()
        try await settings.update(preferences)
        release.continuation.finish()

        let results = try await search.value
        XCTAssertEqual(results.map(\.format), [.lrc, .lrc])
        XCTAssertEqual(results.map(\.provider), ["lrclib", "lrc-red"])
        await database.close()
    }

    func testDefaultPreferencesRankBundledProviders() async throws {
        let results = try await lookup([FakeProvider("lrclib", .lrc), FakeProvider("lrc-red", .lrc)],
                                       preferences: LyricsPluginPreferences.defaultProviders).fetch(LyricsTrackQuery())
        XCTAssertEqual(results.first?.provider, "lrc-red")
    }

    func testFailureIsolationAndConcurrencyLimit() async throws {
        let counter = ActiveCounter()
        var providers = ["a", "b", "c", "d", "e"].map {
            FakeProvider($0, .lrc, delay: .milliseconds(5), error: LyricsPluginError("HTTP failed"), counter: counter)
        }
        providers[0] = FakeProvider("a", .lrc, error: LyricsPluginError.timedOut, counter: counter)
        providers[4] = FakeProvider("e", .lrc, counter: counter)
        let results = try await lookup(providers).fetch(LyricsTrackQuery())
        XCTAssertEqual(results.first?.provider, "e")
        XCTAssertLessThanOrEqual(counter.max, 3)
        await assertThrows({ try await self.lookup([FakeProvider("a", .lrc, error: LyricsPluginError("HTTP failed"))]).fetch(LyricsTrackQuery()) },
                           contains: "a: HTTP failed")
        let misses = try await lookup([FakeProvider("a", nil), FakeProvider("b", nil)]).fetch(LyricsTrackQuery())
        XCTAssertTrue(misses.isEmpty)
        let disabled = try await lookup([FakeProvider("a", .lrc)], preferences: [.init(id: "a", enabled: false)]).fetch(LyricsTrackQuery())
        XCTAssertTrue(disabled.isEmpty)
        await assertThrows({ try await self.lookup([], preferences: [.init(id: "gone", enabled: true)]).fetch(LyricsTrackQuery()) },
                           contains: "gone")
    }

    func testSearchAndFetchReportProviderFailureDespiteFallback() async throws {
        let reports = Mutex<[String]>([])
        let subject = lookup([FakeProvider("broken", .ttml, error: LyricsPluginError("HTTP failed")),
                              FakeProvider("fallback", .lrc)]) { message, detail in
            reports.withLock { $0.append("\(message) \(detail)") }
        }

        let fetched = try await subject.fetch(LyricsTrackQuery())
        let searched = try await subject.search(title: "song", artist: "artist", duration: 1, isrc: "")
        XCTAssertEqual(fetched.map(\.provider), ["fallback"])
        XCTAssertEqual(searched.map(\.provider), ["fallback"])
        XCTAssertEqual(reports.withLock { $0 }, [
            "lyrics provider call failed operation=fetch provider=broken HTTP failed",
            "lyrics provider call failed operation=search provider=broken HTTP failed",
        ])
    }

    func testLookupCancellationDiscardsResults() async throws {
        let subject = lookup([FakeProvider("a", .lrc, delay: .seconds(5))])
        let task = Task { try await subject.fetch(LyricsTrackQuery()) }
        try await Task.sleep(for: .milliseconds(20))
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("expected cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
    }

    func testLookupDeadlineKeepsValidFallback() async throws {
        let providers = [FakeProvider("fallback", .plainText)]
            + ["a", "b", "c", "d", "e", "f", "g", "h", "i"].map { FakeProvider($0, .lrc, delay: .seconds(60)) }
        let started = ContinuousClock.now
        let results = try await lookup(providers, budget: .milliseconds(300)).fetch(LyricsTrackQuery())
        XCTAssertEqual(results.map(\.provider), ["fallback"])
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(5))
    }

    func testLookupCompletesEarlyWithoutWaitingForLowerPriority() async throws {
        let started = ContinuousClock.now
        let results = try await lookup([FakeProvider("first", .lrc), FakeProvider("second", .lrc, delay: .seconds(60))])
            .fetch(LyricsTrackQuery())
        XCTAssertEqual(results.first?.provider, "first")
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(1))
    }
}

// MARK: Test doubles

private actor MemorySettings: LyricsPluginSettingsRepository {
    var value: LyricsPluginPreferences
    var failSave: Bool

    init(_ value: LyricsPluginPreferences, failSave: Bool = false) {
        self.value = value
        self.failSave = failSave
    }

    func setFailSave(_ fail: Bool) { failSave = fail }
    func lyricsPluginPreferences() async throws -> LyricsPluginPreferences { value }
    func saveLyricsPluginPreferences(_ preferences: LyricsPluginPreferences) async throws {
        if failSave { throw LyricsPluginError("disk full") }
        value = preferences
    }
}

private actor ManagementStore: LyricsPluginStore {
    var installed = false
    var removed: [String] = []

    func inspect(id: String) async -> LyricsPluginInspection {
        LyricsPluginInspection(plugin: LyricsPlugin(id: id, name: id, bundled: LyricsPluginPreferences.bundledProviderIDs.contains(id),
                                                    status: id == "custom" ? .missing : .ready))
    }
    func install(archive: URL) async throws -> String {
        installed = true
        return "custom"
    }
    func remove(id: String) async throws {
        if LyricsPluginPreferences.bundledProviderIDs.contains(id) { throw LyricsPluginError("bundled") }
        installed = false
        removed.append(id)
    }
}

private final class ActiveCounter: Sendable {
    private let state = Mutex((active: 0, max: 0))
    var max: Int { state.withLock { $0.max } }
    func enter() { state.withLock { $0.active += 1; $0.max = Swift.max($0.max, $0.active) } }
    func leave() { state.withLock { $0.active -= 1 } }
}

private struct FakeProvider: LyricsProvider {
    let id: String
    let format: LyricsFormat?
    var delay: Duration = .zero
    var error: LyricsPluginError?
    var counter: ActiveCounter?
    var beforeLookup: (@Sendable () async -> Void)?

    init(_ id: String, _ format: LyricsFormat?, delay: Duration = .zero, error: LyricsPluginError? = nil,
         counter: ActiveCounter? = nil) {
        self.id = id
        self.format = format
        self.delay = delay
        self.error = error
        self.counter = counter
    }

    func fetch(_ track: LyricsTrackQuery) async throws -> [LyricsSearchResult] {
        counter?.enter()
        defer { counter?.leave() }
        await beforeLookup?()
        if delay > .zero { try await Task.sleep(for: delay) }
        if let error { throw error }
        return format.map { [LyricsSearchResult(format: $0, provider: id, content: "chosen", source: id)] } ?? []
    }

    func search(title: String, artist: String, duration: Int, isrc: String) async throws -> [LyricsSearchResult] {
        try await fetch(LyricsTrackQuery())
    }
}

private struct LookupStore: LyricsPluginStore {
    let providers: [FakeProvider]

    func inspect(id: String) async -> LyricsPluginInspection {
        guard let provider = providers.first(where: { $0.id == id }) else {
            return LyricsPluginInspection(plugin: LyricsPlugin(id: id, name: id, bundled: false, status: .missing,
                                                               error: "plugin files are missing"))
        }
        return LyricsPluginInspection(plugin: LyricsPlugin(id: id, name: id, bundled: false,
                                                           formats: provider.format.map { [$0] } ?? LyricsFormat.allCases,
                                                           status: .ready),
                                      provider: provider)
    }
    func install(archive: URL) async throws -> String { throw LyricsPluginError("unsupported") }
    func remove(id: String) async throws {}
}

// Desktop local_test.go, subfolder_test.go and lyrics_service_test.go resolution cases.
final class LyricsPlaybackTests: XCTestCase {
    func testNewLuaFormatsRenderPersistAndExportWithTheirDeclaredFormat() async throws {
        let samples: [(LyricsFormat, String)] = [
            (.spl, "[00:01.00]<00:01.00>Hi <00:01.50>there<00:02.00>"),
            (.yrc, "[1000,1000](1000,500,0)Hi (1500,500,0)there"),
            (.qrc, "[1000,1000]Hi (1000,500)there(1500,500)"),
            (.lyl, "[1000,2000]Hi there"),
            (.lys, "[4]Hi (1000,500)there(1500,500)"),
            (.lqe, "[lyrics: format@Lyricify Syllable]\n[4]Hi (1000,500)there(1500,500)\n[translation: format@LRC]\n[00:01.000]Xin chào")
        ]
        let rows = samples.map { format, content in
            #"{title="Song",artist="Artist",duration_seconds=2,format="\#(format.rawValue)",content=[=[\#(content)]=]}"#
        }.joined(separator: ",")
        let lua = try await plugin("local function results() return {\(rows)} end; return {fetch=results,search=results}",
                                   formats: samples.map { $0.0.rawValue })
        let fetched = try await lua.fetch(LyricsTrackQuery())
        let searched = try await lua.search(title: "Song", artist: "Artist", duration: 2, isrc: "")
        XCTAssertEqual(fetched.map(\.format), samples.map { $0.0 })
        XCTAssertEqual(searched, fetched)

        let root = try temporaryDirectory()
        let files = NativeLibraryFiles()
        let library = try await files.select(root)
        let audio = root.appendingPathComponent("Song.flac")
        try Data([1]).write(to: audio)
        let track = Track(id: "song", path: audio.path, title: "Song")
        let database = root.appendingPathComponent("library.sqlite")
        let store = SQLiteStore()
        try await store.open(url: database)
        try insert(track, into: try SQLiteConnection(url: database))
        let subject = service(store, provider: FakeProvider("test", nil))

        for result in fetched {
            guard case .rendered(let lines) = try await subject.preview(result, rendered: true),
                  let line = lines.first else { return XCTFail("Expected a rendered \(result.format) preview") }
            XCTAssertEqual(line.words.map(\.word).joined(), "Hi there")
            let saved = try await subject.save(result, trackID: track.id)
            let cached = try await store.lyrics(for: track.id)
            XCTAssertEqual(cached.provider, saved)
            XCTAssertEqual(saved.format, result.format)
            guard case .timed(let timeline) = try await subject.playbackContent(XCTUnwrap(cached.provider)) else {
                return XCTFail("Expected timed \(result.format) playback")
            }
            XCTAssertEqual(timeline.hasWordTiming, result.format != .lyl)
            try await subject.export(result, track: track, libraryFolder: library)
            let export = root.appendingPathComponent("Song").appendingPathExtension(result.format.sidecarExtension)
            XCTAssertEqual(try String(contentsOf: export, encoding: .utf8), result.content)
        }
        let synced = try await subject.storedLyric(track, libraryFolder: library,
                                                   settings: LocalLyricsSettings(preferLocal: false),
                                                   formats: LyricsPluginPreferences.defaultFormats)
        XCTAssertEqual(synced?.source, "local-spl")
        XCTAssertEqual(synced.flatMap { LyricsService.mobileSyncFormat($0) }, .lrc)
        XCTAssertEqual(synced.flatMap { LyricsService.mobileSyncFormat($0, supportsExtendedLyrics: true) }, .spl)
        let extended = try await subject.storedLyric(track, libraryFolder: library,
                                                     settings: LocalLyricsSettings(preferLocal: false),
                                                     formats: LyricsPluginPreferences.defaultFormats,
                                                     supportsExtendedLyrics: true)
        XCTAssertEqual(extended?.format, .lqe)
        await store.close()
    }

    func testPlaybackContentTrimsLineEdgesAndKeepsWordSpacingAndTiming() async throws {
        let subject = service(SQLiteStore(), provider: FakeProvider("test", .ttml))
        let text = "[00:01.00] Hình như anh đang say\n[00:01.00] Vietnamese lyric\n"
            + "[00:03.00] <00:03.10>  Nếu <00:04.00>muốn khóc  <00:05.00> <00:06.00>"
        guard case .timed(let timeline) = try await subject.playbackContent(Lyric(content: text, source: "test", format: .lrc)) else {
            return XCTFail("Expected timed lyrics")
        }
        XCTAssertFalse(timeline.hasWordTiming)
        XCTAssertEqual(timeline.groups[0].lines[0].words.map(\.word), ["Hình như anh đang say"])
        XCTAssertEqual(timeline.groups[0].lines[0].translatedLyric, "Vietnamese lyric")
        XCTAssertEqual(timeline.groups[1].lines[0].words, [
            LyricWord(startTime: 3_100, endTime: 4_000, word: "Nếu "),
            LyricWord(startTime: 4_000, endTime: 5_000, word: "muốn khóc")
        ])
        XCTAssertEqual(timeline.groups[1].seekTime, 3_000)
    }

    func testPlaybackContentUsesStoredFormatAndDetectsEmbeddedLyrics() async throws {
        let subject = service(SQLiteStore(), provider: FakeProvider("test", .ttml))
        let text = "[00:01.00]Hello\n[00:01.00]Xin chào\n"
        guard case .plain(let plain) = try await subject.playbackContent(Lyric(content: text, source: "test", format: .plainText)),
              case .timed(let lrc) = try await subject.playbackContent(Lyric(content: text, source: "embedded")) else {
            return XCTFail("Expected explicit plain text and detected LRC")
        }
        XCTAssertEqual(plain, text)
        XCTAssertEqual(lrc.groups[0].lines[0].translatedLyric, "Xin chào")

        let xml = """
        <?xml version="1.0"?>
        <!-- embedded -->
        <tt xmlns="http://www.w3.org/ns/ttml" xmlns:itunes="http://music.apple.com/lyric-ttml-internal">
          <body><div><p itunes:key="L1" begin="1s" end="3s">
            <span begin="1s" end="2s">Hi</span> <span begin="2s" end="3s">there</span>
          </p></div></body>
        </tt>
        """
        guard case .timed(let ttml) = try await subject.playbackContent(Lyric(content: xml, source: "embedded")),
              case .plain(let fallback) = try await subject.playbackContent(Lyric(content: "Plain\nLyrics", source: "embedded")) else {
            return XCTFail("Expected detected TTML and plain text fallback")
        }
        XCTAssertTrue(ttml.hasWordTiming)
        XCTAssertEqual(ttml.groups[0].lines[0].words.map(\.word).joined(), "Hi there")
        XCTAssertEqual(fallback, "Plain\nLyrics")

        let lineTTML = xml.replacingOccurrences(
            of: #"<span begin="1s" end="2s">Hi</span> <span begin="2s" end="3s">there</span>"#,
            with: "Hi there")
        guard case .timed(let lineTimeline) = try await subject.playbackContent(Lyric(content: lineTTML, source: "embedded")) else {
            return XCTFail("Expected line-timed TTML")
        }
        XCTAssertFalse(lineTimeline.hasWordTiming)
    }

    func testPlaybackContentDetectsHeaderlessEmbeddedLyricifyLines() async throws {
        let subject = service(SQLiteStore(), provider: FakeProvider("test", .ttml))
        let text = "[1000,2000]Hello\n[3000,4000]World"
        guard case .timed(let timeline) = try await subject.playbackContent(Lyric(content: text, source: "embedded")) else {
            return XCTFail("Expected timed Lyricify Lines from metadata")
        }
        XCTAssertFalse(timeline.hasWordTiming)
        XCTAssertEqual(timeline.groups.flatMap(\.lines).flatMap(\.words), [
            LyricWord(startTime: 1_000, endTime: 2_000, word: "Hello"),
            LyricWord(startTime: 3_000, endTime: 4_000, word: "World")
        ])
        XCTAssertTrue(timeline.frame(at: 2_000).playing.isEmpty)
        XCTAssertEqual(timeline.frame(at: 3_000).playing, [1])

        let invalid = "[2000,1000]Invalid"
        guard case .plain(let plain) = try await subject.playbackContent(Lyric(content: invalid, source: "embedded")) else {
            return XCTFail("Expected plain fallback for an invalid time range")
        }
        XCTAssertEqual(plain, invalid)
    }

    func testPlaybackContentDetectsEmbeddedWordTimedFormats() async throws {
        let subject = service(SQLiteStore(), provider: FakeProvider("test", .ttml))
        let cases = [
            "[0,20]\n[1000,1000](1000,500,0)Hello (1500,500,0)world",
            "[1000,1000]Hello (1000,500)world(1500,500)",
            "[5]Hello (1000,500)world(1500,500)",
            "[lyrics: format@Lyricify Syllable]\n[5]Hello (1000,500)world(1500,500)\n[translation: format@LRC]\n[00:01.000]Bonjour",
            "[00:01.000]<00:01.000>Hello <00:01.500>world<00:02.000>"
        ]
        for (index, content) in cases.enumerated() {
            guard case .timed(let timeline) = try await subject.playbackContent(Lyric(content: content, source: "embedded")) else {
                return XCTFail("Expected word timing for \(content)")
            }
            XCTAssertTrue(timeline.hasWordTiming)
            XCTAssertEqual(timeline.groups.first?.lines.first?.words, [
                LyricWord(startTime: 1_000, endTime: 1_500, word: "Hello "),
                LyricWord(startTime: 1_500, endTime: 2_000, word: "world")
            ])
            if index == 3 { XCTAssertEqual(timeline.groups.first?.lines.first?.translatedLyric, "Bonjour") }
        }
    }

    func testPlaybackContentRejectsMalformedOrUntimedExplicitLyrics() async {
        let reports = Mutex<[String]>([])
        let subject = service(SQLiteStore(), provider: FakeProvider("test", .ttml)) { message, detail in
            reports.withLock { $0.append("\(message) \(detail)") }
        }
        for lyric in [Lyric(content: "<tt><body></tt>", source: "test", format: .ttml),
                      Lyric(content: "No timestamps", source: "test", format: .lrc),
                      Lyric(content: "<tt xmlns:itunes=\"http://music.apple.com/lyric-ttml-internal\"><body><p itunes:key=\"L1\">No timing</p></body></tt>",
                            source: "embedded")] {
            do {
                _ = try await subject.playbackContent(lyric)
                XCTFail("Invalid timed lyrics must fail")
            } catch {
                XCTAssertFalse(error is CancellationError)
            }
        }
        let errors = reports.withLock { $0 }
        XCTAssertEqual(errors.count, 3)
        XCTAssertTrue(errors.first?.contains("context=playback format=TTML TTMLParser: XML parsing error") == true)
    }

    func testPlaybackContentCancelsInFlightPreparationWhenTrackChanges() async throws {
        let started = expectation(description: "Old track is parsing")
        let finish = DispatchSemaphore(value: 0)
        defer { finish.signal() }
        let parser = DelayedTrackLyricsParser(onOldTrack: {
            started.fulfill()
            _ = finish.wait(timeout: .now() + 5)
        })
        let subject = service(SQLiteStore(), provider: FakeProvider("test", .lrc), parser: parser)
        let oldTrack = Task {
            return try await subject.playbackContent(Lyric(content: "[00:01]Old track", source: "test", format: .lrc))
        }
        await fulfillment(of: [started], timeout: 5)
        oldTrack.cancel()
        let newTrack = Lyric(content: "[00:02]New track", source: "test", format: .lrc)
        guard case .timed(let timeline) = try await subject.playbackContent(newTrack) else {
            return XCTFail("Expected new track lyrics")
        }
        finish.signal()
        XCTAssertEqual(timeline.groups.first?.lines.first?.words.first?.word, "New track")
        do {
            _ = try await oldTrack.value
            XCTFail("Cancelled preparation must not return a result")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
    }

    func testFindLyricsPreviewKeepsRawTextAndRendersTTML() async throws {
        let subject = service(SQLiteStore(), provider: FakeProvider("test", .ttml))
        let original = """
        <tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata" xmlns:itunes="http://music.apple.com/lyric-ttml-internal"><body><div><p itunes:key="L1" begin="1s" end="3s"><span begin="1s" end="2s">Hello</span> <span begin="2s" end="3s">world</span><span ttm:role="x-translation">Xin chào</span><span ttm:role="x-roman">Konnichiwa</span></p></div></body></tt>
        """
        var result = LyricsSearchResult(format: .ttml, provider: "test", content: original, source: "test")
        guard case .raw(let formatted) = try await subject.preview(result, rendered: false),
              case .rendered(let lines) = try await subject.preview(result, rendered: true) else {
            return XCTFail("Expected formatted source and rendered TTML")
        }
        XCTAssertTrue(formatted.contains("\n  <body>"))
        XCTAssertTrue(formatted.contains("</span> <span"))
        XCTAssertEqual(lines.first?.words.map(\.word).joined(), "Hello world")
        XCTAssertEqual(lines.first?.translatedLyric, "Xin chào")
        XCTAssertEqual(lines.first?.displayRomanization, "Konnichiwa")

        result.format = .plainText
        let plain = try await subject.preview(result, rendered: true)
        XCTAssertEqual(plain, .raw(original))

        result.format = .lrc
        result.content = "[00:01.00]Hello\r\n[00:01.00]Xin chào\r\n"
        let lrc = try await subject.preview(result, rendered: false)
        XCTAssertEqual(lrc, .raw(result.content))
        guard case .rendered(let lrcLines) = try await subject.preview(result, rendered: true) else {
            return XCTFail("Expected rendered LRC")
        }
        XCTAssertEqual(lrcLines.first?.translatedLyric, "Xin chào")
    }

    func testFindLyricsPreviewIncludesWordTimedRomanization() async throws {
        let subject = service(SQLiteStore(), provider: FakeProvider("test", .ttml))
        let content = """
        <tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata"
            xmlns:itunes="http://music.apple.com/lyric-ttml-internal">
          <head><metadata><iTunesMetadata>
            <transliterations><transliteration xml:lang="ja-Latn">
              <text for="L1"><span begin="1s" end="2s">Konnichiwa</span> <span begin="2s" end="3s">sekai</span></text>
            </transliteration></transliterations>
          </iTunesMetadata></metadata></head>
          <body><div>
            <p itunes:key="L1" begin="1s" end="3s">こんにちは世界<span ttm:role="x-translation">Hello world</span></p>
          </div></body>
        </tt>
        """
        let result = LyricsSearchResult(format: .ttml, provider: "test", content: content, source: "test")
        guard case .rendered(let lines) = try await subject.preview(result, rendered: true) else {
            return XCTFail("Expected rendered TTML")
        }
        let line = try XCTUnwrap(lines.first)
        XCTAssertEqual(line.translatedLyric, "Hello world")
        XCTAssertEqual(line.romanLyric, "")
        XCTAssertEqual(line.displayRomanization, "Konnichiwa sekai")
    }

    func testFindLyricsPreviewRejectsMalformedAndUntimedLyrics() async {
        let reports = Mutex<[String]>([])
        let subject = service(SQLiteStore(), provider: FakeProvider("test", .ttml)) { message, _ in
            reports.withLock { $0.append(message) }
        }
        let malformed = LyricsSearchResult(format: .ttml, provider: "test", content: "<tt><body></tt>", source: "test")
        let untimed = LyricsSearchResult(format: .lrc, provider: "test", content: "No timestamps", source: "test")
        for (result, rendered) in [(malformed, false), (malformed, true), (untimed, true)] {
            do {
                _ = try await subject.preview(result, rendered: rendered)
                XCTFail("Invalid lyrics must fail preview preparation")
            } catch {
                XCTAssertFalse(error is CancellationError)
            }
        }
        XCTAssertEqual(reports.withLock { $0 }, [
            "lyrics parse failed context=preview format=TTML rendered=false",
            "lyrics parse failed context=preview format=TTML rendered=true",
            "lyrics parse failed context=preview format=LRC rendered=true",
        ])
    }

    func testLyricsExportWritesSelectedFormatBesideTrackWithoutOverwriting() async throws {
        let root = try temporaryDirectory()
        let audio = root.appendingPathComponent("01. My Song.flac")
        let audioData = Data("audio fixture".utf8)
        try audioData.write(to: audio)
        let files = NativeLibraryFiles()
        let folder = try await files.select(root)
        let sidecars = FileLocalLyricsStore(files: files)
        let formats: [(LyricsFormat, String)] = [(.plainText, "txt"), (.lrc, "lrc"), (.ttml, "ttml")]
        for (format, suffix) in formats {
            let content = " Lời bài hát\r\n"
            let result = LyricsSearchResult(format: format, provider: "test", content: content, source: "manual")
            let destination = root.appendingPathComponent("01. My Song.\(suffix)")
            try await sidecars.writeSidecar(result, path: audio.path, libraryFolder: folder)
            XCTAssertEqual(try Data(contentsOf: destination), Data(content.utf8))

            let replacement = LyricsSearchResult(format: format, provider: "test", content: "replacement", source: "manual")
            do {
                try await sidecars.writeSidecar(replacement, path: audio.path, libraryFolder: folder)
                XCTFail("Export must preserve an existing file")
            } catch {
                XCTAssertEqual(try Data(contentsOf: destination), Data(content.utf8))
            }
        }
        XCTAssertEqual(try Data(contentsOf: audio), audioData)
    }

    func testLyricsExportRejectsUnavailableFolderAndCancellation() async throws {
        let root = try temporaryDirectory()
        let audio = root.appendingPathComponent("Song.flac")
        try Data().write(to: audio)
        let files = NativeLibraryFiles()
        let folder = try await files.select(root)
        let sidecars = FileLocalLyricsStore(files: files)
        let result = LyricsSearchResult(format: .lrc, provider: "test", content: "[00:02]manual", source: "manual")
        let broken = AccessibleFolder(id: folder.id, path: folder.path, bookmark: Data())
        do {
            try await sidecars.writeSidecar(result, path: audio.path, libraryFolder: broken)
            XCTFail("Export requires an accessible library folder")
        } catch {
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Song.lrc").path))
        }

        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await sidecars.writeSidecar(result, path: audio.path, libraryFolder: folder)
        }
        do {
            try await cancelled.value
            XCTFail("Cancelled export must throw")
        } catch is CancellationError {
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Song.lrc").path))
        }
    }

    func testSidecarPriorityRawContentAndInvalidFolderFallback() async throws {
        let root = try temporaryDirectory()
        let trackDirectory = try directory("Album", inside: root)
        let subfolder = try directory("Lyrics", inside: trackDirectory)
        let dedicated = try directory("Dedicated", inside: root)
        let files = NativeLibraryFiles()
        let library = try await files.select(trackDirectory)
        let folder = try await files.select(dedicated)
        let reader = FileLocalLyricsStore(files: files)
        let path = trackDirectory.appendingPathComponent("Song.flac").path
        var settings = LocalLyricsSettings(subfolderEnabled: true, folderEnabled: true, folder: folder)
        let raw = " [00:03.50]<00:03.50>line\r\n\n"
        try Data(raw.utf8).write(to: dedicated.appendingPathComponent("Song.lrc"))
        try Data("subfolder".utf8).write(to: subfolder.appendingPathComponent("Song.txt"))
        let sibling = trackDirectory.appendingPathComponent("Song.txt")
        try Data("sibling".utf8).write(to: sibling)
        try Data("   ".utf8).write(to: trackDirectory.appendingPathComponent("Song.lrc"))

        var lyric = try await reader.read(path: path, libraryFolder: library, settings: settings,
                                          formats: LyricsPluginPreferences.defaultFormats)
        XCTAssertEqual(lyric?.content, "sibling")
        try FileManager.default.removeItem(at: sibling)
        lyric = try await reader.read(path: path, libraryFolder: library, settings: settings,
                                          formats: LyricsPluginPreferences.defaultFormats)
        XCTAssertEqual(lyric?.content, "subfolder")
        settings.subfolderName = "../Dedicated"
        lyric = try await reader.read(path: path, libraryFolder: library, settings: settings,
                                          formats: LyricsPluginPreferences.defaultFormats)
        XCTAssertEqual(lyric?.content, raw)
        let broken = AccessibleFolder(id: "bad", path: trackDirectory.path, bookmark: Data())
        lyric = try await reader.read(path: path, libraryFolder: broken, settings: settings,
                                          formats: LyricsPluginPreferences.defaultFormats)
        XCTAssertEqual(lyric?.content, raw)
        try FileManager.default.removeItem(at: dedicated)
        lyric = try await reader.read(path: path, libraryFolder: broken, settings: settings,
                                          formats: LyricsPluginPreferences.defaultFormats)
        XCTAssertNil(lyric)
    }

    func testTTMLSidecarWinsOverLrcAndTextWithTTMLFormat() async throws {
        let root = try temporaryDirectory()
        let files = NativeLibraryFiles()
        let library = try await files.select(root)
        let reader = FileLocalLyricsStore(files: files)
        let path = root.appendingPathComponent("Song.flac").path
        let settings = LocalLyricsSettings()
        let ttml = root.appendingPathComponent("Song.ttml")
        let content = "\u{FEFF}<tt xmlns=\"http://www.w3.org/ns/ttml\"><body><div><p begin=\"1s\" end=\"2s\">line</p></div></body></tt>"
        try Data(content.utf8).write(to: ttml)
        try Data("[00:01]lrc".utf8).write(to: root.appendingPathComponent("Song.lrc"))
        try Data("text".utf8).write(to: root.appendingPathComponent("Song.txt"))

        var lyric = try await reader.read(path: path, libraryFolder: library, settings: settings,
                                          formats: LyricsPluginPreferences.defaultFormats)
        XCTAssertEqual(lyric?.content, String(content.dropFirst()))
        XCTAssertEqual(lyric?.format, .ttml)
        XCTAssertEqual(lyric?.source, "local-ttml")

        try Data(" \n".utf8).write(to: ttml)
        lyric = try await reader.read(path: path, libraryFolder: library, settings: settings,
                                          formats: LyricsPluginPreferences.defaultFormats)
        XCTAssertEqual(lyric?.format, .lrc)
        XCTAssertEqual(lyric?.source, "local-lrc")
    }

    func testSPLSidecarOutranksLRCAndEnablesWordTiming() async throws {
        let root = try temporaryDirectory()
        let files = NativeLibraryFiles()
        let library = try await files.select(root)
        let reader = FileLocalLyricsStore(files: files)
        let path = root.appendingPathComponent("Song.flac").path
        let lrc = root.appendingPathComponent("Song.lrc")
        let spl = root.appendingPathComponent("Song.spl")
        try Data("[00:01]Existing LRC".utf8).write(to: lrc)
        try Data("Plain text".utf8).write(to: root.appendingPathComponent("Song.txt"))
        try Data("""
        [ti:Song]
        // SPL can mix square and angle timestamps.
        [00:01.00]One [00:02.00]two <00:03.00>three[00:04.00]
        [00:01.00]Một hai ba
        """.utf8).write(to: spl)

        let settings = LocalLyricsSettings()
        let formats = LyricsPluginPreferences.defaultFormats
        let resolved = try await reader.read(path: path, libraryFolder: library, settings: settings, formats: formats)
        let lyric = try XCTUnwrap(resolved)
        XCTAssertEqual(lyric.source, "local-spl")
        XCTAssertEqual(lyric.format, .spl)
        XCTAssertEqual(LyricsService.mobileSyncFormat(lyric), .lrc)
        let subject = service(SQLiteStore(), provider: FakeProvider("test", .ttml))
        guard case .timed(let timeline) = try await subject.playbackContent(lyric) else {
            return XCTFail("Expected timed SPL lyrics")
        }
        XCTAssertTrue(timeline.hasWordTiming)
        let line = try XCTUnwrap(timeline.groups.first?.lines.first)
        XCTAssertEqual(line.words, [
            LyricWord(startTime: 1_000, endTime: 2_000, word: "One "),
            LyricWord(startTime: 2_000, endTime: 3_000, word: "two "),
            LyricWord(startTime: 3_000, endTime: 4_000, word: "three")
        ])
        XCTAssertEqual(line.translatedLyric, "Một hai ba")

        try Data("[00:01]Line timed".utf8).write(to: spl)
        let lineOnly = try await reader.read(path: path, libraryFolder: library, settings: settings, formats: formats)
        guard case .timed(let lineTimeline) = try await subject.playbackContent(XCTUnwrap(lineOnly)) else {
            return XCTFail("Expected line-timed SPL lyrics")
        }
        XCTAssertFalse(lineTimeline.hasWordTiming)
    }

    func testMacSidecarPriorityAndMobileSyncUsesCompatibleSidecar() async throws {
        let root = try temporaryDirectory()
        let files = NativeLibraryFiles()
        let library = try await files.select(root)
        let track = Track(id: "song", path: root.appendingPathComponent("Song.flac").path, title: "Song")
        let database = root.appendingPathComponent("library.sqlite")
        let store = SQLiteStore()
        try await store.open(url: database)
        try insert(track, into: try SQLiteConnection(url: database))
        let subject = service(store, provider: FakeProvider("test", .ttml))
        let spl = root.appendingPathComponent("Song.spl")
        let yrc = root.appendingPathComponent("Song.yrc")
        let qrc = root.appendingPathComponent("Song.qrc")
        let lyl = root.appendingPathComponent("Song.lyl")
        let lqe = root.appendingPathComponent("Song.lqe")
        let lys = root.appendingPathComponent("Song.lys")
        try Data("[00:01]SPL".utf8).write(to: spl)
        try Data("[1000,1000](1000,500,0)Hello (1500,500,0)world".utf8)
            .write(to: yrc)
        try Data("[1000,1000]Hello (1000,500)world(1500,500)".utf8).write(to: qrc)
        try Data("[type:LyricifyLines]\n[1000,2000]Hello world".utf8).write(to: lyl)
        try Data("[5]Hello (1000,500)world(1500,500)".utf8).write(to: lys)
        try Data("""
        [Lyricify Quick Export]
        [lyrics: format@Lyricify Syllable]
        [5]Hello (1000,500)world(1500,500)
        [translation: format@LRC]
        [00:01.000]Xin chào
        [pronunciation: format@LRC, language@romaji]
        [00:01.000]Herro
        """.utf8).write(to: lqe)
        try Data("Plain text".utf8).write(to: root.appendingPathComponent("Song.txt"))

        let synced = try await subject.storedLyric(track, libraryFolder: library, settings: LocalLyricsSettings(),
                                                   formats: LyricsPluginPreferences.defaultFormats)
        XCTAssertEqual(synced?.source, "local-spl")

        let quickExport = try await subject.resolve(track, libraryFolder: library)
        let quickExportLyric = try XCTUnwrap(quickExport)
        XCTAssertEqual(quickExportLyric.source, "local-lqe")
        guard case .timed(let quickExportTimeline) = try await subject.playbackContent(quickExportLyric) else {
            return XCTFail("Expected timed Lyricify Quick Export")
        }
        XCTAssertTrue(quickExportTimeline.hasWordTiming)
        let tracks = try LyricsAuxiliaryTracks(timeline: quickExportTimeline)
        let choices = LyricsAuxiliaryChoices(romanization: .untagged(1), translation: .untagged(1))
        XCTAssertEqual(tracks.lines.first?.first?.translation(for: choices), "Xin chào")
        XCTAssertEqual(tracks.lines.first?.first?.romanization(for: choices)?.text, "Herro")
        try FileManager.default.removeItem(at: lqe)

        let syllable = try await subject.resolve(track, libraryFolder: library)
        let syllableLyric = try XCTUnwrap(syllable)
        XCTAssertEqual(syllableLyric.source, "local-lys")
        guard case .timed(let syllableTimeline) = try await subject.playbackContent(syllableLyric) else {
            return XCTFail("Expected timed Lyricify Syllable")
        }
        XCTAssertTrue(syllableTimeline.hasWordTiming)
        XCTAssertEqual(syllableTimeline.groups.first?.lines.first?.isDuet, true)

        try FileManager.default.removeItem(at: lys)

        for (source, file) in [("local-yrc", yrc), ("local-qrc", qrc)] {
            let resolved = try await subject.resolve(track, libraryFolder: library)
            let lyric = try XCTUnwrap(resolved)
            XCTAssertEqual(lyric.source, source)
            guard case .timed(let timeline) = try await subject.playbackContent(lyric) else {
                return XCTFail("Expected timed lyrics for \(source)")
            }
            XCTAssertTrue(timeline.hasWordTiming)
            XCTAssertEqual(timeline.groups.first?.lines.first?.words, [
                LyricWord(startTime: 1_000, endTime: 1_500, word: "Hello "),
                LyricWord(startTime: 1_500, endTime: 2_000, word: "world")
            ])
            try FileManager.default.removeItem(at: file)
        }

        let existing = try await subject.resolve(track, libraryFolder: library)
        XCTAssertEqual(existing?.source, "local-spl")
        try FileManager.default.removeItem(at: spl)

        let resolved = try await subject.resolve(track, libraryFolder: library)
        let lyric = try XCTUnwrap(resolved)
        XCTAssertEqual(lyric.source, "local-lyl")
        guard case .timed(let timeline) = try await subject.playbackContent(lyric) else {
            return XCTFail("Expected timed Lyricify Lines")
        }
        XCTAssertFalse(timeline.hasWordTiming)
        XCTAssertEqual(timeline.groups.first?.lines.first?.words, [
            LyricWord(startTime: 1_000, endTime: 2_000, word: "Hello world")
        ])
        XCTAssertEqual(timeline.frame(at: 1_999).playing, [0])
        XCTAssertTrue(timeline.frame(at: 2_000).playing.isEmpty)
        try FileManager.default.removeItem(at: lyl)

        await store.close()
    }

    func testLocalSidecarsFollowSavedFormatOrderWithinEachLocation() async throws {
        let root = try temporaryDirectory()
        let dedicated = try directory("Dedicated", inside: root)
        let database = root.appendingPathComponent("library.sqlite")
        let track = Track(id: "song", path: root.appendingPathComponent("Song.flac").path, title: "Song")
        let store = SQLiteStore()
        try await store.open(url: database)
        try insert(track, into: try SQLiteConnection(url: database))
        let files = NativeLibraryFiles()
        let library = try await files.select(root)
        let folder = try await files.select(dedicated)
        try Data("<tt xmlns=\"http://www.w3.org/ns/ttml\"><body><p begin=\"1s\" end=\"2s\">ttml</p></body></tt>".utf8)
            .write(to: root.appendingPathComponent("Song.ttml"))
        try Data("[00:01]lrc".utf8).write(to: root.appendingPathComponent("Song.lrc"))
        try Data("dedicated".utf8).write(to: dedicated.appendingPathComponent("Song.txt"))

        let counter = ActiveCounter()
        let provider = FakeProvider("test", .ttml, counter: counter)
        func lyrics(_ preferences: @escaping @Sendable () async throws -> LyricsPluginPreferences,
                    report: (@Sendable (String, String) -> Void)? = nil) -> LyricsService {
            LyricsService(repository: store, localFiles: FileLocalLyricsStore(files: files), files: files,
                          providers: LyricsProviderLookup(store: LookupStore(providers: [provider]), preferences: preferences),
                          parser: NativeLyricsContentParser(), report: report)
        }
        let reorderedLines: [LyricsFormat] = [.lyl, .lrc, .ttml, .lqe, .lys, .yrc, .qrc, .spl, .plainText]
        let preferences = MemorySettings(LyricsPluginPreferences(providers: [.init(id: provider.id, enabled: true)],
                                                                  formats: reorderedLines))
        let ordered = lyrics(preferences.lyricsPluginPreferences)
        let resolved = try await ordered.resolve(track, libraryFolder: library)
        XCTAssertEqual(resolved?.source, "local-lrc")
        let formats = await ordered.localFormatOrder()
        XCTAssertEqual(formats, reorderedLines)
        let synced = try await ordered.storedLyric(track, libraryFolder: library, settings: LocalLyricsSettings(),
                                                   formats: formats)
        XCTAssertEqual(synced?.source, "local-lrc")
        XCTAssertEqual(counter.max, 0)

        // A partial order is completed, and the sibling location still beats the dedicated folder.
        let reader = FileLocalLyricsStore(files: files)
        let settings = LocalLyricsSettings(folderEnabled: true, folder: folder)
        let textFirst = try await reader.read(path: track.path, libraryFolder: library, settings: settings,
                                              formats: [.plainText])
        XCTAssertEqual(textFirst?.source, "local-ttml")

        let reports = Mutex<[String]>([])
        let broken = lyrics({ throw LyricsPluginError("corrupt settings") },
                            report: { message, _ in reports.withLock { $0.append(message) } })
        let fallback = try await broken.resolve(track, libraryFolder: library)
        XCTAssertEqual(fallback?.source, "local-ttml")
        XCTAssertEqual(reports.withLock { $0 }, ["lyrics settings load failed operation=local"])

        try Data("[1000,2000]lyl".utf8).write(to: root.appendingPathComponent("Song.lyl"))
        let lineTimed = try await ordered.resolve(track, libraryFolder: library)
        XCTAssertEqual(lineTimed?.source, "local-lyl")
        let mobileLineTimed = try await ordered.storedLyric(track, libraryFolder: library, settings: settings,
                                                            formats: formats)
        XCTAssertEqual(mobileLineTimed?.source, "local-lrc")
        await store.close()
    }

    func testV8UpgradePreservesEmbeddedLyricsAndCachesProviderResults() async throws {
        let root = try temporaryDirectory()
        let database = root.appendingPathComponent("library.sqlite")
        let track = Track(id: "song", path: root.appendingPathComponent("Song.flac").path, title: "Song")
        do {
            let db = try SQLiteConnection(url: database)
            try SQLiteMigrations.apply(Array(SQLiteMigrations.current.prefix(8)), to: db)
            try insert(track, into: db)
            try db.run("""
                INSERT INTO lyrics (track_id,meta_content,created_at,updated_at)
                VALUES ('song','[00:01]embedded','now','now')
                """)
        }

        let store = SQLiteStore()
        try await store.open(url: database)
        let initial = try await store.localLyricsSettings()
        XCTAssertEqual(initial, LocalLyricsSettings())
        let counter = ActiveCounter()
        let service = service(store, provider: FakeProvider("test", .ttml, counter: counter))
        var resolved = try await service.resolve(track, libraryFolder: nil)
        XCTAssertEqual(resolved?.content, "[00:01]embedded")
        XCTAssertEqual(counter.max, 0)

        let folder = try await service.selectFolder(try directory("Dedicated", inside: root))
        _ = try await service.updateSettings { $0.preferLocal = false }
        let withoutFolder = try await service.updateSettings { $0.folderEnabled = true }
        XCTAssertTrue(withoutFolder.folderEnabled)
        XCTAssertNil(withoutFolder.folder)
        let saved = try await service.updateSettings { $0.folder = folder }
        XCTAssertFalse(saved.preferLocal)
        XCTAssertFalse(folder.bookmark.isEmpty)
        resolved = try await service.resolve(track, libraryFolder: nil)
        XCTAssertEqual(resolved?.format, .ttml)
        XCTAssertEqual(counter.max, 1)
        let cached = try await store.lyrics(for: track.id)
        XCTAssertEqual(cached.embedded?.content, "[00:01]embedded")
        XCTAssertEqual(cached.provider, resolved)

        await store.close()
        try await store.open(url: database)
        let reopened = try await store.localLyricsSettings()
        XCTAssertEqual(reopened, saved)
        let offline = self.service(store, provider: FakeProvider("test", nil, error: LyricsPluginError("offline")))
        resolved = try await offline.resolve(track, libraryFolder: nil)
        XCTAssertEqual(resolved, cached.provider)
        await store.close()
    }

    func testProviderCreditIsStoredInLyricsMeta() async throws {
        let root = try temporaryDirectory()
        let database = root.appendingPathComponent("library.sqlite")
        let track = Track(id: "song", path: root.appendingPathComponent("Song.flac").path, title: "Song")
        let store = SQLiteStore()
        try await store.open(url: database)
        let db = try SQLiteConnection(url: database)
        try insert(track, into: db)

        let credit = "Nguồn \"lyrics\"\n[provider](https://example.com)"
        let lyric = Lyric(content: "[00:01]line", source: "test", format: .lrc, credit: credit)
        try await store.saveLyrics(lyric, trackID: track.id)
        let row = try XCTUnwrap(db.rows("SELECT format,meta FROM lyrics").first)
        XCTAssertEqual(row["format"]?.string, LyricsFormat.lrc.rawValue)
        let meta = try JSONDecoder().decode([String: String].self, from: Data(row["meta"]!.string.utf8))
        XCTAssertEqual(meta, ["credit": credit])
        XCTAssertThrowsError(try db.run("UPDATE lyrics SET meta='[]'"))
        let stored = try await store.lyrics(for: track.id)
        XCTAssertEqual(stored.provider, lyric)

        let replacement = Lyric(content: "another line", source: "test", format: .plainText)
        try await store.saveLyrics(replacement, trackID: track.id)
        let updated = try await store.lyrics(for: track.id)
        XCTAssertEqual(updated.provider, replacement)
        XCTAssertEqual(try db.rows("SELECT meta FROM lyrics").first?["meta"]?.string, "{}")
        await store.close()
    }

    func testManualSelectionCancelsAutomaticFetchAndPublishesForCurrentTrack() async throws {
        let root = try temporaryDirectory()
        let database = root.appendingPathComponent("library.sqlite")
        let store = SQLiteStore()
        try await store.open(url: database)
        let first = Track(id: "one", path: root.appendingPathComponent("One.flac").path, title: "One")
        let second = Track(id: "two", path: root.appendingPathComponent("Two.flac").path, title: "Two")
        do {
            let db = try SQLiteConnection(url: database)
            try insert(first, into: db)
            try insert(second, into: db)
        }
        let folder = try await NativeLibraryFiles().select(root)
        try await store.addFolder(folder, replacing: [])
        let counter = ActiveCounter()
        let lyrics = service(store, provider: FakeProvider("test", .lrc, delay: .seconds(10), counter: counter))
        let playback = PlaybackService(repository: store, audio: SettingsAudio(), power: SettingsPower(),
                                       notifier: SettingsNotifier(), lyrics: lyrics)
        try await playback.start()
        try await playback.playTracks([first.id, second.id], start: first.id)
        for _ in 0..<100 {
            if counter.max > 0 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(counter.max, 1)
        let selected = LyricsSearchResult(format: .lrc, provider: "test", content: "[00:02]manual", source: "manual")
        try await playback.selectLyrics(selected, trackID: first.id)
        let sidecar = root.appendingPathComponent("One.lrc")
        XCTAssertFalse(FileManager.default.fileExists(atPath: sidecar.path))
        try Data().write(to: URL(fileURLWithPath: first.path))
        try await playback.exportLyrics(selected, track: first)
        XCTAssertEqual(try String(contentsOf: sidecar, encoding: .utf8), selected.content)
        var snapshot = await playback.snapshot()
        XCTAssertEqual(snapshot.lyrics, PlaybackLyrics(lyric: Lyric(selected)))

        try Data("local two".utf8).write(to: root.appendingPathComponent("Two.lrc"))
        try await playback.next()
        for _ in 0..<100 {
            snapshot = await playback.snapshot()
            if !snapshot.lyrics.loading { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(snapshot.current?.id, second.id)
        XCTAssertEqual(snapshot.lyrics.lyric?.content, "local two")
        let firstSaved = try await store.lyrics(for: first.id)
        XCTAssertEqual(firstSaved.provider, Lyric(selected))
        try await playback.shutdown()
        await store.close()
    }

    private func service(_ store: SQLiteStore, provider: FakeProvider,
                         parser: any LyricsContentParser = NativeLyricsContentParser(),
                         report: (@Sendable (String, String) -> Void)? = nil) -> LyricsService {
        let files = NativeLibraryFiles()
        let preferences = LyricsPluginPreferences(providers: [.init(id: provider.id, enabled: true)],
                                                  formats: LyricsPluginPreferences.defaultFormats)
        let settings = MemorySettings(preferences)
        let lookup = LyricsProviderLookup(store: LookupStore(providers: [provider]), preferences: settings.lyricsPluginPreferences)
        return LyricsService(repository: store, localFiles: FileLocalLyricsStore(files: files), files: files,
                             providers: lookup, parser: parser, report: report)
    }

    private func temporaryDirectory() throws -> URL {
        let root = try directory(UUID().uuidString, inside: FileManager.default.temporaryDirectory)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return root.resolvingSymlinksInPath()
    }

    private func directory(_ name: String, inside root: URL) throws -> URL {
        let directory = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func insert(_ track: Track, into db: SQLiteConnection) throws {
        try db.run("INSERT INTO tracks (id,path,title,sort_title,mtime,created_at,updated_at) VALUES (?,?,?,?,0,?,?)",
                   values: [.text(track.id), .text(track.path), .text(track.title), .text(track.title), .text("now"), .text("now")])
    }
}

private nonisolated struct DelayedTrackLyricsParser: LyricsContentParser {
    let onOldTrack: @Sendable () -> Void

    func parse(_ content: String, format: LyricsFormat) throws -> LyricParseResult {
        if content.hasSuffix("Old track") { onOldTrack() }
        return try NativeLyricsContentParser().parse(content, format: format)
    }

    func detectAdditionalFormat(_ content: String) throws -> LyricsFormat? {
        try NativeLyricsContentParser().detectAdditionalFormat(content)
    }

    func indentTTML(_ content: String) throws -> String {
        try NativeLyricsContentParser().indentTTML(content)
    }
}
