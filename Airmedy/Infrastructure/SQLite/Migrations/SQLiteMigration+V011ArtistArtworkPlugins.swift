// Shipped migrations are immutable. Change the schema by adding a new version.
nonisolated extension SQLiteMigration {
    static let v011ArtistArtworkPlugins = SQLiteMigration(version: 11, name: "artist_artwork_plugins", sql: """
        ALTER TABLE app_settings ADD COLUMN artist_artwork_providers TEXT NOT NULL DEFAULT '[]';
        """)
}
