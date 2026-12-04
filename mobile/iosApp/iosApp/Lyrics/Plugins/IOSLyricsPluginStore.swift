import Darwin
import Foundation
import SharedLogic

/// `plugin.json` (plugin API v1), validated with the rules of Android's `LyricsPluginManifest`.
struct LyricsPluginManifest: Sendable, Equatable {
    static let fileName = "plugin.json"
    static let scriptName = "main.lua"
    static let maxBytes = 16 << 10

    var id: String
    var name: String
    var version: String?
    var homepage: String?
    var allowedHosts: [String]
    var formats: [String]

    private struct Wire: Decodable {
        var apiVersion: Int
        var type: String
        var id: String
        var name: String
        var entry: String
        var allowedHosts: [String]
        var formats: [String]
        var version: Version?
        var homepage: String?

        enum CodingKeys: String, CodingKey {
            case apiVersion = "api_version", type, id, name, entry, allowedHosts = "allowed_hosts", formats, version, homepage
        }
    }

    /// Any JSON scalar, so a non-string version is reported as invalid rather than unparsable.
    private enum Version: Decodable {
        case text(String)
        case other

        init(from decoder: any Decoder) throws {
            let container = try decoder.singleValueContainer()
            self = (try? container.decode(String.self)).map(Version.text) ?? .other
        }
    }

    static func decode(_ data: Data, directoryID: String? = nil) throws -> LyricsPluginManifest {
        guard data.count <= maxBytes else { throw LyricsPluginError("Plugin manifest too large") }
        guard String(data: data, encoding: .utf8) != nil,
              let wire = try? JSONDecoder().decode(Wire.self, from: data) else {
            throw LyricsPluginError("Unsupported or invalid lyrics plugin manifest")
        }
        guard wire.apiVersion == 1, wire.type == "lyrics_provider", wire.entry == scriptName,
              LyricsPluginServiceKt.validLyricsPluginId(id: wire.id), directoryID == nil || wire.id == directoryID,
              !wire.name.isEmpty, !wire.allowedHosts.isEmpty, !wire.formats.isEmpty,
              Set(wire.formats).count == wire.formats.count,
              wire.formats.allSatisfy({ IosLyricsPlugins.shared.format(name: $0) != nil }) else {
            throw LyricsPluginError("Unsupported or invalid lyrics plugin manifest")
        }
        var version: String?
        switch wire.version {
        case nil: version = nil
        case let .text(value) where !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty: version = value
        default: throw LyricsPluginError("Invalid plugin version")
        }
        guard wire.allowedHosts.allSatisfy({ host in
            !host.isEmpty && host.lowercased() == host
                && !host.contains(where: { "/:@".contains($0) || $0.isWhitespace })
        }) else {
            throw LyricsPluginError("Invalid allowed host")
        }
        return LyricsPluginManifest(id: wire.id, name: wire.name, version: version,
                                    homepage: validHomepage(wire.homepage), allowedHosts: wire.allowedHosts,
                                    formats: wire.formats)
    }

    /// An HTTP(S) homepage with a host and no credentials, else nil (it is optional display data).
    static func validHomepage(_ value: String?) -> String? {
        guard let value, let components = URLComponents(string: value),
              ["http", "https"].contains(components.scheme?.lowercased() ?? ""),
              components.host?.isEmpty == false, components.user == nil, components.password == nil else { return nil }
        return value
    }

    var lyricsFormats: [LyricsFormat] { formats.compactMap { IosLyricsPlugins.shared.format(name: $0) } }
}

/// The iOS lyrics plugin store: bundled plugins from the app bundle and installed plugins under
/// Application Support, published atomically and read without following symlinks. Each inspection
/// reads and validates the files again, like Android's `AndroidLyricsPluginStore`.
final class IOSLyricsPluginStore: NSObject, LyricsPluginStore, @unchecked Sendable {
    let root: URL
    private let bundled: URL?
    private let http: any LyricsPluginHTTP
    private let installationLock = NSLock()

    init(root: URL = IOSLyricsPluginStore.defaultRoot,
         bundled: URL? = Bundle.main.url(forResource: "LyricsPlugins", withExtension: "bundle"),
         http: any LyricsPluginHTTP = URLSessionLyricsPluginHTTP()) {
        self.root = root
        self.bundled = bundled
        self.http = http
    }

    static var defaultRoot: URL {
        URL.applicationSupportDirectory.appending(path: "plugins/lyrics", directoryHint: .isDirectory)
    }

