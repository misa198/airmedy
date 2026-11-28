nonisolated extension SQLiteMigration {
    static let v015ArtistArtworkAutomaticFetch = Self(version: 15, name: "artist_artwork_automatic_fetch", sql: """
        ALTER TABLE app_settings ADD COLUMN artist_artwork_automatic_fetch INTEGER NOT NULL DEFAULT 0
            CHECK (artist_artwork_automatic_fetch IN (0, 1));
        """)
}
