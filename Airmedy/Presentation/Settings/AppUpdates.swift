import Combine
import Foundation
import Observation
import OSLog
import Sparkle

@MainActor
@Observable
final class AppUpdates {
    private(set) var isAvailable = false
    private(set) var canCheck = false
    private(set) var automaticallyChecks = false

    @ObservationIgnored private var controller: SPUStandardUpdaterController?
    @ObservationIgnored private var observations: Set<AnyCancellable> = []

    func start() {
        let environment = ProcessInfo.processInfo.environment
        guard controller == nil,
              environment["AIRMEDY_UI_TEST_PREFERENCES"] == nil,
              environment["XCTestConfigurationFilePath"] == nil,
              let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
              Data(base64Encoded: key)?.count == 32
        else { return }

        let controller = SPUStandardUpdaterController(
            startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil
        )
        let updater = controller.updater
        do {
            try updater.start()
        } catch {
            Logger(subsystem: "misa198.airmedy", category: "updates").error("Sparkle could not start: \(error.localizedDescription, privacy: .private)")
            return
        }
        self.controller = controller
        isAvailable = true
        updater.publisher(for: \.canCheckForUpdates)
            .sink { [weak self] in self?.canCheck = $0 }
            .store(in: &observations)
        updater.publisher(for: \.automaticallyChecksForUpdates)
            .sink { [weak self] in self?.automaticallyChecks = $0 }
            .store(in: &observations)
    }

    func check() {
        guard canCheck else { return }
        controller?.checkForUpdates(nil)
    }

    func setAutomaticallyChecks(_ enabled: Bool) {
        controller?.updater.automaticallyChecksForUpdates = enabled
    }
}
