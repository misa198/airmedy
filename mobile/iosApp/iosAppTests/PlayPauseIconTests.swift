import XCTest
@testable import Airmedy

final class PlayPauseIconTests: XCTestCase {
    @MainActor
    func testPlayIconStaysVisibleWhilePreparingTheNextTrackPaused() {
        XCTAssertFalse(PlaybackModel.showsPause(for: .paused))
        XCTAssertFalse(PlaybackModel.showsPause(for: .preparing(startPaused: true)))
        XCTAssertTrue(PlaybackModel.showsPause(for: .preparing(startPaused: false)))
        XCTAssertTrue(PlaybackModel.showsPause(for: .playing))
    }

    func testPlayPauseSymbolTransitionMatchesTray() {
        let start = ScalingPlayPauseIcon.appearance(progress: 0)
        XCTAssertEqual(start.play.scale, 1)
        XCTAssertEqual(start.play.opacity, 1)
        XCTAssertEqual(start.pause.scale, 0.52)
        XCTAssertEqual(start.pause.opacity, 0)

        let quarter = ScalingPlayPauseIcon.appearance(progress: 0.25)
        XCTAssertEqual(quarter.play.scale, 0.88, accuracy: 0.0001)
        XCTAssertEqual(quarter.play.opacity, 1)
        XCTAssertEqual(quarter.pause.scale, 0.64, accuracy: 0.0001)
        XCTAssertEqual(quarter.pause.opacity, 0.5)

        let end = ScalingPlayPauseIcon.appearance(progress: 1)
        XCTAssertEqual(end.play.scale, 0.52, accuracy: 0.0001)
        XCTAssertEqual(end.play.opacity, 0)
        XCTAssertEqual(end.pause.scale, 1)
        XCTAssertEqual(end.pause.opacity, 1)
    }
}
