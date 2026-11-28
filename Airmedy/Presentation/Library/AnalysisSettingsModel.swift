import Foundation
import Observation

@MainActor
@Observable
final class AnalysisSettingsModel {
    private let service: AnalysisService
    private(set) var progress = AnalysisProgress()
    private(set) var settings = AnalysisSettings(enabled: false, workers: 2, moodVersion: 0, generation: 0, percentileGeneration: -1)
    private(set) var failures: [AnalysisFailure] = []
    private(set) var maxWorkers = 1
    private(set) var isLoaded = false
    var workerChoice = 2.0
    var error: String?
    var busy = false

    init(service: AnalysisService) { self.service = service }

    func observe() async {
        maxWorkers = await service.maxWorkers
        settings = await service.currentSettings()
        workerChoice = Double(min(max(settings.workers, 1), maxWorkers))
        do { failures = try await service.failures() } catch { self.error = error.localizedDescription }
        if Task.isCancelled { return }
        isLoaded = true
        for await update in await service.updates() {
            if Task.isCancelled { return }
            progress = update
            if let message = update.error { error = message }
            do { failures = try await service.failures() } catch { self.error = error.localizedDescription }
        }
    }

    func setEnabled(_ enabled: Bool) { command { try await $0.setEnabled(enabled) } }
    func saveWorkerChoice() { command { try await $0.setWorkerCount(Int(self.workerChoice)) } }
    func retry() { command { try await $0.retryFailures() } }

    private func command(_ operation: @escaping (AnalysisService) async throws -> Void) {
        guard !busy else { return }
        busy = true
        Task { [weak self, service] in
            do {
                try await operation(service)
                self?.settings = await service.currentSettings()
                self?.failures = try await service.failures()
            } catch { self?.error = error.localizedDescription }
            self?.busy = false
        }
    }
}
