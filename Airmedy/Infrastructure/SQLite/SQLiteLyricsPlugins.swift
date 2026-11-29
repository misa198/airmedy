import Foundation

extension SQLiteStore: LyricsPluginSettingsRepository {
    func lyricsPluginPreferences() throws -> LyricsPluginPreferences {
        guard let row = try database().rows("SELECT lyrics_providers,lyrics_format_order FROM app_settings WHERE id=1").first else {
            throw LibraryError.invalidSettings
        }
        let decoder = JSONDecoder()
        let formats = try decoder.decode([LyricsFormat].self, from: Data(row["lyrics_format_order"]!.string.utf8))
        // The V8 column default predates the expanded format list.
        let order = formats == [.ttml, .lrc, .plainText] ? LyricsPluginPreferences.defaultFormats
            : LyricsPluginPreferences.completing(formats)
        let preferences = LyricsPluginPreferences(
            providers: try decoder.decode([LyricsProviderPreference].self, from: Data(row["lyrics_providers"]!.string.utf8)),
            formats: order)
        try preferences.validate()
        return preferences
    }

    func saveLyricsPluginPreferences(_ preferences: LyricsPluginPreferences) throws {
        try preferences.validate()
        let encoder = JSONEncoder()
        try database().run("UPDATE app_settings SET lyrics_providers=?, lyrics_format_order=? WHERE id=1", values: [
            .text(String(decoding: try encoder.encode(preferences.providers), as: UTF8.self)),
            .text(String(decoding: try encoder.encode(preferences.formats), as: UTF8.self)),
        ])
    }
}