    func inspect(id: String) async throws -> LyricsPluginInspection {
        let bundled = LyricsPluginPreferences.companion.bundledIds.contains(id)
        let info = { (status: LyricsPluginStatus, error: String?) in
            LyricsPluginInfo(id: id, name: id, bundled: bundled, status: status, formats: [], error: error,
                             version: nil, homepage: nil)
        }
        do {
            guard LyricsPluginServiceKt.validLyricsPluginId(id: id) else { throw LyricsPluginError("Invalid plugin ID") }
            let (manifestData, script) = try bundled ? bundledFiles(id) : installedFiles(id)
            let manifest = try LyricsPluginManifest.decode(manifestData, directoryID: id)
            try await LuaPluginRuntime.validate(script: script, allowedHosts: manifest.allowedHosts, http: http)
            let provider = LuaLyricsPluginProvider(manifest: manifest, script: script,
                                                   installationID: try installationID(), http: http)
            let ready = LyricsPluginInfo(id: id, name: manifest.name, bundled: bundled, status: .ready,
                                         formats: manifest.lyricsFormats, error: nil, version: manifest.version,
                                         homepage: manifest.homepage)
            return LyricsPluginInspection(info: ready, provider: provider)
        } catch let failure as POSIXError where failure.code == .ENOENT {
            return LyricsPluginInspection(info: info(.missing, "Plugin files are missing"), provider: nil)
        } catch {
            return LyricsPluginInspection(info: info(.invalid, Self.message(error, fallback: "Invalid plugin")), provider: nil)
        }
    }

    func install(archive: KotlinByteArray) async throws -> String {
        do {
            return try await install(Data(kotlin: archive))
        } catch {
            throw LyricsPluginException(message: Self.message(error, fallback: "Invalid plugin"), cause: nil).asError()
        }
    }

    func remove(id: String) async throws {
        do {
            try requireCustomID(id)
            try rejectSymlinkedRoot()
            do {
                try FileManager.default.removeItem(at: root.appending(path: id, directoryHint: .isDirectory))
            } catch let error as CocoaError where error.code == .fileNoSuchFile {
                return
            }
        } catch {
            throw LyricsPluginException(message: Self.message(error, fallback: "Remove plugin failed"), cause: nil).asError()
        }
    }

    private func install(_ archive: Data) async throws -> String {
        let files = try LyricsPluginArchive.pluginFiles(in: archive)
        let manifest = try LyricsPluginManifest.decode(files[LyricsPluginManifest.fileName]!)
        let id = manifest.id
        try requireCustomID(id)
        try ensureRoot()
        let destination = root.appending(path: id, directoryHint: .isDirectory)
        var existing = stat()
        guard lstat(destination.path, &existing) != 0, errno == ENOENT else {
            throw LyricsPluginError("Plugin already installed")
        }
        var template = Array(root.appending(path: ".install-XXXXXX").path.utf8CString)
        guard let created = mkdtemp(&template) else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let staging = URL(fileURLWithPath: String(cString: created), isDirectory: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        for (name, data) in files {
            let url = staging.appending(path: name)
            guard url.standardizedFileURL.path.hasPrefix(staging.standardizedFileURL.path + "/") else {
                throw LyricsPluginError("Plugin file escapes its folder")
            }
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .withoutOverwriting)
        }
        try await LuaPluginRuntime.validate(script: files[LyricsPluginManifest.scriptName]!,
                                            allowedHosts: manifest.allowedHosts, http: http)
        guard renamex_np(staging.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            if errno == EEXIST { throw LyricsPluginError("Plugin already installed") }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return id
    }

    // MARK: Files

    private func bundledFiles(_ id: String) throws -> (Data, Data) {
        guard let bundled else { throw POSIXError(.ENOENT) }
        let directory = bundled.appending(path: id, directoryHint: .isDirectory)
        return (try Self.read(directory.appending(path: LyricsPluginManifest.fileName), limit: LyricsPluginManifest.maxBytes),
                try Self.read(directory.appending(path: LyricsPluginManifest.scriptName), limit: LuaPluginRuntime.maxScriptBytes))
    }

    private func installedFiles(_ id: String) throws -> (Data, Data) {
        let directory = root.appending(path: id, directoryHint: .isDirectory)
        let manifest = directory.appending(path: LyricsPluginManifest.fileName)
        let script = directory.appending(path: LyricsPluginManifest.scriptName)
        for (url, isDirectory) in [(root, true), (directory, true), (manifest, false), (script, false)] {
            var info = stat()
            guard lstat(url.path, &info) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            let type = info.st_mode & S_IFMT
            guard isDirectory ? type == S_IFDIR : type == S_IFREG else {
                throw LyricsPluginError("Expected regular plugin files and directories")
            }
        }
        return (try Self.read(manifest, limit: LyricsPluginManifest.maxBytes),
                try Self.read(script, limit: LuaPluginRuntime.maxScriptBytes))
    }

    /// One random installation ID per app install, shared by every plugin and published atomically.
    func installationID() throws -> String {
        installationLock.lock()
        defer { installationLock.unlock() }
        try ensureRoot()
        let path = root.appending(path: ".installation-id")
        do {
            let text = String(decoding: try Self.read(path, limit: 36), as: UTF8.self)
            guard UUID(uuidString: text) != nil else { throw LyricsPluginError("Invalid installation ID") }
            return text
        } catch let failure as POSIXError where failure.code == .ENOENT {}

        let id = UUID().uuidString.lowercased()
        let temporary = root.appending(path: ".installation-id-\(UUID().uuidString)")
        defer { unlink(temporary.path) }
        try Data(id.utf8).write(to: temporary, options: .withoutOverwriting)
        if link(temporary.path, path.path) != 0 {
            guard errno == EEXIST else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            return String(decoding: try Self.read(path, limit: 36), as: UTF8.self)
        }
        return id
    }

    private func ensureRoot() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try rejectSymlinkedRoot()
        var info = stat()
        guard lstat(root.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
            throw LyricsPluginError("Invalid plugin root")
        }
    }

