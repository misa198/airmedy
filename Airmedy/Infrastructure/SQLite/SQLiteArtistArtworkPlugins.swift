import Foundation

extension SQLiteStore: ArtistArtworkRepository {
    func artistArtworkState(id: String) throws -> ArtistArtworkState? {
        try Task.checkCancellation()
        guard let row = try database().rows("""
            SELECT name, artwork_lookup_attempted,
                   COALESCE(NULLIF(artwork_key_manual,''), NULLIF(artwork_key_local,''),
                            NULLIF(artwork_key_online,''), '') AS artwork_key
            FROM artists WHERE id = ?1
            """, values: [.text(id)]).first else { return nil }
        let key = row["artwork_key"]!.string
        return ArtistArtworkState(name: row["name"]!.string, key: key.isEmpty ? nil : key,
                                  attempted: row["artwork_lookup_attempted"] == .integer(1))
    }

    func finishArtistArtwork(id: String, name: String, key: String?, source: ArtistArtworkSource?) throws {
        try Task.checkCancellation()
        try database().run("""
            UPDATE artists
            SET artwork_lookup_attempted = 1, artwork_key_online = ?3,
                artwork_provider_online = ?4, artwork_source_online = ?5
            WHERE id = ?1 AND name = ?2 AND artwork_lookup_attempted = 0
              AND EXISTS (SELECT 1 FROM app_settings WHERE id = 1 AND artist_artwork_automatic_fetch = 1)
              AND COALESCE(NULLIF(artwork_key_manual,''), NULLIF(artwork_key_local,''),
                           NULLIF(artwork_key_online,'')) IS NULL
            """, values: [.text(id), .text(name), key.map(SQLiteValue.text) ?? .null,
                          source.map { .text($0.providerID) } ?? .null,
                          source.map { .text($0.url.absoluteString) } ?? .null])
    }

    func saveManualArtistArtwork(id: String, key: String) throws {
        try Task.checkCancellation()
        let db = try database()
        try db.transaction {
            let rows = try db.rows("UPDATE artists SET artwork_key_manual = ? WHERE id = ? RETURNING id",
                                   values: [.text(key), .text(id)])
            guard !rows.isEmpty else { throw ArtistArtworkEditError.missingArtist }
        }
    }
}

extension SQLiteStore: ArtistArtworkPluginSettingsRepository {
    func artistArtworkAutomaticFetchEnabled() throws -> Bool {
        guard let value = try database().integers("SELECT artist_artwork_automatic_fetch FROM app_settings WHERE id=1").first else {
            throw LibraryError.invalidSettings
        }
        return value == 1
    }

    func saveArtistArtworkAutomaticFetchEnabled(_ enabled: Bool) throws {
        try database().run("UPDATE app_settings SET artist_artwork_automatic_fetch=? WHERE id=1",
                           values: [.integer(enabled ? 1 : 0)])
    }

    func artistArtworkProviderPreferences() throws -> [ArtistArtworkProviderPreference] {
        guard let row = try database().rows("SELECT artist_artwork_providers FROM app_settings WHERE id=1").first,
              let value = row["artist_artwork_providers"] else {
            throw LibraryError.invalidSettings
        }
        let data = Data(value.string.utf8)
        let decoder = JSONDecoder()
        let providers: [ArtistArtworkProviderPreference]
        if let legacyOrder = try? decoder.decode([String].self, from: data) {
            providers = legacyOrder.map { ArtistArtworkProviderPreference(id: $0) }
        } else {
            providers = try decoder.decode([ArtistArtworkProviderPreference].self, from: data)
        }
        try Self.validateArtistArtworkPluginOrder(providers.map(\.id))
        return providers
    }

    func saveArtistArtworkProviderPreferences(_ providers: [ArtistArtworkProviderPreference]) throws {
        try Self.validateArtistArtworkPluginOrder(providers.map(\.id))
        let value = String(decoding: try JSONEncoder().encode(providers), as: UTF8.self)
        try database().run("UPDATE app_settings SET artist_artwork_providers=? WHERE id=1", values: [.text(value)])
    }

    private static func validateArtistArtworkPluginOrder(_ order: [String]) throws {
        guard Set(order).count == order.count, order.allSatisfy(LuaPluginID.isValid) else {
            throw LibraryError.invalidSettings
        }
    }
}
