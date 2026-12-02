import Foundation
import Security

actor LastFmSessionStore {
    private let service: String

    init(service: String = (Bundle.main.bundleIdentifier ?? "me.misa198.airmedy") + ".lastfm.ios") {
        self.service = service
    }

    func load() throws -> LastFmAccount? {
        var query = item
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw Failure.keychain(status) }
        guard let data = result as? Data else { throw Failure.invalidAccount }
        let account = try JSONDecoder().decode(LastFmAccount.self, from: data)
        guard account.isValid else { throw Failure.invalidAccount }
        return account
    }

    func save(_ account: LastFmAccount) throws {
        let data = try JSONEncoder().encode(account)
        let update = [kSecValueData as String: data]
        var status = SecItemUpdate(item as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var query = item
            query[kSecValueData as String] = data
            query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(query as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Failure.keychain(status) }
    }

    func remove() throws {
        let status = SecItemDelete(item as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure.keychain(status) }
    }

    private var item: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: "session"]
    }

    private enum Failure: Error {
        case invalidAccount, keychain(OSStatus)
    }
}
