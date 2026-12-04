import Foundation
import Observation
import OSLog
import SharedLogic

/// A newer iOS release to announce.
struct PendingAppUpdate: Identifiable, Equatable {
    let version: String
    let notes: String
    let releaseURL: URL

    var id: String { version }
}

/// The startup update notice (Android `AppUpdateViewModel`): one check per app session; a
/// release is recorded as shown before it is presented, and failures are logged and retried next
/// session.
@MainActor
@Observable
final class AppUpdateModel {
    nonisolated private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "me.misa198.airmedy", category: "update")

    @ObservationIgnored private let checker: CheckForAppUpdate
    @ObservationIgnored private let installedVersion: String
    @ObservationIgnored private let logFailure: (any Error) -> Void
    @ObservationIgnored private var task: Task<Void, Never>?
    var pending: PendingAppUpdate?

    init(checker: CheckForAppUpdate, installedVersion: String,
         logFailure: @escaping (any Error) -> Void = { AppUpdateModel.logger.warning("Update check failed: \($0.localizedDescription, privacy: .public)") }) {
        self.checker = checker
        self.installedVersion = installedVersion
        self.logFailure = logFailure
    }

    convenience init(bundle: Bundle = .main) {
        self.init(
            checker: CheckForAppUpdate(releases: GitHubAppReleaseSource(), notices: UpdateNoticeDefaults(), channel: .ios),
            installedVersion: bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
    }

    /// Starts the session's only check; later calls keep the running check or pending notice.
    func checkOnce() {
        guard task == nil else { return }
        task = Task { [checker, installedVersion] in
            do {
                guard let update = try await checker.check(installedVersion: installedVersion),
                      let url = URL(string: update.releaseUrl) else { return }
                guard try await checker.markShown(update: update).boolValue, !Task.isCancelled else { return }
                pending = PendingAppUpdate(version: update.version, notes: update.notes, releaseURL: url)
            } catch is CancellationError {
            } catch {
                logFailure(error)
            }
        }
    }

    /// Hides the notice; the version stays recorded as shown.
    func dismiss() {
        pending = nil
    }
}
