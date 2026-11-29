import Darwin
import Foundation

nonisolated struct FilePairingKeyStore: PairingKeyStore {
    private let directory: URL

    init(dataDirectory: URL) {
        directory = dataDirectory.appendingPathComponent("mobile-pairing", isDirectory: true)
    }

    private var keyURL: URL { directory.appendingPathComponent("desktop-ed25519") }

    @concurrent func load() async throws -> Data? {
        do {
            let key = try Data(contentsOf: keyURL)
            guard key.count == 32 else { throw PairingError.keyMismatch }
            return key
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
    }

    @concurrent func save(_ privateKey: Data) async throws {
        try write(privateKey)
    }

    func remove() throws {
        do { try FileManager.default.removeItem(at: keyURL) } catch CocoaError.fileNoSuchFile {}
    }

    private func write(_ key: Data) throws {
        guard key.count == 32 else { throw PairingError.keyMismatch }
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: true,
                                  attributes: [.posixPermissions: 0o700])
        let temporary = directory.appendingPathComponent(UUID().uuidString)
        try key.write(to: temporary, options: .atomic)
        defer { try? files.removeItem(at: temporary) }
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
        // Publish only a complete key, without replacing an identity saved by another process.
        guard link(temporary.path, keyURL.path) == 0 else {
            let code = errno
            if code == EEXIST { throw CocoaError(.fileWriteFileExists) }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
        }
    }
}
