nonisolated extension SQLiteMigration {
    static let v012MusicBrainzCache = Self(version: 12, name: "musicbrainz_cache", sql: """
        CREATE TABLE musicbrainz_cache (
            request_key TEXT PRIMARY KEY NOT NULL,
            payload_json TEXT NOT NULL,
            expires_at REAL NOT NULL
        );
        CREATE INDEX musicbrainz_cache_expiry ON musicbrainz_cache(expires_at);
        """)
}
