import Foundation

actor FileArtistArtworkPluginStore: ArtistArtworkPluginStore {
    private let files: LuaPluginFiles
    private let http: any LyricsPluginHTTP
    private let limiter = ArtistArtworkRequestLimiter()

    init(root: URL, http: any LyricsPluginHTTP = URLSessionLyricsPluginHTTP()) {
        files = LuaPluginFiles(root: root)
        self.http = http
    }

    nonisolated static func defaultRoot(dataDirectory: URL) -> URL {
        dataDirectory.appendingPathComponent("plugins/artist-artwork", isDirectory: true)
    }

    func inspect(id: String) async -> ArtistArtworkPlugin {
        let bundled = id == ArtistArtworkPluginService.wikimediaID
        var plugin = ArtistArtworkPlugin(id: id, name: bundled ? "Wikimedia" : id, bundled: bundled)
        do {
            let provider = try await loadProvider(id: id)
            plugin.name = provider.name
            plugin.version = provider.manifest.version
            plugin.homepage = provider.manifest.homepage
            plugin.status = .ready
        } catch let error as POSIXError where error.code == .ENOENT {
            plugin.status = .missing
            plugin.error = "Plugin files are missing"
        } catch {
            plugin.error = error.localizedDescription
        }
        return plugin
    }

    func provider(id: String) async throws -> any ArtistArtworkProvider {
        try await loadProvider(id: id)
    }

    private func loadProvider(id: String) async throws -> LuaArtistArtworkProvider {
        guard LuaPluginID.isValid(id) else { throw ArtistArtworkPluginError("Invalid plugin ID") }
        try Task.checkCancellation()
        let contents: (manifest: Data, script: Data)
        if id == ArtistArtworkPluginService.wikimediaID {
            guard let directory = Bundle.main.url(forResource: "ArtistArtworkPlugins", withExtension: "bundle") else {
                throw ArtistArtworkPluginError("Bundled artist artwork plugins unavailable")
            }
            contents = try LuaPluginFiles.load(directory: directory.appendingPathComponent(id, isDirectory: true))
        } else {
            contents = try files.load(id: id)
        }
        let manifest = try ArtistArtworkPluginManifest.decode(contents.manifest)
        guard manifest.id == id else { throw ArtistArtworkPluginError("Plugin directory and manifest ID differ") }
        return try await LuaArtistArtworkProvider(manifest: manifest, script: contents.script,
                                                   installationID: files.installationID(), http: http, limiter: limiter)
    }

    func install(archive: URL) async throws -> String {
        let contents = try LuaPluginFiles.archiveFiles(at: archive)
        let manifest = try ArtistArtworkPluginManifest.decode(contents["plugin.json"]!)
        guard manifest.id != ArtistArtworkPluginService.wikimediaID else {
            throw ArtistArtworkPluginError("Reserved plugin ID")
        }
        try await files.install(id: manifest.id, files: contents) {
            _ = try await LuaArtistArtworkProvider(manifest: manifest, script: contents["main.lua"]!,
                                                   installationID: LuaPluginRuntime.placeholderInstallationID,
                                                   http: http, limiter: limiter)
        }
        return manifest.id
    }

    func remove(id: String) throws {
        guard LuaPluginID.isValid(id) else { throw ArtistArtworkPluginError("Invalid plugin ID") }
        guard id != ArtistArtworkPluginService.wikimediaID else {
            throw ArtistArtworkPluginError("Cannot remove a bundled plugin")
        }
        try files.remove(id: id)
    }
}
