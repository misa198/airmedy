import XCTest
@testable import Airmedy

@MainActor
final class LyricsControlsAutoHideTests: XCTestCase {
    private final class SleepLog: @unchecked Sendable {
        var durations: [Duration] = []
    }

    func testCollapsesAfterIdleDelay() async {
        let log = SleepLog()
        let autoHide = LyricsControlsAutoHide { log.durations.append($0) }

        await autoHide.run(enabled: true, pressed: false, animation: nil)

        XCTAssertTrue(autoHide.collapsed)
        XCTAssertEqual(log.durations, [LyricsControlsAutoHide.delay])
        XCTAssertEqual(LyricsControlsAutoHide.delay, .seconds(5))
    }

    func testPressedControlsHoldTheTimer() async {
        let log = SleepLog()
        let autoHide = LyricsControlsAutoHide { log.durations.append($0) }

        await autoHide.run(enabled: true, pressed: true, animation: nil)

        XCTAssertFalse(autoHide.collapsed)
        XCTAssertTrue(log.durations.isEmpty)
    }

    func testPausedSceneKeepsCollapsedControlsAndHoldsTheTimer() async {
        let log = SleepLog()
        let autoHide = LyricsControlsAutoHide { log.durations.append($0) }
        await autoHide.run(enabled: true, pressed: false, animation: nil)
        XCTAssertTrue(autoHide.collapsed)

        // Control Center makes the scene inactive; that is not a touch on the controls.
        await autoHide.run(enabled: true, paused: true, pressed: false, animation: nil)
        XCTAssertTrue(autoHide.collapsed)

        autoHide.reveal(animation: nil)
        await autoHide.run(enabled: true, paused: true, pressed: false, animation: nil)
        XCTAssertFalse(autoHide.collapsed)
        XCTAssertEqual(log.durations, [LyricsControlsAutoHide.delay])
    }

    func testCancelledTimerKeepsControlsVisible() async {
        let autoHide = LyricsControlsAutoHide { _ in throw CancellationError() }

        await autoHide.run(enabled: true, pressed: false, animation: nil)

        XCTAssertFalse(autoHide.collapsed)
    }

    func testDisablingAndRevealExpandTheControls() async {
        let autoHide = LyricsControlsAutoHide { _ in }
        await autoHide.run(enabled: true, pressed: false, animation: nil)
        XCTAssertTrue(autoHide.collapsed)

        await autoHide.run(enabled: false, pressed: false, animation: nil)
        XCTAssertFalse(autoHide.collapsed)

        await autoHide.run(enabled: true, pressed: false, animation: nil)
        autoHide.reveal(animation: nil)
        XCTAssertFalse(autoHide.collapsed)
    }

    func testTimedLyricsLayoutIgnoresPanelResizes() {
        // The panel grows from 420 to 640 pt when the controls collapse; the layout must not change.
        XCTAssertEqual(TimedLyricsView.layoutHeight(panel: 420, stable: 874),
                       TimedLyricsView.layoutHeight(panel: 640, stable: 874))
        XCTAssertEqual(TimedLyricsView.layoutHeight(panel: 420, stable: 0), 420)
    }
}
