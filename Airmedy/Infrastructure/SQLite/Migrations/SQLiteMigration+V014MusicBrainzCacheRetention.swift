nonisolated extension SQLiteMigration {
    static let v014MusicBrainzCacheRetention = Self(version: 14, name: "musicbrainz_cache_retention", sql: """
        ALTER TABLE musicbrainz_cache RENAME TO musicbrainz_cache_previous;
        CREATE TABLE musicbrainz_cache (
            request_key TEXT PRIMARY KEY NOT NULL,
            payload_json TEXT NOT NULL,
            expires_at REAL
        );
        INSERT INTO musicbrainz_cache (request_key, payload_json, expires_at)
        SELECT request_key, payload_json,
            CASE WHEN json_valid(payload_json) THEN
                CASE WHEN (request_key LIKE '/ws/2/artist/%' OR request_key LIKE '/ws/2/recording/%')
                          AND json_type(payload_json, '$.id') = 'text'
                       OR request_key LIKE '/ws/2/artist?%' AND json_array_length(payload_json, '$.artists') > 0
                       OR request_key LIKE '/ws/2/recording?%' AND json_array_length(payload_json, '$.recordings') > 0
                     THEN NULL ELSE expires_at END
                 ELSE expires_at END
        FROM musicbrainz_cache_previous;
        DROP TABLE musicbrainz_cache_previous;
        CREATE INDEX musicbrainz_cache_expiry ON musicbrainz_cache(expires_at) WHERE expires_at IS NOT NULL;
        """)
}
