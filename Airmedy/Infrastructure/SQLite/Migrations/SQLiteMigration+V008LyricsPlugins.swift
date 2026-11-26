import Foundation

// Shipped migrations are immutable. Change the schema by adding a new version.
// Lyrics provider preferences (desktop migrations 000084_lyrics_plugins and 000087_bundled_lrc_red,
// with desktop's current default orders).
nonisolated extension SQLiteMigration {
    static let v008LyricsPlugins = SQLiteMigration(version: 8, name: "lyrics_plugins", sql: """
        ALTER TABLE app_settings ADD COLUMN lyrics_providers TEXT NOT NULL
            DEFAULT '[{"id":"lrc-red","enabled":true},{"id":"lrclib","enabled":true}]';
        ALTER TABLE app_settings ADD COLUMN lyrics_format_order TEXT NOT NULL DEFAULT '["TTML","LRC","PLAIN_TEXT"]';
        """)
}
