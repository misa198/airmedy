import Foundation
import Observation
import SwiftUI

@MainActor
@Observable
final class LibrarySettingsModel {
    private let service: LibraryService
    private var command: Task<Void, Never>?
    private(set) var snapshot = LibrarySnapshot()
    private(set) var isLoaded = false
    private(set) var pending = false
    var error: Error?
    var busy: Bool { pending || snapshot.busy }

    init(service: LibraryService) { self.service = service }

    func observe() async {
        for await value in await service.updates() {
            if Task.isCancelled { return }
            snapshot = value
            isLoaded = true
        }
    }

    private func perform(_ operation: @escaping @Sendable (LibraryService) async throws -> Void) {
        guard !busy else { return }
        pending = true
        command = Task { [weak self, service] in
            do { try await operation(service) }
            catch is CancellationError {}
            catch { self?.error = error }
            self?.pending = false
            self?.command = nil
        }
    }

    func add(_ url: URL) { perform { try await $0.addFolder(url) } }
    func remove(_ folder: WatchedFolder) { perform { try await $0.removeFolder(folder) } }
    func sync() { perform { await $0.sync() } }
    func optimizeSearch() { perform { await $0.optimizeSearch() } }
    func cancel() { Task { await service.cancel() } }

    func binding<T: Sendable>(_ keyPath: WritableKeyPath<LibrarySettings, T>) -> Binding<T> {
        Binding(get: { self.snapshot.settings[keyPath: keyPath] }, set: { value in
            var settings = self.snapshot.settings
            settings[keyPath: keyPath] = value
            let updated = settings
            self.perform { try await $0.saveSettings(updated) }
        })
    }

    static func message(_ error: Error, locale: Locale = .current) -> String {
        guard let error = error as? LibraryError else { return error.localizedDescription }
        let key: String
        switch error {
        case .busy: key = "library.error.busy"
        case .duplicateFolder: key = "library.error.duplicate"
        case .coveredFolder: key = "library.error.covered"
        case .invalidSettings: key = "library.error.settings"
        case .invalidMetadata: key = "library.error.metadata"
        case .unavailableFolder: key = "library.error.access"
        case .storageClosed: key = "library.error.storage"
        case .missingTrack: key = "library.error.missingTrack"
        }
        return String(localized: String.LocalizationValue(key), locale: locale)
    }

    isolated deinit { command?.cancel() }
}
