nonisolated extension SQLiteMigration {
    static let v009Lyrics = SQLiteMigration(version: 9, name: "lyrics", sql: """
        ALTER TABLE lyrics ADD COLUMN content TEXT NOT NULL DEFAULT '';
        ALTER TABLE lyrics ADD COLUMN source TEXT NOT NULL DEFAULT '';
        ALTER TABLE lyrics ADD COLUMN format TEXT NOT NULL DEFAULT '';
        ALTER TABLE lyrics ADD COLUMN meta TEXT NOT NULL DEFAULT '{}' CHECK (json_valid(meta) AND json_type(meta) = 'object');
        ALTER TABLE app_settings ADD COLUMN prefer_local_lyrics INTEGER NOT NULL DEFAULT 1 CHECK (prefer_local_lyrics IN (0,1));
        ALTER TABLE app_settings ADD COLUMN lyrics_subfolder_enabled INTEGER NOT NULL DEFAULT 0 CHECK (lyrics_subfolder_enabled IN (0,1));
        ALTER TABLE app_settings ADD COLUMN lyrics_subfolder_name TEXT NOT NULL DEFAULT 'lyrics';
        ALTER TABLE app_settings ADD COLUMN lyrics_folder_enabled INTEGER NOT NULL DEFAULT 0 CHECK (lyrics_folder_enabled IN (0,1));
        ALTER TABLE app_settings ADD COLUMN lyrics_folder_path TEXT NOT NULL DEFAULT '';
        ALTER TABLE app_settings ADD COLUMN lyrics_folder_bookmark BLOB;
        """)
}
