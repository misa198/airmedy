nonisolated extension SQLiteMigration {
    static let v013ArtistArtworkLookup = SQLiteMigration(version: 13, name: "artist_artwork_lookup", sql: """
        ALTER TABLE artists ADD COLUMN artwork_lookup_attempted INTEGER NOT NULL DEFAULT 0
            CHECK (artwork_lookup_attempted IN (0, 1));
        ALTER TABLE artists ADD COLUMN artwork_provider_online TEXT;
        ALTER TABLE artists ADD COLUMN artwork_source_online TEXT;
        """)
}
