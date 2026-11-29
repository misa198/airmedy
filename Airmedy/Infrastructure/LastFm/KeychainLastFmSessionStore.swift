import Foundation

nonisolated struct KeychainLastFmSessionStore: LastFmSessionStore {
    private let item: SystemKeychainItem

    init(service: String) {
        item = SystemKeychainItem(service: service, account: "session", label: "Airmedy Last.fm session")
    }

    private struct Payload: Codable {
        let username: String
        let key: String
    }

    @concurrent func load() async throws -> LastFmSession? {
        guard let data = try item.load() else { return nil }
        guard let payload = try? JSONDecoder().decode(Payload.self, from: data),
              !payload.username.isEmpty, !payload.key.isEmpty else {
            throw LastFmError.invalidResponse
        }
        return LastFmSession(username: payload.username, key: payload.key)
    }

    @concurrent func save(_ session: LastFmSession) async throws {
        let data = try JSONEncoder().encode(Payload(username: session.username, key: session.key))
        try item.save(data, replace: true)
    }

    @concurrent func delete() async throws {
        try item.delete()
    }
}
