import XCTest
@testable import Airmedy

@MainActor
final class LibrarySyncContinuationTests: XCTestCase {
    private final class FakeTask: ContinuedSyncTask {
        var reports: [(completed: Int, total: Int, subtitle: String)] = []
        var finished: [Bool] = []

        func report(completed: Int, total: Int, title: String, subtitle: String) {
            reports.append((completed, total, subtitle))
        }

        func finish(success: Bool) { finished.append(success) }
    }

    private final class FakeScheduler: ContinuedSyncScheduler {
        struct Submission {
            let identifier: String
            let launch: @MainActor (ContinuedSyncTask) -> Void
            let expire: @MainActor () -> Void
        }

        var submissions: [Submission] = []
        var error: Error?

        func submit(identifier: String, title: String, subtitle: String,
                    launch: @escaping @MainActor (ContinuedSyncTask) -> Void,
                    expire: @escaping @MainActor () -> Void) throws {
            if let error { throw error }
            submissions.append(Submission(identifier: identifier, launch: launch, expire: expire))
        }
    }

    private struct Refused: Error {}

    private var scheduler: FakeScheduler!
    private var continuation: LibrarySyncContinuation!

    override func setUp() {
        super.setUp()
        scheduler = FakeScheduler()
        continuation = LibrarySyncContinuation(scheduler: scheduler, identifierPrefix: "test.librarysync.",
                                               title: { "Syncing" }, preparingSubtitle: { "Preparing" })
    }

    func testForegroundTransferSubmitsAUniquePermittedIdentifier() {
        _ = continuation.begin(appActive: true)
        _ = continuation.begin(appActive: true)
        XCTAssertEqual(scheduler.submissions.count, 2)
        XCTAssertTrue(scheduler.submissions.allSatisfy { $0.identifier.hasPrefix("test.librarysync.") })
        XCTAssertNotEqual(scheduler.submissions[0].identifier, scheduler.submissions[1].identifier)
    }

    func testBackgroundTransferDoesNotSubmit() {
        let token = continuation.begin(appActive: false)
        XCTAssertTrue(scheduler.submissions.isEmpty)
        XCTAssertFalse(continuation.isActive)
        continuation.end(token, success: true)
    }

    func testRefusedRequestLeavesTransferWithoutContinuation() {
        scheduler.error = Refused()
        _ = continuation.begin(appActive: true)
        XCTAssertFalse(continuation.isActive)
    }

    func testProgressReachesTheLaunchedTaskAndCompletionFinishesIt() {
        let token = continuation.begin(appActive: true)
        let task = FakeTask()
        scheduler.submissions[0].launch(task)
        XCTAssertEqual(task.reports.last?.subtitle, "Preparing")

        continuation.report(token, completed: 3, total: 10)
        XCTAssertEqual(task.reports.last?.completed, 3)
        XCTAssertEqual(task.reports.last?.total, 10)
        XCTAssertEqual(task.reports.last?.subtitle, LibrarySyncContinuation.percentText(completed: 3, total: 10))

        continuation.end(token, success: true)
        XCTAssertEqual(task.finished, [true])
        XCTAssertFalse(continuation.isActive)
    }

    func testPercentTextRoundsAndClamps() {
        let percent = { (value: Double) in value.formatted(.percent.precision(.fractionLength(0))) }
        XCTAssertEqual(LibrarySyncContinuation.percentText(completed: 1, total: 3), percent(0.33))
        XCTAssertEqual(LibrarySyncContinuation.percentText(completed: 12, total: 10), percent(1))
        XCTAssertEqual(LibrarySyncContinuation.percentText(completed: 0, total: 0), percent(0))
    }

    func testLateLaunchReplaysProgressAlreadyReported() {
        let token = continuation.begin(appActive: true)
        continuation.report(token, completed: 4, total: 8)
        let task = FakeTask()
        scheduler.submissions[0].launch(task)
        XCTAssertEqual(task.reports.last?.subtitle, LibrarySyncContinuation.percentText(completed: 4, total: 8))
    }

    func testLaunchAfterTransferEndedFinishesTheTaskImmediately() {
        let token = continuation.begin(appActive: true)
        continuation.end(token, success: true)
        let task = FakeTask()
        scheduler.submissions[0].launch(task)
        XCTAssertEqual(task.finished, [false])
        XCTAssertTrue(task.reports.isEmpty)
    }

    func testExpirationFinishesTheTaskAndNotifiesTheOwnerOnce() {
        var expired: [LibrarySyncContinuation.Token] = []
        continuation.onExpire = { expired.append($0) }
        let token = continuation.begin(appActive: true)
        let task = FakeTask()
        scheduler.submissions[0].launch(task)

        scheduler.submissions[0].expire()
        XCTAssertEqual(expired, [token])
        XCTAssertEqual(task.finished, [false])

        // The cancelled transfer ending afterwards must not finish the task twice.
        continuation.end(token, success: false)
        scheduler.submissions[0].expire()
        XCTAssertEqual(task.finished, [false])
        XCTAssertEqual(expired.count, 1)
    }

    func testNewTransferEndsThePreviousOneAndIgnoresItsLateCallbacks() {
        var expired: [LibrarySyncContinuation.Token] = []
        continuation.onExpire = { expired.append($0) }
        let first = continuation.begin(appActive: true)
        let firstTask = FakeTask()
        scheduler.submissions[0].launch(firstTask)

        let second = continuation.begin(appActive: true)
        XCTAssertEqual(firstTask.finished, [false])
        let secondTask = FakeTask()
        scheduler.submissions[1].launch(secondTask)

        // The superseded transfer winds down after its successor started.
        continuation.report(first, completed: 9, total: 9)
        continuation.end(first, success: true)
        scheduler.submissions[0].expire()
        XCTAssertTrue(secondTask.finished.isEmpty)
        XCTAssertTrue(expired.isEmpty)
        XCTAssertFalse(secondTask.reports.contains { $0.completed == 9 })

        continuation.end(second, success: true)
        XCTAssertEqual(secondTask.finished, [true])
    }
}
