import Foundation

// Shipped migrations are immutable. Change the schema by adding a new version.
// Mirrors desktop 000065–000071 at their final shape, without the persisted manifest or
// lyric cache: active plans never survive a restart and lyrics are resolved per snapshot.
nonisolated extension SQLiteMigration {
    static let v010MobileSync = SQLiteMigration(version: 10, name: "mobile_sync", sql: """
        CREATE TABLE pairing_identity (
            id INTEGER PRIMARY KEY CHECK (id = 1),
            device_id TEXT NOT NULL UNIQUE,
            public_key BLOB NOT NULL CHECK (length(public_key) = 32),
            created_at TEXT NOT NULL
        );
        CREATE TABLE paired_mobile_devices (
            device_id TEXT PRIMARY KEY,
            public_key BLOB NOT NULL UNIQUE CHECK (length(public_key) = 32),
            display_name TEXT NOT NULL,
            platform TEXT NOT NULL,
            paired_at TEXT NOT NULL,
            last_seen_at TEXT NOT NULL
        );
        CREATE INDEX idx_paired_mobile_devices_last_seen_at ON paired_mobile_devices(last_seen_at DESC);
        ALTER TABLE app_settings ADD COLUMN pairing_mqtt_port INTEGER NOT NULL DEFAULT 0
            CHECK (pairing_mqtt_port BETWEEN 0 AND 65535);

        CREATE TABLE mobile_library_sync_plans (
            id TEXT PRIMARY KEY,
            device_id TEXT NOT NULL REFERENCES paired_mobile_devices(device_id) ON DELETE CASCADE,
            scope_json TEXT NOT NULL CHECK (json_valid(scope_json)),
            manifest_hash TEXT NOT NULL,
            status TEXT NOT NULL CHECK (status IN ('active', 'complete', 'superseded')),
            completed INTEGER NOT NULL DEFAULT 0,
            total INTEGER NOT NULL DEFAULT 0,
            created_at TEXT NOT NULL,
            updated_at TEXT NOT NULL
        );
        CREATE INDEX idx_mobile_library_sync_plans_device_updated
            ON mobile_library_sync_plans(device_id, updated_at DESC);
        CREATE TABLE mobile_library_sync_receipts (
            plan_id TEXT NOT NULL REFERENCES mobile_library_sync_plans(id) ON DELETE CASCADE,
            asset_id TEXT NOT NULL,
            received_at TEXT NOT NULL,
            PRIMARY KEY (plan_id, asset_id)
        );
        CREATE TABLE mobile_sync_asset_digests (
            path TEXT PRIMARY KEY REFERENCES tracks(path) ON DELETE CASCADE,
            size INTEGER NOT NULL,
            modified INTEGER NOT NULL,
            sha256 TEXT NOT NULL CHECK (length(sha256) = 64)
        );

        CREATE TABLE mobile_playlist_mutation_ledger (
            device_id TEXT NOT NULL REFERENCES paired_mobile_devices(device_id) ON DELETE CASCADE,
            mutation_id TEXT NOT NULL,
            result TEXT NOT NULL,
            created_at TEXT NOT NULL,
            PRIMARY KEY (device_id, mutation_id)
        );
        CREATE TABLE mobile_playlist_mutation_lww (
            playlist_id TEXT PRIMARY KEY,
            updated_at INTEGER NOT NULL,
            mutation_id TEXT NOT NULL,
            deleted INTEGER NOT NULL DEFAULT 0 CHECK (deleted IN (0, 1))
        );
        CREATE TABLE mobile_playlist_artwork_staging (
            reconciliation_id TEXT NOT NULL,
            device_id TEXT NOT NULL REFERENCES paired_mobile_devices(device_id) ON DELETE CASCADE,
            sha256 TEXT NOT NULL,
            artwork_key TEXT NOT NULL,
            expires_at TEXT NOT NULL,
            PRIMARY KEY (reconciliation_id, device_id, sha256)
        );
        CREATE INDEX idx_mobile_playlist_artwork_staging_expiry ON mobile_playlist_artwork_staging(expires_at);
        CREATE TABLE mobile_favorite_mutation_ledger (
            device_id TEXT NOT NULL REFERENCES paired_mobile_devices(device_id) ON DELETE CASCADE,
            mutation_id TEXT NOT NULL,
            result TEXT NOT NULL,
            created_at TEXT NOT NULL,
            PRIMARY KEY (device_id, mutation_id)
        );
        CREATE TABLE mobile_favorite_mutation_lww (
            track_id TEXT PRIMARY KEY REFERENCES tracks(id) ON DELETE CASCADE,
            updated_at INTEGER NOT NULL,
            mutation_id TEXT NOT NULL,
            is_favorite INTEGER NOT NULL CHECK (is_favorite IN (0, 1))
        );
        """)
}