    private func rejectSymlinkedRoot() throws {
        var info = stat()
        if lstat(root.path, &info) == 0, info.st_mode & S_IFMT == S_IFLNK {
            throw LyricsPluginError("Plugin root cannot be a symlink")
        }
    }

    private func requireCustomID(_ id: String) throws {
        guard LyricsPluginServiceKt.validLyricsPluginId(id: id),
              !LyricsPluginPreferences.companion.bundledIds.contains(id) else {
            throw LyricsPluginError("Invalid or reserved plugin ID")
        }
    }

    /// Reads at most `limit` bytes of a regular file without following a final symlink.
    static func read(_ url: URL, limit: Int) throws -> Data {
        let descriptor = open(url.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            throw LyricsPluginError("Expected regular plugin files and directories")
        }
        let data = try handle.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit else { throw LyricsPluginError("Input exceeds \(limit) bytes") }
        return data
    }

    static func message(_ error: any Error, fallback: String) -> String {
        if let error = error as? LocalizedError, let description = error.errorDescription { return description }
        let description = (error as NSError).localizedDescription
        return description.isEmpty ? fallback : description
    }
}

/// One validated plugin snapshot. Each lookup runs the script in a fresh sandboxed state.
final class LuaLyricsPluginProvider: NSObject, LyricsPluginProvider, @unchecked Sendable {
    let manifest: LyricsPluginManifest
    private let script: Data
    private let installationID: String
    private let http: any LyricsPluginHTTP

    init(manifest: LyricsPluginManifest, script: Data, installationID: String, http: any LyricsPluginHTTP) {
        self.manifest = manifest
        self.script = script
        self.installationID = installationID
        self.http = http
    }

    func lookup(query: LyricsPluginQuery, fetch: Bool) async throws -> [RawPluginLyric] {
        do {
            let rows = try await LuaPluginRuntime.lookup(script: script, allowedHosts: manifest.allowedHosts,
                                                         installationID: installationID, query: query, fetch: fetch, http: http)
            let lyrics = try rows.map { row -> RawPluginLyric in
                guard manifest.formats.contains(row.format), let format = IosLyricsPlugins.shared.format(name: row.format) else {
                    throw LyricsPluginError("Undeclared lyric format")
                }
                guard !row.content.allSatisfy(\.isWhitespace) else { throw LyricsPluginError("Empty lyric content") }
                return RawPluginLyric(format: format, provider: manifest.id, title: row.title, artist: row.artist,
                                      durationSeconds: Int32(row.durationSeconds), content: row.content, id: row.id,
                                      credit: row.credit, providerName: nil)
            }
            guard !fetch || Set(rows.map(\.format)).count == rows.count else {
                throw LyricsPluginError("Duplicate lyric format")
            }
            return lyrics.filter { PrepareLyrics.shared.matchesFormat(content: $0.content, format: $0.format) }
        } catch {
            throw LyricsPluginException(message: IOSLyricsPluginStore.message(error, fallback: "Lyrics plugin failed"),
                                        cause: nil).asError()
        }
    }
}

/// Plugin order, enabled providers and format priority in `UserDefaults`, encoded by the shared
/// `LyricsPluginPreferences` codec under Android's DataStore key.
final class IOSLyricsPluginSettings: NSObject, LyricsPluginSettings, @unchecked Sendable {
    static let key = "lyrics_plugin_preferences"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func read() async throws -> LyricsPluginPreferences {
        try LyricsPluginPreferences.companion.decode(json: defaults.string(forKey: Self.key), legacyLrclib: nil)
    }

    func save(preferences: LyricsPluginPreferences) async throws {
        let json = preferences.encode()
        // Decoding validates through a throwing entry point before anything is stored.
        _ = try LyricsPluginPreferences.companion.decode(json: json, legacyLrclib: nil)
        defaults.set(json, forKey: Self.key)
    }
}
