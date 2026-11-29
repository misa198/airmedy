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
    private let bundled: URL?
    private let files: LuaPluginFiles
    private let http: any LyricsPluginHTTP
    private let trace: (@Sendable (String) -> Void)?

    /// `bundled` is the directory holding one folder per bundled plugin.
    init(bundled: URL?, root: URL, http: any LyricsPluginHTTP = URLSessionLyricsPluginHTTP(),
         trace: (@Sendable (String) -> Void)? = nil) {
        self.bundled = bundled
        files = LuaPluginFiles(root: root)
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
        guard LuaPluginID.isValid(id) else {
            plugin.error = "invalid plugin ID"
            return LyricsPluginInspection(plugin: plugin)
        }
        do {
            try Task.checkCancellation()
            let contents: (manifest: Data, script: Data)
            if plugin.bundled {
                guard let bundled else { throw LyricsPluginError("bundled plugins unavailable") }
                contents = try LuaPluginFiles.load(directory: bundled.appendingPathComponent(id, isDirectory: true))
            } else {
                do {
                    contents = try files.load(id: id)
                } catch let error as POSIXError where error.code == .ENOENT {
                    plugin.status = .missing
                    plugin.error = "plugin files are missing"
                    return LyricsPluginInspection(plugin: plugin)
                }
            }
            let provider = try await LuaLyricsProvider(manifest: contents.manifest, script: contents.script, directoryName: id,
                                                       installationID: try files.installationID(), http: http, trace: trace)
            plugin.name = provider.manifest.name
            plugin.version = provider.manifest.version
            plugin.homepage = provider.manifest.homepage
            plugin.formats = provider.manifest.supportedFormats
            plugin.status = .ready
            return LyricsPluginInspection(plugin: plugin, provider: provider)
        } catch {
            plugin.error = error.localizedDescription
            return LyricsPluginInspection(plugin: plugin)
        }
    }

    func install(archive: URL) async throws -> String {
        let contents = try LuaPluginFiles.archiveFiles(at: archive)
        guard contents["main.lua"]!.count <= LuaLyricsProvider.maxScriptBytes else {
            throw LyricsPluginError("invalid, duplicate or oversized ZIP entry")
        }
        let id: String
        do {
            id = try JSONDecoder().decode(PluginIdentity.self, from: contents["plugin.json"]!).id
        } catch {
            throw LyricsPluginError("parse manifest: \(error.localizedDescription)")
        }
        guard LuaPluginID.isValid(id), !LyricsPluginPreferences.bundledProviderIDs.contains(id) else {
            throw LyricsPluginError("invalid or reserved plugin ID")
        }
        try await files.install(id: id, files: contents) {
            _ = try await LuaLyricsProvider(manifest: contents["plugin.json"]!, script: contents["main.lua"]!,
                                           directoryName: id, installationID: LuaLyricsProvider.placeholderInstallationID,
                                           http: http, trace: trace)
        }
        return id
    }

    func remove(id: String) async throws {
        guard LuaPluginID.isValid(id), !LyricsPluginPreferences.bundledProviderIDs.contains(id) else {
            throw LyricsPluginError("cannot remove bundled or invalid plugin")
        }
        try Task.checkCancellation()
        try files.remove(id: id)
    }
}
