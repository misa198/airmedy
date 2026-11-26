import Darwin
import Foundation

private nonisolated struct PluginIdentity: Decodable {
    var id: String
}

/// Bundled plugins from the app's `LyricsPlugins.bundle` and installed plugins under
/// `<data directory>/plugins/lyrics/<id>/` (desktop `infra/lyrics/plugin_store.go`).
///
/// Installed files are revalidated on every inspection; symlinks and non-regular files are
/// rejected. Installation validates a staged copy offline, then publishes it with one rename.
actor FileLyricsPluginStore: LyricsPluginStore {
    static let maxArchiveBytes = 2 << 20
    private static let installationIDFile = ".installation-id"

    private let bundled: URL?
    private let root: URL
    private let http: any LyricsPluginHTTP
    private let trace: (@Sendable (String) -> Void)?

    /// `bundled` is the directory holding one folder per bundled plugin.
    init(bundled: URL?, root: URL, http: any LyricsPluginHTTP = URLSessionLyricsPluginHTTP(),
         trace: (@Sendable (String) -> Void)? = nil) {
        self.bundled = bundled
        self.root = root
        self.http = http
        self.trace = trace
    }

    nonisolated static func defaultRoot(dataDirectory: URL) -> URL {
        dataDirectory.appendingPathComponent("plugins", isDirectory: true)
            .appendingPathComponent("lyrics", isDirectory: true)
    }

    nonisolated static var bundledDirectory: URL? {
        Bundle.main.url(forResource: "LyricsPlugins", withExtension: "bundle")
    }

    func inspect(id: String) async -> LyricsPluginInspection {
        var plugin = LyricsPlugin(id: id, name: id, bundled: LyricsPluginPreferences.bundledProviderIDs.contains(id))
        guard LyricsPolicy.isValidPluginID(id) else {
            plugin.error = "invalid plugin ID"
            return LyricsPluginInspection(plugin: plugin)
        }
        do {
            try Task.checkCancellation()
            let files: (manifest: Data, script: Data)
            if plugin.bundled {
                guard let bundled else { throw LyricsPluginError("bundled plugins unavailable") }
                let directory = bundled.appendingPathComponent(id, isDirectory: true)
                files = (try Self.read(directory.appendingPathComponent("plugin.json"), limit: LyricsPluginManifest.maxBytes),
                         try Self.read(directory.appendingPathComponent("main.lua"), limit: LuaLyricsProvider.maxScriptBytes))
            } else {
                do {
                    try checkInstalled(id)
                } catch let error as POSIXError where error.code == .ENOENT {
                    plugin.status = .missing
                    plugin.error = "plugin files are missing"
                    return LyricsPluginInspection(plugin: plugin)
                }
                let directory = root.appendingPathComponent(id, isDirectory: true)
                files = (try Self.read(directory.appendingPathComponent("plugin.json"), limit: LyricsPluginManifest.maxBytes),
                         try Self.read(directory.appendingPathComponent("main.lua"), limit: LuaLyricsProvider.maxScriptBytes))
            }
            let provider = try await LuaLyricsProvider(manifest: files.manifest, script: files.script, directoryName: id,
                                                       installationID: try installationID(), http: http, trace: trace)
            plugin.name = provider.manifest.name
            plugin.formats = provider.manifest.supportedFormats
            plugin.status = .ready
            return LyricsPluginInspection(plugin: plugin, provider: provider)
        } catch {
            plugin.error = error.localizedDescription
            return LyricsPluginInspection(plugin: plugin)
        }
    }

    func install(archive: URL) async throws -> String {
        var info = stat()
        guard stat(archive.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size <= Self.maxArchiveBytes else {
            throw LyricsPluginError("plugin ZIP exceeds 2 MiB or is not a regular file")
        }
        let files = try LyricsPluginArchive.pluginFiles(in: try Data(contentsOf: archive))
        guard files["plugin.json"]!.count <= LyricsPluginManifest.maxBytes,
              files["main.lua"]!.count <= LuaLyricsProvider.maxScriptBytes else {
            throw LyricsPluginError("invalid, duplicate or oversized ZIP entry")
        }
        let id: String
        do {
            id = try JSONDecoder().decode(PluginIdentity.self, from: files["plugin.json"]!).id
        } catch {
            throw LyricsPluginError("parse manifest: \(error.localizedDescription)")
        }
        guard LyricsPolicy.isValidPluginID(id), !LyricsPluginPreferences.bundledProviderIDs.contains(id) else {
            throw LyricsPluginError("invalid or reserved plugin ID")
        }
        try Task.checkCancellation()

        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try rejectSymlinkedRoot()
        let destination = root.appendingPathComponent(id, isDirectory: true)
        var existing = stat()
        guard lstat(destination.path, &existing) != 0, errno == ENOENT else {
            throw LyricsPluginError("plugin already installed")
        }
        var template = Array(root.appendingPathComponent(".install-XXXXXX").path.utf8CString)
        guard let created = mkdtemp(&template) else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let staging = URL(fileURLWithPath: String(cString: created), isDirectory: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        let staged = staging.appendingPathComponent(id, isDirectory: true)
        try FileManager.default.createDirectory(at: staged, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        for (name, data) in files {
            let url = staged.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try data.write(to: url, options: .withoutOverwriting)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
        _ = try await LuaLyricsProvider(manifest: files["plugin.json"]!, script: files["main.lua"]!, directoryName: id,
                                        installationID: LuaLyricsProvider.placeholderInstallationID, http: http, trace: trace)
        try Task.checkCancellation()
        guard rename(staged.path, destination.path) == 0 else {
            throw LyricsPluginError("install plugin: \(String(cString: strerror(errno)))")
        }
        return id
    }

    func remove(id: String) async throws {
        guard LyricsPolicy.isValidPluginID(id), !LyricsPluginPreferences.bundledProviderIDs.contains(id) else {
            throw LyricsPluginError("cannot remove bundled or invalid plugin")
        }
        try Task.checkCancellation()
        try rejectSymlinkedRoot()
        let directory = root.appendingPathComponent(id, isDirectory: true)
        var info = stat()
        guard lstat(directory.path, &info) == 0 else { return }
        do {
            try FileManager.default.removeItem(at: directory)
        } catch {
            throw LyricsPluginError("remove plugin: \(error.localizedDescription)")
        }
    }

    /// Random UUID shared by plugins; stable until the stored file is removed.
    private func installationID() throws -> String {
        let path = root.appendingPathComponent(Self.installationIDFile)
        if let data = FileManager.default.contents(atPath: path.path) {
            let text = String(decoding: data, as: UTF8.self)
            guard UUID(uuidString: text) != nil else { throw LyricsPluginError("invalid installation ID") }
            return text
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let id = UUID().uuidString.lowercased()
        let temporary = root.appendingPathComponent(".installation-id-\(UUID().uuidString)")
        defer { unlink(temporary.path) }
        try Data(id.utf8).write(to: temporary)
        // link(2) publishes atomically and fails if another writer won.
        if link(temporary.path, path.path) != 0 {
            if errno == EEXIST { return try installationID() }
            throw LyricsPluginError("save installation ID: \(String(cString: strerror(errno)))")
        }
        return id
    }

    private func rejectSymlinkedRoot() throws {
        var info = stat()
        if lstat(root.path, &info) == 0, info.st_mode & S_IFMT == S_IFLNK {
            throw LyricsPluginError("plugin root cannot be a symlink")
        }
    }

    private func checkInstalled(_ id: String) throws {
        let directory = root.appendingPathComponent(id, isDirectory: true)
        let paths = [(root, true), (directory, true), (directory.appendingPathComponent("plugin.json"), false),
                     (directory.appendingPathComponent("main.lua"), false)]
        for (url, isDirectory) in paths {
            var info = stat()
            guard lstat(url.path, &info) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            let type = info.st_mode & S_IFMT
            if type == S_IFLNK { throw LyricsPluginError("plugin symlinks are forbidden") }
            if isDirectory, type != S_IFDIR { throw LyricsPluginError("plugin directory required") }
            if !isDirectory, type != S_IFREG { throw LyricsPluginError("regular plugin file required") }
        }
    }

    /// Reads at most `limit` bytes without following a final symlink.
    private static func read(_ url: URL, limit: Int) throws -> Data {
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        let data = try handle.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit else { throw LyricsPluginError("plugin file too large") }
        return data
    }
}
