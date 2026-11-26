import Foundation
import Observation

/// Settings › Integrations › Lyrics state (desktop `LyricsPluginsSettings.vue`). Reorders and
/// toggles apply locally first, then save; a failed save reloads the persisted order.
@MainActor
@Observable
final class LyricsPluginsSettingsModel {
    private let service: LyricsPluginService
    private(set) var preferences: LyricsPluginPreferences?
    private(set) var plugins: [String: LyricsPlugin] = [:]
    private(set) var saving = false
    /// Failure detail shown below the provider list.
    var error: String?

    init(service: LyricsPluginService) { self.service = service }

    var providers: [LyricsProviderPreference] { preferences?.providers ?? [] }
    var formats: [LyricsFormat] { preferences?.formats ?? [] }

    func plugin(_ id: String) -> LyricsPlugin? { plugins[id] }

    func name(_ id: String) -> String {
        lyricsProviderDisplayName(id, manifestName: plugins[id]?.name)
    }

    func load() async {
        do {
            let preferences = try await service.preferences()
            let list = try await service.list()
            self.preferences = preferences
            plugins = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
    }

    func setEnabled(_ id: String, _ enabled: Bool) {
        guard var value = preferences, let index = value.providers.firstIndex(where: { $0.id == id }) else { return }
        value.providers[index].enabled = enabled
        save(value)
    }

    func moveProvider(_ id: String, to destination: Int) {
        guard var value = preferences, let source = value.providers.firstIndex(where: { $0.id == id }) else { return }
        let target = min(max(destination, 0), value.providers.count - 1)
        guard source != target else { return }
        value.providers.insert(value.providers.remove(at: source), at: target)
        save(value)
    }

    func moveFormat(_ format: LyricsFormat, to destination: Int) {
        guard var value = preferences, let source = value.formats.firstIndex(of: format) else { return }
        let target = min(max(destination, 0), value.formats.count - 1)
        guard source != target else { return }
        value.formats.insert(value.formats.remove(at: source), at: target)
        save(value)
    }

    func install(_ archive: URL) {
        perform { [service] in
            let scoped = archive.startAccessingSecurityScopedResource()
            defer { if scoped { archive.stopAccessingSecurityScopedResource() } }
            try await service.install(archive: archive)
        }
    }

    func remove(_ id: String) {
        perform { [service] in try await service.remove(id: id) }
    }

    private func save(_ value: LyricsPluginPreferences) {
        guard !saving else { return }
        preferences = value
        perform { [service] in try await service.update(value) }
    }

    private func perform(_ action: @escaping @Sendable () async throws -> Void) {
        guard !saving else { return }
        saving = true
        error = nil
        Task { [weak self] in
            do {
                try await action()
            } catch {
                self?.error = error.localizedDescription
            }
            await self?.load()
            self?.saving = false
        }
    }
}
