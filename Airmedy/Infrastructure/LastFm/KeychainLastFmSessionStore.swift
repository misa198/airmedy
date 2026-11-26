import Foundation
import Security

/// Stores the Last.fm username and session key together as one generic-password item, so a
/// session can never be restored without its account name. The service name is native-only;
/// the desktop `airmedy`/`lastfm_session_key` keyring item is never read or modified.
nonisolated struct KeychainLastFmSessionStore: LastFmSessionStore {
    private let service: String
    private let account = "session"

    init(service: String) { self.service = service }

    private struct Payload: Codable {
        let username: String
        let key: String
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    @concurrent func load() async throws -> LastFmSession? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw Self.error(status) }
        guard let payload = try? JSONDecoder().decode(Payload.self, from: data),
              !payload.username.isEmpty, !payload.key.isEmpty else {
            throw LastFmError.invalidResponse
        }
        return LastFmSession(username: payload.username, key: payload.key)
    }

    @concurrent func save(_ session: LastFmSession) async throws {
        let data = try JSONEncoder().encode(Payload(username: session.username, key: session.key))
        let update = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw Self.error(update) }
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        item[kSecAttrLabel as String] = "Airmedy Last.fm session"
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw Self.error(status) }
    }

    @concurrent func delete() async throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Self.error(status) }
    }

    private static func error(_ status: OSStatus) -> Error {
        NSError(domain: NSOSStatusErrorDomain, code: Int(status),
                userInfo: [NSLocalizedDescriptionKey: (SecCopyErrorMessageString(status, nil) as String?) ?? "Keychain error \(status)"])
    }
}
