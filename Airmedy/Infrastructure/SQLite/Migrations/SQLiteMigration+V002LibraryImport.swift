import Foundation

// Shipped migrations are immutable. Change the schema by adding a new version.
nonisolated extension SQLiteMigration {
    static let v002LibraryImport = SQLiteMigration(version: 2, name: "library_import", sql: #"""
        CREATE TABLE artists (
            id TEXT PRIMARY KEY NOT NULL, name TEXT NOT NULL, sort_name TEXT NOT NULL,
            normalization_key TEXT NOT NULL UNIQUE,
            artwork_key_manual TEXT, artwork_key_local TEXT, artwork_key_online TEXT,
            created_at TEXT NOT NULL, updated_at TEXT NOT NULL
        );
        CREATE TABLE albums (
            id TEXT PRIMARY KEY NOT NULL, title TEXT NOT NULL, sort_title TEXT NOT NULL,
            normalization_key TEXT NOT NULL UNIQUE,
            release_date TEXT NOT NULL DEFAULT '', original_date TEXT NOT NULL DEFAULT '',
            copyright TEXT NOT NULL DEFAULT '', artwork_key TEXT NOT NULL DEFAULT '',
            created_at TEXT NOT NULL, updated_at TEXT NOT NULL
        );
        CREATE TABLE genres (
            id TEXT PRIMARY KEY NOT NULL, name TEXT NOT NULL, normalization_key TEXT NOT NULL UNIQUE
        );
        CREATE TABLE composers (
            id TEXT PRIMARY KEY NOT NULL, name TEXT NOT NULL, normalization_key TEXT NOT NULL UNIQUE
        );
        CREATE TABLE tracks (
            id TEXT PRIMARY KEY NOT NULL, path TEXT NOT NULL UNIQUE,
            title TEXT NOT NULL, sort_title TEXT NOT NULL,
            album_id TEXT REFERENCES albums(id) ON DELETE SET NULL,
            release_date TEXT NOT NULL DEFAULT '', original_date TEXT NOT NULL DEFAULT '',
            track_number INTEGER NOT NULL DEFAULT 0,
            total_tracks INTEGER NOT NULL DEFAULT 0,
            disc_number INTEGER NOT NULL DEFAULT 0,
            total_discs INTEGER NOT NULL DEFAULT 0,
            duration INTEGER NOT NULL DEFAULT 0,
            bitrate INTEGER NOT NULL DEFAULT 0,
            sample_rate INTEGER NOT NULL DEFAULT 0,
            bit_depth INTEGER NOT NULL DEFAULT 0,
            format TEXT NOT NULL DEFAULT '',
            codec TEXT NOT NULL DEFAULT '',
            artwork_key TEXT NOT NULL DEFAULT '',
            raw_artist_names TEXT NOT NULL DEFAULT '',
            raw_album_artist_names TEXT NOT NULL DEFAULT '',
            raw_genre_names TEXT NOT NULL DEFAULT '',
            raw_composer_names TEXT NOT NULL DEFAULT '',
            copyright TEXT NOT NULL DEFAULT '',
            label TEXT NOT NULL DEFAULT '',
            isrc TEXT NOT NULL DEFAULT '',
            bpm INTEGER NOT NULL DEFAULT 0, play_count INTEGER NOT NULL DEFAULT 0,
            is_favorite INTEGER NOT NULL DEFAULT 0 CHECK (is_favorite IN (0, 1)),
            other_metadata TEXT NOT NULL DEFAULT '{}', file_size INTEGER NOT NULL DEFAULT 0,
            mtime INTEGER NOT NULL, created_at TEXT NOT NULL, updated_at TEXT NOT NULL
        );
        CREATE TABLE watched_folders (
            id TEXT PRIMARY KEY NOT NULL, path TEXT NOT NULL UNIQUE,
            bookmark_data BLOB NOT NULL, created_at TEXT NOT NULL
        );
        CREATE TABLE track_artists (
            track_id TEXT NOT NULL REFERENCES tracks(id) ON DELETE CASCADE,
            artist_id TEXT NOT NULL REFERENCES artists(id) ON DELETE CASCADE,
            position INTEGER NOT NULL, PRIMARY KEY (track_id, artist_id)
        );
        CREATE INDEX idx_track_artists_artist_id ON track_artists(artist_id, track_id);
        CREATE TABLE track_album_artists (
            track_id TEXT NOT NULL REFERENCES tracks(id) ON DELETE CASCADE,
            artist_id TEXT NOT NULL REFERENCES artists(id) ON DELETE CASCADE,
            position INTEGER NOT NULL, PRIMARY KEY (track_id, artist_id)
        );
        CREATE INDEX idx_track_album_artists_artist_id ON track_album_artists(artist_id, track_id);
        CREATE TABLE track_genres (
            track_id TEXT NOT NULL REFERENCES tracks(id) ON DELETE CASCADE,
            genre_id TEXT NOT NULL REFERENCES genres(id) ON DELETE CASCADE,
            position INTEGER NOT NULL, PRIMARY KEY (track_id, genre_id)
        );
        CREATE INDEX idx_track_genres_genre_id ON track_genres(genre_id, track_id);
        CREATE TABLE track_composers (
            track_id TEXT NOT NULL REFERENCES tracks(id) ON DELETE CASCADE,
            composer_id TEXT NOT NULL REFERENCES composers(id) ON DELETE CASCADE,
            position INTEGER NOT NULL, PRIMARY KEY (track_id, composer_id)
        );
        CREATE INDEX idx_track_composers_composer_id ON track_composers(composer_id, track_id);
        CREATE TABLE album_artists (
            album_id TEXT NOT NULL REFERENCES albums(id) ON DELETE CASCADE,
            artist_id TEXT NOT NULL REFERENCES artists(id) ON DELETE CASCADE,
            position INTEGER NOT NULL, PRIMARY KEY (album_id, artist_id)
        );
        CREATE INDEX idx_album_artists_artist_id ON album_artists(artist_id, album_id);
        CREATE TABLE lyrics (
            track_id TEXT PRIMARY KEY NOT NULL REFERENCES tracks(id) ON DELETE CASCADE,
            meta_content TEXT NOT NULL DEFAULT '',
            created_at TEXT NOT NULL, updated_at TEXT NOT NULL
        );
        CREATE TABLE app_settings (
            id INTEGER PRIMARY KEY NOT NULL CHECK (id = 1),
            library_sync_interval TEXT NOT NULL DEFAULT '1h'
                CHECK (library_sync_interval IN ('manual', 'launch', '15s', '15m', '30m', '1h')),
            artist_delimiters TEXT NOT NULL DEFAULT '[";","\\\\",","]',
            album_artist_delimiters TEXT NOT NULL DEFAULT '[";","\\\\",","]',
            genre_delimiters TEXT NOT NULL DEFAULT '[";","\\\\",","]',
            composer_delimiters TEXT NOT NULL DEFAULT '[";","\\\\",","]'
         );
        INSERT INTO app_settings (id) VALUES (1);
        CREATE TABLE library_sync_state (
            id INTEGER PRIMARY KEY NOT NULL CHECK (id = 1),
            delimiters_signature TEXT NOT NULL DEFAULT '',
            metadata_schema_version INTEGER NOT NULL DEFAULT 0, updated_at TEXT NOT NULL
        );
        INSERT INTO library_sync_state (id, updated_at)
        VALUES (1, strftime('%Y-%m-%dT%H:%M:%fZ', 'now'));
        CREATE INDEX idx_tracks_album_id ON tracks(album_id);
        CREATE INDEX idx_tracks_sort_title ON tracks(sort_title, id);
        """#)
}
