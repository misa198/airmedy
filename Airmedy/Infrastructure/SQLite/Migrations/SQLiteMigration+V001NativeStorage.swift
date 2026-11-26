import Foundation

// Shipped migrations are immutable. Change the schema by adding a new version.
nonisolated extension SQLiteMigration {
    static let v001NativeStorage = SQLiteMigration(version: 1, name: "native_storage", sql: """
        CREATE TABLE schema_migrations (
            version INTEGER PRIMARY KEY CHECK (version > 0),
            name TEXT NOT NULL,
            applied_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
        );
        """)
}
