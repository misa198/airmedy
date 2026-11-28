import Foundation

// Shipped migrations are immutable. Change the schema by adding a new version.
nonisolated extension SQLiteMigration {
    static let v003LibraryAnalysis = SQLiteMigration(version: 3, name: "library_analysis", sql: """
        ALTER TABLE app_settings ADD COLUMN library_analysis_enabled INTEGER NOT NULL DEFAULT 0 CHECK (library_analysis_enabled IN (0,1));
        ALTER TABLE app_settings ADD COLUMN library_analysis_workers INTEGER NOT NULL DEFAULT 2;
        ALTER TABLE app_settings ADD COLUMN mood_derivation_version INTEGER NOT NULL DEFAULT 0;
        ALTER TABLE app_settings ADD COLUMN analysis_generation INTEGER NOT NULL DEFAULT 0;
        ALTER TABLE app_settings ADD COLUMN percentile_generation INTEGER NOT NULL DEFAULT -1;
        ALTER TABLE tracks ADD COLUMN analysis_pending_mask INTEGER NOT NULL DEFAULT 3;
        CREATE INDEX idx_analysis_pending ON tracks(created_at,id) WHERE analysis_pending_mask != 0;
        CREATE TABLE track_analysis_components (
            track_id TEXT NOT NULL REFERENCES tracks(id) ON DELETE CASCADE,
            component TEXT NOT NULL CHECK (component IN ('ffmpeg','aubio')),
            version INTEGER NOT NULL,
            status TEXT NOT NULL CHECK (status IN ('complete','failed')),
            PRIMARY KEY(track_id,component)
        );
        CREATE TABLE track_features (
            track_id TEXT PRIMARY KEY REFERENCES tracks(id) ON DELETE CASCADE,
            analyzed_at TEXT NOT NULL,
            loudness_lufs REAL, loudness_range REAL, true_peak REAL, rms REAL, crest REAL,
            spectral_centroid REAL, spectral_rolloff REAL, spectral_flatness REAL, spectral_flux REAL, zcr REAL,
            tempo REAL, onset_variance REAL,
            energy REAL, danceability REAL, brightness REAL, mood_version INTEGER NOT NULL DEFAULT 0
        );
        CREATE TABLE feature_percentiles (
            feature_name TEXT PRIMARY KEY,
            p1 REAL NOT NULL, p5 REAL NOT NULL, p50 REAL NOT NULL, p95 REAL NOT NULL, p99 REAL NOT NULL,
            computed_at TEXT NOT NULL
        );
        """)
}
