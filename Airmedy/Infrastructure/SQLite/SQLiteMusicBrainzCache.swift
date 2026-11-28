import Foundation

extension SQLiteStore: MusicBrainzCache {
    func musicBrainzPayload(key: String, now: Date) throws -> Data? {
        try database().rows("SELECT payload_json FROM musicbrainz_cache WHERE request_key=? AND (expires_at IS NULL OR expires_at>?)",
                            values: [.text(key), .real(now.timeIntervalSince1970)])
            .first?["payload_json"].map { Data($0.string.utf8) }
    }

    func saveMusicBrainzPayload(_ payload: Data, key: String, now: Date, expiresAt: Date?) throws {
        let db = try database()
        try db.transaction {
            try db.run("DELETE FROM musicbrainz_cache WHERE expires_at<=?", values: [.real(now.timeIntervalSince1970)])
            try db.run("""
                INSERT INTO musicbrainz_cache (request_key, payload_json, expires_at) VALUES (?, ?, ?)
                ON CONFLICT(request_key) DO UPDATE SET payload_json=excluded.payload_json, expires_at=excluded.expires_at
                """, values: [.text(key), .text(String(decoding: payload, as: UTF8.self)),
                              expiresAt.map { .real($0.timeIntervalSince1970) } ?? .null])
        }
    }
}
