import Foundation
import SQLite3

nonisolated struct SQLiteMigration: Sendable {
    let version: Int
    let name: String
    let sql: String
}

nonisolated enum SQLiteMigrations {
    // Independent native schema history. Never run desktop migrations against this store.
    static let applicationID = 0x414D4E41
    static let current: [SQLiteMigration] = [
        .v001NativeStorage,
        .v002LibraryImport,
        .v003LibraryAnalysis,
        .v004PlaybackState,
        .v005ListeningHistory,
        .v006Playlists,
        .v007SearchIndex,
        .v008LyricsPlugins,
        .v009Lyrics,
        .v010MobileSync,
        .v011ArtistArtworkPlugins,
        .v012MusicBrainzCache,
        .v013ArtistArtworkLookup,
        .v014MusicBrainzCacheRetention,
        .v015ArtistArtworkAutomaticFetch,
    ]

    static func apply(_ migrations: [SQLiteMigration], to db: SQLiteConnection) throws {
        guard !migrations.isEmpty, migrations.map(\.version) == Array(1...migrations.count) else {
            throw invalid("Migrations must be consecutive and start at version 1")
        }
        try db.transaction {
            try Task.checkCancellation()
            let identity = try db.integers("PRAGMA application_id;").first
            let tables = try db.integers("SELECT count(*) FROM sqlite_schema WHERE name NOT LIKE 'sqlite_%';").first
            if identity == 0, tables == 0 {
                try db.executeScript("PRAGMA application_id = \(applicationID);")
            } else if identity != applicationID {
                throw invalid("This is not an Airmedy native database; desktop import is not supported")
            }

            let hasLedger = try db.integers("SELECT count(*) FROM sqlite_schema WHERE type = 'table' AND name = 'schema_migrations';").first == 1
            guard hasLedger || (identity == 0 && tables == 0) else {
                throw invalid("Native schema history is missing")
            }
            let applied = try hasLedger ? db.integers("SELECT version FROM schema_migrations ORDER BY version;") : []
            guard applied.count <= migrations.count,
                  applied == Array(migrations.prefix(applied.count).map(\.version)),
                  hasLedger == !applied.isEmpty else {
                throw invalid("Unsupported or inconsistent native schema history")
            }
            for migration in migrations.dropFirst(applied.count) {
                try Task.checkCancellation()
                do {
                    try db.executeScript(migration.sql)
                    try db.execute("INSERT INTO schema_migrations (version, name) VALUES (?, ?);",
                                   parameters: [String(migration.version), migration.name])
                } catch {
                    throw SQLiteFailure(operation: "Migration \(migration.version) (\(migration.name))", code: SQLITE_ERROR,
                                        message: error.localizedDescription)
                }
            }
            if applied.count < migrations.count {
                guard try db.integers("PRAGMA foreign_key_check;").isEmpty else {
                    throw invalid("Foreign key validation failed")
                }
            }
            try Task.checkCancellation()
        }
    }

    private static func invalid(_ message: String) -> SQLiteFailure {
        SQLiteFailure(operation: "Migrate", code: SQLITE_ERROR, message: message)
    }
}
