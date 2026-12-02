import Foundation
import SharedLogic
import Synchronization
import XCTest
@testable import Airmedy

/// Records plugin requests and answers them without the network.
private final class StubPluginHTTP: LyricsPluginHTTP {
    private let requests = Mutex<[URL]>([])
    private let respond: @Sendable (URL) -> PluginHTTPResponse

    init(_ respond: @escaping @Sendable (URL) -> PluginHTTPResponse) { self.respond = respond }

    var urls: [URL] { requests.withLock { $0 } }

    func request(_ method: PluginHTTPMethod, _ url: URL, body: Data?, headers: [String: String],
                 policy: LyricsPluginURLPolicy, control: LuaCallControl) throws -> PluginHTTPResponse {
        try policy.check(url)
        requests.withLock { $0.append(url) }
        return respond(url)
    }
}

final class LyricsPluginTests: XCTestCase {
    private var root: URL!
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "LyricsPluginTests-\(UUID().uuidString)")
        suiteName = "LyricsPluginTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        defaults.removePersistentDomain(forName: suiteName)
    }

    private func makeService(_ http: any LyricsPluginHTTP) -> (LyricsPluginService, IOSLyricsPluginStore) {
        let store = IOSLyricsPluginStore(root: root, http: http)
        let service = LyricsPluginService(store: store, settings: IOSLyricsPluginSettings(defaults: defaults),
                                          budgetMillis: 34_000, providerTimeoutMillis: 12_000)
        return (service, store)
    }

    private static let lrclibAnswer = """
    {"trackName":"Song","artistName":"Artist","duration":200,
     "syncedLyrics":"[00:01.00]Hello\\n[00:03.00]World","plainLyrics":"Hello &amp; World"}
    """

    // MARK: Bundled plugins through the Lua sandbox

    func testBundledPluginsValidateInTheSandbox() async throws {
        let (service, _) = makeService(StubPluginHTTP { _ in PluginHTTPResponse(status: 404, body: Data()) })
        let plugins = try await service.list()
        XCTAssertEqual(plugins.map(\.id), ["lrc-red", "lrclib"])
        for plugin in plugins {
            XCTAssertEqual(plugin.status, .ready, plugin.error ?? "")
            XCTAssertTrue(plugin.bundled)
            XCTAssertEqual(plugin.version, "1.0.0")
        }
        XCTAssertEqual(plugins.first { $0.id == "lrclib" }?.formats, [.plainText, .lrc])
    }

    func testFetchRunsLrclibAndPrefersSyncedLyrics() async throws {
        let http = StubPluginHTTP { url in
            url.host == "lrclib.net" && url.path == "/api/get"
                ? PluginHTTPResponse(status: 200, body: Data(Self.lrclibAnswer.utf8))
                : PluginHTTPResponse(status: 404, body: Data())
        }
        let (service, _) = makeService(http)
        let query = LyricsPluginQuery(title: "Song (feat. Guest)", artist: "Artist", album: "Album", isrc: "", durationSeconds: 200)

        let best = try await IosLyricsPlugins.shared.fetch(service: service, query: query)

        XCTAssertEqual(best?.format, .lrc)
        XCTAssertEqual(best?.provider, "lrclib")
        XCTAssertEqual(best?.source, "lrclib-synced")
        XCTAssertEqual(best?.content, "[00:01.00]Hello\n[00:03.00]World")
        let lrclib = http.urls.filter { $0.host == "lrclib.net" }.map(\.absoluteString)
        XCTAssertTrue(lrclib.first?.contains("track_name=song&artist_name=artist&duration=200&album_name=Album") == true,
                      "\(lrclib)")
    }

    func testSearchReturnsEveryVariantWithItsProviderName() async throws {
        let http = StubPluginHTTP { url in
            url.path == "/api/search"
                ? PluginHTTPResponse(status: 200, body: Data("[\(Self.lrclibAnswer)]".utf8))
                : PluginHTTPResponse(status: 404, body: Data())
        }
        let (service, _) = makeService(http)
        _ = try await service.updatePreferences(update: { preferences in
            LyricsPluginPreferences(providers: preferences.providers.map {
                LyricsProviderPreference(id: $0.id, enabled: $0.id == "lrclib")
            }, formats: preferences.formats)
        })

        let results = try await service.search(query: LyricsPluginQuery(title: "Song", artist: "Artist", album: "",
                                                                         isrc: "", durationSeconds: 0))

        XCTAssertEqual(results.map(\.format), [.lrc, .plainText])
        XCTAssertEqual(results.map(\.providerName), ["LRCLIB", "LRCLIB"])
        XCTAssertEqual(results.last?.content, "Hello & World")
    }

    // MARK: Installed plugins

    private static let customManifest = """
    {"api_version":1,"type":"lyrics_provider","id":"custom","name":"Custom","version":"2.0",
     "homepage":"https://example.com/custom","entry":"main.lua","allowed_hosts":["example.com"],"formats":["LRC"]}
    """

    private static let customScript = """
    local M = {}
    local function lookup(q)
        local status, body = host.request("GET", "https://example.com/l?t=" .. host.urlencode(q.title))
        if status ~= 200 then error("HTTP " .. status) end
        return {{ title = q.title, artist = q.artist, duration_seconds = 12.9, format = "LRC", content = body,
                  credit = "Example" }}
    end
    function M.fetch(q) return lookup(q) end
    function M.search(q) return lookup(q) end
    return M
    """

    func testInstallLookupAndRemoveACustomPlugin() async throws {
        let http = StubPluginHTTP { url in
            url.host == "example.com" ? PluginHTTPResponse(status: 200, body: Data("[00:01.00]Line\n[00:02.00]Next".utf8))
                : PluginHTTPResponse(status: 404, body: Data())
        }
        let (service, store) = makeService(http)
        let archive = ZipBuilder.stored([
            "custom/plugin.json": Data(Self.customManifest.utf8),
            "custom/main.lua": Data(Self.customScript.utf8),
            "__MACOSX/custom/._main.lua": Data("junk".utf8),
        ])

        let id = try await service.install(archive: archive.kotlinBytes)
        XCTAssertEqual(id, "custom")
        let preferences = try await service.preferences()
        XCTAssertEqual(preferences.providers.last, LyricsProviderPreference(id: "custom", enabled: true))
        let info = try await service.list().first { $0.id == "custom" }
        XCTAssertEqual(info?.status, .ready)
        XCTAssertEqual(info?.name, "Custom")
        XCTAssertEqual(info?.version, "2.0")
        XCTAssertEqual(info?.homepage, "https://example.com/custom")
        XCTAssertFalse(info?.bundled ?? true)

        let inspection = try await store.inspect(id: "custom")
        let lyrics = try await inspection.provider!.lookup(
            query: LyricsPluginQuery(title: "A B", artist: "Artist", album: "", isrc: "", durationSeconds: 0), fetch: true)
        XCTAssertEqual(lyrics.count, 1)
        XCTAssertEqual(lyrics.first?.durationSeconds, 12)
        XCTAssertEqual(lyrics.first?.credit, "Example")
        XCTAssertEqual(http.urls.last?.absoluteString, "https://example.com/l?t=A+B")

        do {
            _ = try await service.install(archive: archive.kotlinBytes)
            XCTFail("A second install must fail")
        } catch {}

        try await service.remove(id: "custom")
        let remaining = try await service.preferences().providers.map(\.id)
        XCTAssertEqual(remaining, ["lrc-red", "lrclib"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appending(path: "custom").path))
    }

    func testInstallRejectsUnsafeArchivesAndUndeclaredHosts() async throws {
        let (service, _) = makeService(StubPluginHTTP { _ in PluginHTTPResponse(status: 404, body: Data()) })
        let escaping = ZipBuilder.stored([
            "plugin.json": Data(Self.customManifest.utf8),
            "main.lua": Data(Self.customScript.utf8),
            "../evil.lua": Data("x".utf8),
        ])
        XCTAssertThrowsError(try LyricsPluginArchive.pluginFiles(in: escaping))
        let reserved = ZipBuilder.stored([
            "plugin.json": Data(Self.customManifest.replacingOccurrences(of: "\"custom\"", with: "\"lrclib\"").utf8),
            "main.lua": Data(Self.customScript.utf8),
        ])
        for archive in [escaping, reserved, Data("not a zip".utf8)] {
            do {
                _ = try await service.install(archive: archive.kotlinBytes)
                XCTFail("Install must fail")
            } catch {}
        }
        let ids = try await service.preferences().providers.map(\.id)
        XCTAssertEqual(ids, ["lrc-red", "lrclib"])

        let policy = LyricsPluginURLPolicy(allowedHosts: ["example.com"])
        XCTAssertNoThrow(try policy.check(URL(string: "http://example.com/a")!))
        for blocked in ["https://evil.com/", "https://user@example.com/", "https://example.com:8443/", "ftp://example.com/"] {
            XCTAssertThrowsError(try policy.check(URL(string: blocked)!), blocked)
        }
    }

    func testPluginTimesOutInsteadOfLoopingForever() async throws {
        let manifest = try LyricsPluginManifest.decode(Data(Self.customManifest.utf8))
        let provider = LuaLyricsPluginProvider(
            manifest: manifest, script: Data("local M = {} function M.fetch() while true do end end function M.search() return {} end return M".utf8),
            installationID: UUID().uuidString, http: StubPluginHTTP { _ in PluginHTTPResponse(status: 200, body: Data()) })
        let started = ContinuousClock.now
        do {
            _ = try await provider.lookup(query: LyricsPluginQuery(title: "x", artist: "", album: "", isrc: "", durationSeconds: 0),
                                          fetch: true)
            XCTFail("An endless script must time out")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("timed out"), error.localizedDescription)
        }
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(15))
    }

    // MARK: Host helpers and manifest

    func testHostTextHelpersMatchAndroid() throws {
        XCTAssertEqual(LyricsPluginText.queryEscape(Data("a b&c/é~".utf8)), "a+b%26c%2F%C3%A9~")
        XCTAssertEqual(LyricsPluginText.htmlUnescape("&amp;&#39;&#x41;&hellip;&unknown;&#0;"), "&'A…&unknown;\u{FFFD}")
        XCTAssertEqual(try LyricsPluginText.base64Decode(Data("aGVs\r\nbG8=".utf8)), Data("hello".utf8))
        XCTAssertThrowsError(try LyricsPluginText.base64Decode(Data("aGVsbG8".utf8)))
    }

    func testManifestRules() throws {
        XCTAssertEqual(try LyricsPluginManifest.decode(Data(Self.customManifest.utf8), directoryID: "custom").lyricsFormats, [.lrc])
        let invalid = [
            Self.customManifest.replacingOccurrences(of: "\"2.0\"", with: "2"),
            Self.customManifest.replacingOccurrences(of: "[\"LRC\"]", with: "[\"LRC\",\"LRC\"]"),
            Self.customManifest.replacingOccurrences(of: "[\"LRC\"]", with: "[\"MP3\"]"),
            Self.customManifest.replacingOccurrences(of: "[\"example.com\"]", with: "[\"Example.com\"]"),
            Self.customManifest.replacingOccurrences(of: "\"api_version\":1", with: "\"api_version\":2"),
        ]
        for manifest in invalid {
            XCTAssertThrowsError(try LyricsPluginManifest.decode(Data(manifest.utf8)), manifest)
        }
        XCTAssertThrowsError(try LyricsPluginManifest.decode(Data(Self.customManifest.utf8), directoryID: "other"))
        XCTAssertNil(LyricsPluginManifest.validHomepage("javascript:alert(1)"))
        XCTAssertNil(LyricsPluginManifest.validHomepage("https://user@example.com"))
    }

    // MARK: Settings

    func testSettingsActionsReorderAndToggle() {
        let preferences = LyricsPluginPreferences(
            providers: [LyricsProviderPreference(id: "lrc-red", enabled: true), LyricsProviderPreference(id: "lrclib", enabled: true)],
            formats: LyricsFormat.entries)
        let moved = LyricsPluginSettingsModel.applying(.moveProvider(id: "lrclib", to: 0), to: preferences)
        XCTAssertEqual(moved.providers.map(\.id), ["lrclib", "lrc-red"])
        let toggled = LyricsPluginSettingsModel.applying(.toggleProvider(id: "lrc-red", enabled: false), to: preferences)
        XCTAssertEqual(toggled.providers.first?.enabled, false)
        let formats = LyricsPluginSettingsModel.applying(.moveFormat(.plainText, to: 0), to: preferences)
        XCTAssertEqual(formats.formats.first, .plainText)
        XCTAssertEqual(LyricsPluginSettingsModel.applying(.moveProvider(id: "lrclib", to: 9), to: preferences), preferences)
        XCTAssertEqual(LyricsSettingsView.target(from: 0, destination: 2), 1)
        XCTAssertEqual(LyricsSettingsView.target(from: 2, destination: 0), 0)
    }

    func testFormatDragStaysWithinCardAndShiftsRowsInBothDirections() {
        let layout = FormatReorderLayout(heights: [44, 100, 60])

        let stationary = layout.placement(from: 1, translation: 29)
        XCTAssertEqual(stationary.destination, 1)
        XCTAssertEqual(stationary.offset(for: 2), 0)

        let down = layout.placement(from: 1, translation: 500)
        XCTAssertEqual(down.destination, 2)
        XCTAssertEqual(down.offset(for: 1), 60)
        XCTAssertEqual(down.offset(for: 2), -100)
        XCTAssertEqual(down.offset(for: 0), 0)

        let up = layout.placement(from: 1, translation: -500)
        XCTAssertEqual(up.destination, 0)
        XCTAssertEqual(up.offset(for: 1), -44)
        XCTAssertEqual(up.offset(for: 0), 100)
        XCTAssertEqual(up.offset(for: 2), 0)
    }

    @MainActor
    func testSettingsModelLoadsAndPersistsChanges() async throws {
        let (service, _) = makeService(StubPluginHTTP { _ in PluginHTTPResponse(status: 404, body: Data()) })
        let model = LyricsPluginSettingsModel(service: service)
        model.dispatch(.reload)
        try await waitUntilIdle(model)
        XCTAssertEqual(model.providers.keys.sorted(), ["lrc-red", "lrclib"])

        model.dispatch(.toggleProvider(id: "lrclib", enabled: false))
        try await waitUntilIdle(model)
        XCTAssertNil(model.failure)
        let saved = try LyricsPluginPreferences.companion.decode(json: defaults.string(forKey: IOSLyricsPluginSettings.key),
                                                                 legacyLrclib: nil)
        XCTAssertEqual(saved.providers.first { $0.id == "lrclib" }?.enabled, false)

        model.dispatch(.removeProvider(id: "lrclib"))
        XCTAssertFalse(model.busy, "Bundled providers cannot be removed")
    }

    @MainActor
    private func waitUntilIdle(_ model: LyricsPluginSettingsModel) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        repeat {
            try await Task.sleep(for: .milliseconds(20))
        } while model.busy && ContinuousClock.now < deadline
        XCTAssertFalse(model.busy)
    }
}

