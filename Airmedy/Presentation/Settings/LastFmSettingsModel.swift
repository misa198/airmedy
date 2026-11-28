import Foundation
import Observation

@MainActor
@Observable
final class LastFmSettingsModel {
    private let service: LastFmService
    private(set) var status = LastFmStatus()
    private(set) var pending = false
    /// Disconnect failures are local to this window; callback failures arrive through `status`.
    var error: Error?

    init(service: LastFmService) { self.service = service }

    func observe() async {
        for await value in await service.updates() {
            if Task.isCancelled { return }
            status = value
        }
    }

    /// Returns the authorization page to open in the browser, or nil when the flow cannot start.
    func connect() async -> URL? {
        await service.beginAuthorization()
    }

    /// The browser refused the URL: leave the authorizing state instead of waiting forever.
    func abandonAuthorization() {
        Task { [service] in try? await service.disconnect() }
    }

    func disconnect() {
        guard !pending else { return }
        pending = true
        Task { [weak self, service] in
            do { try await service.disconnect() } catch { self?.error = error }
            self?.pending = false
        }
    }

    func dismissFailure() {
        Task { [service] in await service.dismissFailure() }
    }
}
