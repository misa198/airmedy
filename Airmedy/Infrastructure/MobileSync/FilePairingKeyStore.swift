import Darwin
import Foundation
import Security

nonisolated struct FilePairingKeyStore: PairingKeyStore {
    private static let legacyReadLock = NSLock()
    private let directory: URL
    private let repository: any PairingRepository
    private let legacyService: String?

    init(dataDirectory: URL, repository: any PairingRepository, legacyService: String? = nil) {
        directory = dataDirectory.appendingPathComponent("mobile-pairing", isDirectory: true)
        self.repository = repository
        self.legacyService = legacyService
    }

    private var keyURL: URL { directory.appendingPathComponent("desktop-ed25519") }

    @concurrent func load() async throws -> Data? {
        do {
            let key = try Data(contentsOf: keyURL)
            guard key.count == 32 else { throw PairingError.keyMismatch }
            return key
        } catch CocoaError.fileReadNoSuchFile {
            // A clean installation never queries the legacy Keychain item.
            guard let legacyService, let identity = try await repository.pairingIdentity(),
                  let key = try Self.readLegacyKey(service: legacyService),
                  try CryptoKitSyncCrypto().publicKey(for: key) == identity.publicKey else { return nil }
            do {
                try write(key)
            } catch CocoaError.fileWriteFileExists {
                let saved = try Data(contentsOf: keyURL)
                guard saved == key else { throw PairingError.keyMismatch }
            }
            return key
        }
    }

    @concurrent func save(_ privateKey: Data) async throws {
        try write(privateKey)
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

    private static func readLegacyKey(service: String) throws -> Data? {
        legacyReadLock.lock()
        defer { legacyReadLock.unlock() }
        // Old releases used the file-based Keychain, whose SecItem shim can ignore per-query UI options.
        var previous = DarwinBoolean(false)
        var status = SecKeychainGetUserInteractionAllowed(&previous)
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        status = SecKeychainSetUserInteractionAllowed(false)
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        defer { SecKeychainSetUserInteractionAllowed(previous.boolValue) }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "desktop-ed25519",
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound || status == errSecInteractionNotAllowed || status == errSecAuthFailed {
            return nil
        }
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        guard let key = result as? Data, key.count == 32 else { throw PairingError.keyMismatch }
        return key
    }
}