/// Builds stored (uncompressed) ZIP archives for plugin tests.
private enum ZipBuilder {
    static func stored(_ files: [String: Data]) -> Data {
        var body = Data()
        var directory = Data()
        for (name, data) in files.sorted(by: { $0.key < $1.key }) {
            let nameBytes = Data(name.utf8)
            let crc = LyricsPluginArchive.crc32(data)
            let offset = UInt32(body.count)
            let size = u32(UInt32(data.count))
            let nameLength = u16(UInt16(nameBytes.count))
            var local = u32(0x0403_4B50)
            for field in [u16(20), u16(0), u16(0), u16(0), u16(0), u32(crc), size, size, nameLength, u16(0)] {
                local.append(field)
            }
            body.append(local)
            body.append(nameBytes)
            body.append(data)
            var central = u32(0x0201_4B50)
            for field in [u16(20), u16(20), u16(0), u16(0), u16(0), u16(0), u32(crc), size, size, nameLength,
                          u16(0), u16(0), u16(0), u16(0), u32(0), u32(offset)] {
                central.append(field)
            }
            directory.append(central)
            directory.append(nameBytes)
        }
        var end = u32(0x0605_4B50)
        for field in [u16(0), u16(0), u16(UInt16(files.count)), u16(UInt16(files.count)),
                      u32(UInt32(directory.count)), u32(UInt32(body.count)), u16(0)] {
            end.append(field)
        }
        return body + directory + end
    }

    private static func u16(_ value: UInt16) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
    private static func u32(_ value: UInt32) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
}
