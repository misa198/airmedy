import Foundation

/// A lyrics source (desktop `domain.LyricsProvider`). An empty array is a clean miss; failures throw.
nonisolated protocol LyricsProvider: Sendable {
    var id: String { get }
    /// Variants of one matching song, at most one per format.
    func fetch(_ track: LyricsTrackQuery) async throws -> [LyricsSearchResult]
    func search(title: String, artist: String, duration: Int, isrc: String) async throws -> [LyricsSearchResult]
}

nonisolated struct LyricsPluginInspection: Sendable {
    var plugin: LyricsPlugin
    /// Nil when the plugin is missing or invalid; `plugin.error` explains why.
    var provider: (any LyricsProvider)?
}

/// Bundled and installed plugin files (desktop `domain.LyricsPluginStore`). Each inspection
/// revalidates the files and returns an immutable provider snapshot.
nonisolated protocol LyricsPluginStore: Sendable {
    func inspect(id: String) async -> LyricsPluginInspection
    /// Validates and atomically installs a plugin ZIP; returns its ID.
    func install(archive: URL) async throws -> String
    func remove(id: String) async throws
}

nonisolated protocol LyricsPluginSettingsRepository: Sendable {
    func lyricsPluginPreferences() async throws -> LyricsPluginPreferences
    func saveLyricsPluginPreferences(_ preferences: LyricsPluginPreferences) async throws
}
