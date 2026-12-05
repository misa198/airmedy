import BackgroundTasks
import Foundation

/// A running continued-processing task as the continuation drives it.
protocol ContinuedSyncTask: AnyObject {
    func report(completed: Int, total: Int, title: String, subtitle: String)
    func finish(success: Bool)
}

/// Submits continued-processing requests. `launch` delivers the running task; `expire` fires when
/// iOS or the user stops it. Both are delivered on the main actor.
protocol ContinuedSyncScheduler {
    @MainActor func submit(identifier: String, title: String, subtitle: String,
                launch: @escaping @MainActor (ContinuedSyncTask) -> Void,
                expire: @escaping @MainActor () -> Void) throws
}

/// Keeps a library transfer that started while Airmedy was visible running after the screen
/// locks or the user switches apps.
///
/// Each transfer submits one `BGContinuedProcessingTask` while the app is active. iOS shows its
/// progress and may still stop it under resource pressure or when the user cancels it; `onExpire`
/// then cancels the transfer so it ends as an interrupted sync. A transfer that starts in the
/// background, or a request iOS refuses, keeps only the short UIKit background time.
@MainActor
final class LibrarySyncContinuation {
    /// Identifies one transfer, so a superseded transfer cannot end or update its successor.
    struct Token: Equatable {
        fileprivate let id = UUID()
    }

    private struct Run {
        let token: Token
        let identifier: String
        var task: ContinuedSyncTask?
        var completed = 0
        var total = 0
    }

    private let scheduler: ContinuedSyncScheduler
    private let identifierPrefix: String
    private let title: () -> String
    private let preparingSubtitle: () -> String
    private var run: Run?

    /// Called with the transfer's token when iOS or the user stops its continued task.
    var onExpire: ((Token) -> Void)?

    init(scheduler: ContinuedSyncScheduler = SystemContinuedSyncScheduler(),
         identifierPrefix: String = LibrarySyncContinuation.identifierPrefix,
         title: @escaping () -> String = { String(localized: "sync_progress_syncing") },
         preparingSubtitle: @escaping () -> String = { String(localized: "sync_progress_connecting") }) {
        self.scheduler = scheduler
        self.identifierPrefix = identifierPrefix
        self.title = title
        self.preparingSubtitle = preparingSubtitle
    }

    /// Matches the `BGTaskSchedulerPermittedIdentifiers` wildcard in Info.plist.
    nonisolated static var identifierPrefix: String {
        "\(Bundle.main.bundleIdentifier ?? "me.misa198.airmedy").librarysync."
    }

    var isActive: Bool { run != nil }

    /// Starts continued processing for a new transfer and ends any previous one. iOS accepts the
    /// request only while the app is in the foreground; otherwise the transfer runs without it.
    func begin(appActive: Bool) -> Token {
        if let current = run { end(current.token, success: false) }
        let token = Token()
        guard appActive else { return token }
        let identifier = identifierPrefix + token.id.uuidString
        run = Run(token: token, identifier: identifier)
        do {
            try scheduler.submit(identifier: identifier, title: title(), subtitle: preparingSubtitle(),
                                 launch: { [weak self] task in self?.launched(task, token: token) },
                                 expire: { [weak self] in self?.expired(token: token) })
        } catch {
            if run?.token == token { run = nil }
            Log.sync.notice("Continued processing unavailable for library sync: \(String(describing: error), privacy: .public)")
        }
        return token
    }

    func report(_ token: Token, completed: Int, total: Int) {
        guard var current = run, current.token == token else { return }
        current.completed = completed
        current.total = total
        run = current
        publish(current)
    }

    /// Ends the transfer's continued task, if it still owns one.
    func end(_ token: Token, success: Bool) {
        guard let current = run, current.token == token else { return }
        run = nil
        current.task?.finish(success: success)
    }

    private func launched(_ task: ContinuedSyncTask, token: Token) {
        guard var current = run, current.token == token else {
            // The transfer ended before iOS started the task.
            task.finish(success: false)
            return
        }
        current.task = task
        run = current
        publish(current)
    }

    private func expired(token: Token) {
        guard let current = run, current.token == token else { return }
        Log.sync.notice("iOS stopped the library sync background task")
        run = nil
        current.task?.finish(success: false)
        onExpire?(token)
    }

    /// Whole-percent progress in the current locale, such as "42%".
    nonisolated static func percentText(completed: Int, total: Int) -> String {
        let fraction = total > 0 ? Double(min(completed, total)) / Double(total) : 0
        return fraction.formatted(.percent.precision(.fractionLength(0)))
    }

    private func publish(_ current: Run) {
        let subtitle = current.total > 0 ? Self.percentText(completed: current.completed, total: current.total) : preparingSubtitle()
        current.task?.report(completed: current.completed, total: current.total, title: title(), subtitle: subtitle)
    }
}

// MARK: BackgroundTasks adapter

enum ContinuedSyncError: Error {
    case registrationRejected
}

struct SystemContinuedSyncScheduler: ContinuedSyncScheduler {
    @MainActor func submit(identifier: String, title: String, subtitle: String,
                launch: @escaping @MainActor (ContinuedSyncTask) -> Void,
                expire: @escaping @MainActor () -> Void) throws {
        // Continued-processing handlers are registered per request, for its unique identifier.
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
            guard let task = task as? BGContinuedProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }
            let handle = SystemContinuedSyncTask(task)
            task.expirationHandler = { DispatchQueue.main.async { expire() } }
            MainActor.assumeIsolated { launch(handle) }
        }
        guard registered else { throw ContinuedSyncError.registrationRejected }
        let request = BGContinuedProcessingTaskRequest(identifier: identifier, title: title, subtitle: subtitle)
        // Run now or not at all: a queued request could start after the transfer has finished.
        request.strategy = .fail
        try BGTaskScheduler.shared.submit(request)
    }
}

final class SystemContinuedSyncTask: ContinuedSyncTask {
    private let task: BGContinuedProcessingTask
    private var finished = false
    private let lock = NSLock()

    init(_ task: BGContinuedProcessingTask) { self.task = task }

    func report(completed: Int, total: Int, title: String, subtitle: String) {
        // An unknown total stays indeterminate; iOS still sees the task as alive.
        task.progress.totalUnitCount = total > 0 ? Int64(total) : -1
        task.progress.completedUnitCount = total > 0 ? Int64(min(completed, total)) : 0
        // The system UI would otherwise describe asset counts; show the same percentage instead.
        task.progress.localizedAdditionalDescription = subtitle
        task.updateTitle(title, subtitle: subtitle)
    }

    func finish(success: Bool) {
        lock.lock()
        let alreadyFinished = finished
        finished = true
        lock.unlock()
        guard !alreadyFinished else { return }
        task.setTaskCompleted(success: success)
    }
}
