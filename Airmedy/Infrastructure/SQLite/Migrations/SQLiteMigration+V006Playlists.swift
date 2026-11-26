import Foundation

// Shipped migrations are immutable. Change the schema by adding a new version.
// Mirrors desktop playlists at their final shape (000001/000007/000012/000042/000043/000045):
// LexoRank TEXT positions, pin, smart rules JSON, and the numeric smart-rule indexes.
// Timestamps are ISO 8601 UTC text. The Favorites row is seeded like desktop EnsureFavoritesPlaylist.
nonisolated extension SQLiteMigration {
    static let v006Playlists = SQLiteMigration(version: 6, name: "playlists", sql: """
        CREATE TABLE playlists (
            id TEXT PRIMARY KEY NOT NULL,
            name TEXT NOT NULL,
            description TEXT NOT NULL DEFAULT '',
            artwork_key TEXT,
            pinned_at TEXT,
            is_smart INTEGER NOT NULL DEFAULT 0 CHECK (is_smart IN (0,1)),
            rules TEXT,
            created_at TEXT NOT NULL,
            updated_at TEXT NOT NULL,
            CHECK ((is_smart = 1) = (rules IS NOT NULL))
        );
        CREATE INDEX idx_playlists_pinned_at ON playlists(pinned_at);
        CREATE TABLE playlist_tracks (
            playlist_id TEXT NOT NULL REFERENCES playlists(id) ON DELETE CASCADE,
            track_id TEXT NOT NULL REFERENCES tracks(id) ON DELETE CASCADE,
            position TEXT NOT NULL,
            PRIMARY KEY (playlist_id, track_id)
        );
        CREATE INDEX idx_playlist_tracks_order ON playlist_tracks(playlist_id, position, track_id);
        CREATE INDEX idx_playlist_tracks_track_id ON playlist_tracks(track_id);
        CREATE INDEX idx_tracks_release_year ON tracks(CAST(substr(release_date,1,4) AS INTEGER));
        CREATE INDEX idx_tracks_bpm ON tracks(bpm);
        CREATE INDEX idx_tracks_duration ON tracks(duration);
        CREATE INDEX idx_tracks_bitrate ON tracks(bitrate);
        CREATE INDEX idx_tracks_play_count ON tracks(play_count);
        CREATE INDEX idx_tracks_created_at ON tracks(created_at);
        CREATE INDEX idx_track_features_energy ON track_features(energy);
        CREATE INDEX idx_track_features_danceability ON track_features(danceability);
        CREATE INDEX idx_track_features_brightness ON track_features(brightness);
        INSERT INTO playlists (id, name, created_at, updated_at)
        VALUES ('favorites', 'Favorites', strftime('%Y-%m-%dT%H:%M:%fZ', 'now'), strftime('%Y-%m-%dT%H:%M:%fZ', 'now'));
        """)
}
