import Darwin
import Foundation

nonisolated struct LuaPluginFiles: Sendable {
    static let maxArchiveBytes = 2 << 20
    static let maxManifestBytes = 16 << 10

    let root: URL

    func installationID() throws -> String {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try rejectSymlinkedRoot()
        let path = root.appendingPathComponent(".installation-id")
        do {
            let data = try Self.read(path, limit: 36)
            let text = String(decoding: data, as: UTF8.self)
            guard UUID(uuidString: text) != nil else { throw LyricsPluginError("invalid installation ID") }
            return text
        } catch {
            let failure = error as NSError
            guard failure.domain == NSPOSIXErrorDomain, failure.code == Int(ENOENT) else { throw error }
        }

        let id = UUID().uuidString.lowercased()
        let temporary = root.appendingPathComponent(".installation-id-\(UUID().uuidString)")
        defer { unlink(temporary.path) }
        try Data(id.utf8).write(to: temporary, options: .withoutOverwriting)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
        // Publish atomically so concurrent stores reuse the winning ID.
        if link(temporary.path, path.path) != 0 {
            if errno == EEXIST { return try installationID() }
            throw LyricsPluginError("save installation ID: \(String(cString: strerror(errno)))")
        }
        return id
    }

    func load(id: String) throws -> (manifest: Data, script: Data) {
        try checkInstalled(id)
        return try Self.load(directory: root.appendingPathComponent(id, isDirectory: true))
    }

    static func load(directory: URL) throws -> (manifest: Data, script: Data) {
        (try read(directory.appendingPathComponent("plugin.json"), limit: maxManifestBytes),
         try read(directory.appendingPathComponent("main.lua"), limit: LuaPluginRuntime.maxScriptBytes))
    }

    static func archiveFiles(at archive: URL) throws -> [String: Data] {
        let data = try read(archive, limit: maxArchiveBytes, followSymlink: true)
        let files = try LyricsPluginArchive.pluginFiles(in: data)
        guard files["plugin.json"]!.count <= maxManifestBytes else {
            throw LyricsPluginError("invalid, duplicate or oversized ZIP entry")
        }
        return files
    }

    func install(id: String, files: [String: Data], validate: () async throws -> Void) async throws {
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
        try await validate()
        try Task.checkCancellation()
        guard renamex_np(staged.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            if errno == EEXIST { throw LyricsPluginError("plugin already installed") }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    func remove(id: String) throws {
        try rejectSymlinkedRoot()
        let directory = root.appendingPathComponent(id, isDirectory: true)
        do {
            try FileManager.default.removeItem(at: directory)
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            return
        } catch {
            throw LyricsPluginError("remove plugin: \(error.localizedDescription)")
        }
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
    private static func read(_ url: URL, limit: Int, followSymlink: Bool = false) throws -> Data {
        let flags = O_RDONLY | O_CLOEXEC | O_NONBLOCK | (followSymlink ? 0 : O_NOFOLLOW)
        let descriptor = open(url.path, flags)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            throw LyricsPluginError("regular plugin file required")
        }
        let data = try handle.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit else { throw LyricsPluginError("plugin file too large") }
        return data
    }
}
