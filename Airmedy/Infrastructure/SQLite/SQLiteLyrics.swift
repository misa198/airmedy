import Foundation

private nonisolated struct LyricsMetadata: Codable {
    let credit: String?
}

extension SQLiteStore: LyricRepository {
    func lyrics(for trackID: String) throws -> (embedded: Lyric?, provider: Lyric?) {
        guard let row = try database().rows("""
            SELECT meta_content,content,source,format,meta FROM lyrics WHERE track_id=?
            """, values: [.text(trackID)]).first else { return (nil, nil) }
        let embedded = row["meta_content"]!.string
        let content = row["content"]!.string
        let provider: Lyric?
        if content.isEmpty {
            provider = nil
        } else {
            let meta = try JSONDecoder().decode(LyricsMetadata.self, from: Data(row["meta"]!.string.utf8))
            provider = Lyric(content: content, source: row["source"]!.string,
                             format: LyricsFormat(rawValue: row["format"]!.string), credit: meta.credit ?? "")
        }
        return (
            embedded.isEmpty ? nil : Lyric(content: embedded, source: "embedded"),
            provider
        )
    }

    func saveLyrics(_ lyric: Lyric, trackID: String) throws {
        try Task.checkCancellation()
        let now = Self.timestamp()
        let meta = LyricsMetadata(credit: lyric.credit.isEmpty ? nil : lyric.credit)
        let json = String(decoding: try JSONEncoder().encode(meta), as: UTF8.self)
        try database().run("""
            INSERT INTO lyrics(track_id,content,source,format,meta,created_at,updated_at) VALUES (?,?,?,?,?,?,?)
            ON CONFLICT(track_id) DO UPDATE SET content=excluded.content, source=excluded.source,
            format=excluded.format, meta=excluded.meta, updated_at=excluded.updated_at
            """, values: [.text(trackID), .text(lyric.content), .text(lyric.source), .text(lyric.format?.rawValue ?? ""),
                          .text(json), .text(now), .text(now)])
    }

    func localLyricsSettings() throws -> LocalLyricsSettings {
        guard let row = try database().rows("""
            SELECT prefer_local_lyrics,lyrics_subfolder_enabled,lyrics_subfolder_name,
                   lyrics_folder_enabled,lyrics_folder_path,lyrics_folder_bookmark FROM app_settings WHERE id=1
            """).first else { throw LibraryError.invalidSettings }
        let path = row["lyrics_folder_path"]!.string
        let folder = path.isEmpty ? nil : AccessibleFolder(id: "lyrics", path: path, bookmark: row["lyrics_folder_bookmark"]!.data)
        return LocalLyricsSettings(preferLocal: row["prefer_local_lyrics"]!.integer == 1,
                                   subfolderEnabled: row["lyrics_subfolder_enabled"]!.integer == 1,
                                   subfolderName: row["lyrics_subfolder_name"]!.string,
                                   folderEnabled: row["lyrics_folder_enabled"]!.integer == 1, folder: folder)
    }

    func updateLocalLyricsSettings(
        _ update: @Sendable (inout LocalLyricsSettings) throws -> Void
    ) throws -> LocalLyricsSettings {
        try Task.checkCancellation()
        var settings = try localLyricsSettings()
        try update(&settings)
        try database().run("""
            UPDATE app_settings SET prefer_local_lyrics=?,lyrics_subfolder_enabled=?,lyrics_subfolder_name=?,
            lyrics_folder_enabled=?,lyrics_folder_path=?,lyrics_folder_bookmark=? WHERE id=1
            """, values: [.integer(settings.preferLocal ? 1 : 0), .integer(settings.subfolderEnabled ? 1 : 0),
                          .text(settings.subfolderName), .integer(settings.folderEnabled ? 1 : 0),
                          .text(settings.folder?.path ?? ""), settings.folder.map { .blob($0.bookmark) } ?? .null])
        return settings
    }
}
