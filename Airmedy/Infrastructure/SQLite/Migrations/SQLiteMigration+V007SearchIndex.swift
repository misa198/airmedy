import Foundation

// Shipped migrations are immutable. Change the schema by adding a new version.
// Native replacement for the desktop Bleve index (`internal/infra/bleve/bleve.go`).
// Documents are rebuildable data keyed by (type, entity id). FTS5 keeps an external-content
// index in sync through triggers, and entity deletions (including cascades and orphan cleanup)
// remove their documents in the same transaction. Text is folded by the app before it is stored,
// so the tokenizer keeps diacritics as given.
nonisolated extension SQLiteMigration {
    static let v007SearchIndex = SQLiteMigration(version: 7, name: "search_index", sql: """
        CREATE TABLE search_documents (
            id INTEGER PRIMARY KEY,
            doc_type TEXT NOT NULL CHECK (doc_type IN ('track','album','artist','playlist','composer')),
            entity_id TEXT NOT NULL,
            title TEXT NOT NULL DEFAULT '',
            name TEXT NOT NULL DEFAULT '',
            artist_names TEXT NOT NULL DEFAULT '',
            album_name TEXT NOT NULL DEFAULT '',
            genres TEXT NOT NULL DEFAULT '',
            description TEXT NOT NULL DEFAULT '',
            UNIQUE (doc_type, entity_id)
        );
        CREATE VIRTUAL TABLE search_index USING fts5(
            title, name, artist_names, album_name, genres, description,
            content = 'search_documents', content_rowid = 'id',
            tokenize = 'unicode61 remove_diacritics 0'
        );
        CREATE TRIGGER search_documents_after_insert AFTER INSERT ON search_documents BEGIN
            INSERT INTO search_index (rowid, title, name, artist_names, album_name, genres, description)
            VALUES (new.id, new.title, new.name, new.artist_names, new.album_name, new.genres, new.description);
        END;
        CREATE TRIGGER search_documents_after_delete AFTER DELETE ON search_documents BEGIN
            INSERT INTO search_index (search_index, rowid, title, name, artist_names, album_name, genres, description)
            VALUES ('delete', old.id, old.title, old.name, old.artist_names, old.album_name, old.genres, old.description);
        END;
        CREATE TRIGGER search_documents_after_update AFTER UPDATE ON search_documents BEGIN
            INSERT INTO search_index (search_index, rowid, title, name, artist_names, album_name, genres, description)
            VALUES ('delete', old.id, old.title, old.name, old.artist_names, old.album_name, old.genres, old.description);
            INSERT INTO search_index (rowid, title, name, artist_names, album_name, genres, description)
            VALUES (new.id, new.title, new.name, new.artist_names, new.album_name, new.genres, new.description);
        END;
        CREATE TRIGGER tracks_search_after_delete AFTER DELETE ON tracks BEGIN
            DELETE FROM search_documents WHERE doc_type = 'track' AND entity_id = old.id;
        END;
        CREATE TRIGGER albums_search_after_delete AFTER DELETE ON albums BEGIN
            DELETE FROM search_documents WHERE doc_type = 'album' AND entity_id = old.id;
        END;
        CREATE TRIGGER artists_search_after_delete AFTER DELETE ON artists BEGIN
            DELETE FROM search_documents WHERE doc_type = 'artist' AND entity_id = old.id;
        END;
        CREATE TRIGGER composers_search_after_delete AFTER DELETE ON composers BEGIN
            DELETE FROM search_documents WHERE doc_type = 'composer' AND entity_id = old.id;
        END;
        CREATE TRIGGER playlists_search_after_delete AFTER DELETE ON playlists BEGIN
            DELETE FROM search_documents WHERE doc_type = 'playlist' AND entity_id = old.id;
        END;
        """)
}
