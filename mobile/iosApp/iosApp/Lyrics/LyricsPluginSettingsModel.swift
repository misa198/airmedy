import Foundation
import Observation
import SharedLogic

/// Lyrics plugin settings state, mirroring Android's `LyricsPluginSettingsViewModel`: one
/// operation at a time, optimistic preference previews and recoverable load, save and install
/// failures. The shared `LyricsPluginService` owns validation and persistence.
@MainActor
@Observable
final class LyricsPluginSettingsModel {
    enum Failure: Equatable {
        case load
        case save
        case install
    }

    enum Action: Equatable {
        case reload
        case dismissInstallError
        case toggleProvider(id: String, enabled: Bool)
        case moveProvider(id: String, to: Int)
        case moveFormat(LyricsFormat, to: Int)
        case removeProvider(id: String)
    }

    private(set) var preferences: LyricsPluginPreferences?
    private(set) var providers: [String: LyricsPluginInfo] = [:]
    private(set) var busy = false
    private(set) var failure: Failure?

    private let service: LyricsPluginService

    init(service: LyricsPluginService) {
        self.service = service
    }

    func dispatch(_ action: Action) {
        guard !busy else { return }
        switch action {
        case .dismissInstallError:
            if failure == .install { failure = nil }
        case .reload:
            run(.load) { [service] in try await Self.load(service) }
        case let .removeProvider(id):
            guard let preferences, !LyricsPluginPreferences.companion.bundledIds.contains(id),
                  preferences.providers.contains(where: { $0.id == id }) else { return }
            run(.save) { [service] in
                try await service.remove(id: id)
                return try await Self.load(service)
            }
        case .toggleProvider, .moveProvider, .moveFormat:
            guard let current = preferences else { return }
            let preview = Self.applying(action, to: current)
            guard preview != current else { return }
            preferences = preview
            run(.save, restoring: current) { [service, providers] in
                let saved = try await service.updatePreferences(update: { Self.applying(action, to: $0) })
                return (saved, providers)
            }
        }
    }

    /// Reads a ZIP the user picked and installs it.
    func install(_ readArchive: @escaping @Sendable () async throws -> Data) {
        guard !busy else { return }
        run(.install) { [service] in
            let archive = try await readArchive()
            _ = try await service.install(archive: archive.kotlinBytes)
            return try await Self.load(service)
        }
    }

    private func run(_ kind: Failure, restoring previous: LyricsPluginPreferences? = nil,
                     _ operation: @escaping () async throws -> (LyricsPluginPreferences, [String: LyricsPluginInfo])) {
        let fallback = previous ?? preferences
        busy = true
        failure = nil
        Task {
            do {
                let (preferences, providers) = try await operation()
                self.preferences = preferences
                self.providers = providers
            } catch {
                self.preferences = fallback
                failure = kind
            }
            busy = false
        }
    }

    private static func load(_ service: LyricsPluginService) async throws -> (LyricsPluginPreferences, [String: LyricsPluginInfo]) {
        let providers = try await service.list()
        let preferences = try await service.preferences()
        return (preferences, Dictionary(providers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }))
    }

    nonisolated static func applying(_ action: Action, to preferences: LyricsPluginPreferences) -> LyricsPluginPreferences {
        switch action {
        case let .toggleProvider(id, enabled):
            return LyricsPluginPreferences(
                providers: preferences.providers.map { $0.id == id ? LyricsProviderPreference(id: $0.id, enabled: enabled) : $0 },
                formats: preferences.formats)
        case let .moveProvider(id, to):
            guard let from = preferences.providers.firstIndex(where: { $0.id == id }) else { return preferences }
            return LyricsPluginPreferences(providers: moved(preferences.providers, from: from, to: to), formats: preferences.formats)
        case let .moveFormat(format, to):
            guard let from = preferences.formats.firstIndex(of: format) else { return preferences }
            return LyricsPluginPreferences(providers: preferences.providers, formats: moved(preferences.formats, from: from, to: to))
        case .reload, .dismissInstallError, .removeProvider:
            return preferences
        }
    }

    private nonisolated static func moved<T>(_ items: [T], from: Int, to: Int) -> [T] {
        guard items.indices.contains(from), items.indices.contains(to), from != to else { return items }
        var result = items
        result.insert(result.remove(at: from), at: to)
        return result
    }
}

/// Where the player takes lyrics from first, stored under Android's `preferred_source` values.
enum LyricsSourceOption: String, CaseIterable, Identifiable, Sendable {
    case desktop
    case autoFetch = "auto_fetch"

    var id: Self { self }

    var title: LocalizedStringResource {
        switch self {
        case .desktop: "lyrics_source_desktop"
        case .autoFetch: "lyrics_source_auto_fetch"
        }
    }
}

@MainActor
@Observable
final class LyricsPreferences {
    static let preferredSourceKey = "lyrics_preferred_source"

    private let defaults: UserDefaults

    var preferredSource: LyricsSourceOption {
        didSet { defaults.set(preferredSource.rawValue, forKey: Self.preferredSourceKey) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        preferredSource = defaults.string(forKey: Self.preferredSourceKey).flatMap(LyricsSourceOption.init(rawValue:)) ?? .desktop
    }
}
