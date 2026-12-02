import XCTest
@testable import Airmedy

final class PlaybackStallMonitorTests: XCTestCase {
    private let tick: Int64 = 250

    /// Feeds one observation per tick from `start` until `end` (inclusive) at a fixed position.
    private func observeStill(_ monitor: inout PlaybackStallMonitor, position: Double, from start: Int64,
                              through end: Int64) -> [PlaybackStallMonitor.Action] {
        stride(from: start, through: end, by: Int(tick)).map { monitor.observe(position: position, at: $0) }
    }

    func testAdvancingPlaybackNeverStalls() {
        var monitor = PlaybackStallMonitor()
        monitor.begin(at: 0)
        for step in 1...40 {
            XCTAssertEqual(monitor.observe(position: Double(step) * 0.25, at: Int64(step) * tick), .none)
        }
        XCTAssertFalse(monitor.isStalled(at: 40 * tick))
    }

    func testFrozenPositionRestartsOnceThenReloadsPaused() {
        var monitor = PlaybackStallMonitor()
        monitor.begin(at: 0)
        let first = observeStill(&monitor, position: 12, from: tick, through: PlaybackStallMonitor.stallMs)
        XCTAssertEqual(first.last, .restart)
        XCTAssertTrue(first.dropLast().allSatisfy { $0 == .none })

        // The rebuilt engine renders nothing either: stop retrying and leave it paused.
        let restartedAt = PlaybackStallMonitor.stallMs
        monitor.begin(at: restartedAt)
        let second = observeStill(&monitor, position: 12, from: restartedAt + tick,
                                  through: restartedAt + PlaybackStallMonitor.stallMs)
        XCTAssertEqual(second.last, .reloadPaused)
    }

    func testProgressAfterRestartAllowsAnotherRestart() {
        var monitor = PlaybackStallMonitor()
        monitor.begin(at: 0)
        XCTAssertEqual(observeStill(&monitor, position: 5, from: tick, through: 2_000).last, .restart)
        monitor.begin(at: 2_000)
        _ = monitor.observe(position: 5, at: 2_250)
        XCTAssertEqual(monitor.observe(position: 5.25, at: 2_500), .none)
        XCTAssertEqual(observeStill(&monitor, position: 5.25, from: 2_750, through: 4_500).last, .restart)
    }

    func testSuspendedProcessReloadsPausedOnTheFirstTick() {
        var monitor = PlaybackStallMonitor()
        monitor.begin(at: 0)
        XCTAssertEqual(monitor.observe(position: 30, at: tick), .none)
        // No ticks ran for an hour: the process was suspended in silence.
        XCTAssertEqual(monitor.observe(position: 30, at: 3_600_000), .reloadPaused)
    }

    func testSuspensionRightAfterBeginReloadsPaused() {
        var monitor = PlaybackStallMonitor()
        monitor.begin(at: 0)
        XCTAssertEqual(monitor.observe(position: 30, at: 3_600_000), .reloadPaused)
    }

    func testStalledReportsAfterTheThreshold() {
        var monitor = PlaybackStallMonitor()
        monitor.begin(at: 1_000)
        XCTAssertFalse(monitor.isStalled(at: 1_000 + PlaybackStallMonitor.stallMs - 1))
        XCTAssertTrue(monitor.isStalled(at: 1_000 + PlaybackStallMonitor.stallMs))
    }
}
