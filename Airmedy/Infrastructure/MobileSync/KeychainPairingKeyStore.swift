import Foundation

nonisolated struct KeychainPairingKeyStore: PairingKeyStore {
    private let item: SystemKeychainItem
    private let legacy: FilePairingKeyStore

    init(item: SystemKeychainItem, dataDirectory: URL) {
        self.item = item
        legacy = FilePairingKeyStore(dataDirectory: dataDirectory)
    }

    @concurrent func load() async throws -> Data? {
        let fileKey = try await legacy.load()
        var key = try item.load()
        if let fileKey {
            if key == nil {
                // Another app instance may migrate the same key first.
                do { try item.save(fileKey, replace: false) } catch CocoaError.fileWriteFileExists {}
                key = try item.load()
            }
            guard key == fileKey else { throw PairingError.keyMismatch }
            try Task.checkCancellation()
            try legacy.remove()
        }
        if let key, key.count != 32 { throw PairingError.keyMismatch }
        return key
    }

    @concurrent func save(_ privateKey: Data) async throws {
        guard privateKey.count == 32 else { throw PairingError.keyMismatch }
        try item.save(privateKey, replace: false)
    }
}
