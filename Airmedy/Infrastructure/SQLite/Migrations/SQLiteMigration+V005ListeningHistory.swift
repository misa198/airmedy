import Foundation

// Shipped migrations are immutable. Change the schema by adding a new version.
// Mirrors desktop 000062/000063/000064/000072 at their final shape. Timestamps are
// ISO 8601 UTC text; `local_date` keys are local calendar days.
nonisolated extension SQLiteMigration {
    static let v005ListeningHistory = SQLiteMigration(version: 5, name: "listening_history", sql: """
        CREATE TABLE listening_sessions (
            id TEXT PRIMARY KEY,
            source_device_id TEXT NOT NULL DEFAULT 'desktop',
            track_id TEXT NOT NULL REFERENCES tracks(id) ON DELETE CASCADE,
            started_at TEXT NOT NULL,
            ended_at TEXT NOT NULL,
            listened_seconds INTEGER NOT NULL,
            qualified_play INTEGER NOT NULL DEFAULT 0 CHECK (qualified_play IN (0,1))
        );
        CREATE INDEX idx_listening_sessions_started_at ON listening_sessions(started_at);
        CREATE INDEX idx_listening_sessions_ended_at ON listening_sessions(ended_at);
        CREATE TABLE daily_track_listening_stats (
            source_device_id TEXT NOT NULL DEFAULT 'desktop',
            local_date TEXT NOT NULL,
            track_id TEXT NOT NULL REFERENCES tracks(id) ON DELETE CASCADE,
            listened_seconds INTEGER NOT NULL DEFAULT 0,
            play_count INTEGER NOT NULL DEFAULT 0,
            PRIMARY KEY (source_device_id, local_date, track_id)
        );
        CREATE INDEX idx_daily_track_listening_stats_date ON daily_track_listening_stats(local_date);
        CREATE TABLE playback_attempts (
            id TEXT PRIMARY KEY,
            source_device_id TEXT NOT NULL DEFAULT 'desktop',
            track_id TEXT NOT NULL REFERENCES tracks(id) ON DELETE CASCADE,
            started_at TEXT NOT NULL,
            ended_at TEXT,
            start_position_seconds REAL NOT NULL DEFAULT 0,
            listened_seconds INTEGER NOT NULL DEFAULT 0,
            end_reason TEXT CHECK (end_reason IN ('completed','skipped','stopped'))
        );
        CREATE INDEX idx_playback_attempts_started_at ON playback_attempts(started_at);
        CREATE INDEX idx_playback_attempts_ended_at ON playback_attempts(ended_at);
        CREATE TABLE daily_playback_attempt_stats (
            source_device_id TEXT NOT NULL DEFAULT 'desktop',
            local_date TEXT NOT NULL,
            attempts INTEGER NOT NULL DEFAULT 0,
            completed INTEGER NOT NULL DEFAULT 0,
            skipped INTEGER NOT NULL DEFAULT 0,
            stopped INTEGER NOT NULL DEFAULT 0,
            listened_seconds INTEGER NOT NULL DEFAULT 0,
            PRIMARY KEY (source_device_id, local_date)
        );
        """)
}
