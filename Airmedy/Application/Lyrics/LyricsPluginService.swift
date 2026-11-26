import Foundation

/// Plugin management and provider preferences (desktop `app/lyrics.PluginService` plus the
/// lyrics fields of `appsettings`). Operations run one at a time, like the desktop mutex, so an
/// install cannot interleave with a preference save.
actor LyricsPluginService {
    private let store: any LyricsPluginStore
    private let settings: any LyricsPluginSettingsRepository
    private var tail: Task<Void, Never>?

    init(store: any LyricsPluginStore, settings: any LyricsPluginSettingsRepository) {
        self.store = store
        self.settings = settings
    }

    func preferences() async throws -> LyricsPluginPreferences {
        try await serialized { [settings] in try await settings.lyricsPluginPreferences() }
    }

    /// Plugins in provider-priority order, including missing or invalid installed entries.
    func list() async throws -> [LyricsPlugin] {
        try await serialized { [store, settings] in
            var plugins: [LyricsPlugin] = []
            for preference in try await settings.lyricsPluginPreferences().providers {
                try Task.checkCancellation()
                plugins.append(await store.inspect(id: preference.id).plugin)
            }
            return plugins
        }
    }

    func update(_ preferences: LyricsPluginPreferences) async throws {
        try preferences.validate()
        try await serialized { [settings] in try await settings.saveLyricsPluginPreferences(preferences) }
    }

    /// A reinstalled ID keeps its previous enablement and position; a new ID is appended enabled.
    func install(archive: URL) async throws {
        try await serialized { [store, settings] in
            var preferences = try await settings.lyricsPluginPreferences()
            let id = try await store.install(archive: archive)
            guard !preferences.providers.contains(where: { $0.id == id }) else { return }
            preferences.providers.append(LyricsProviderPreference(id: id, enabled: true))
            do {
                try await settings.saveLyricsPluginPreferences(preferences)
            } catch {
                // Do not leave an installed plugin that no preference references.
                let cleanup: Error?
                do { try await store.remove(id: id); cleanup = nil } catch let failure { cleanup = failure }
                let detail = [error, cleanup].compactMap { $0?.localizedDescription }.joined(separator: "; ")
                throw LyricsPluginError("save installed plugin: \(detail)")
            }
        }
    }

    /// Removes files first; cached lyrics are unaffected.
    func remove(id: String) async throws {
        try await serialized { [store, settings] in
            var preferences = try await settings.lyricsPluginPreferences()
            try await store.remove(id: id)
            preferences.providers.removeAll { $0.id == id }
            try await settings.saveLyricsPluginPreferences(preferences)
        }
    }

    private func serialized<T: Sendable>(_ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let previous = tail
        let task = Task<T, Error> {
            await previous?.value
            try Task.checkCancellation()
            return try await work()
        }
        tail = Task { _ = try? await task.value }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }
}
