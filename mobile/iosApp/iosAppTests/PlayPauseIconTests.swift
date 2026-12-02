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

    func testPlayPauseCrossfadesWhileBothSymbolsScale() {
        let start = ScalingPlayPauseIcon.appearance(progress: 0)
        XCTAssertEqual(start.play.scale, 1)
        XCTAssertEqual(start.play.opacity, 1)
        XCTAssertEqual(start.pause.scale, 0.52)
        XCTAssertEqual(start.pause.opacity, 0)

        let quarter = ScalingPlayPauseIcon.appearance(progress: 0.25)
        XCTAssertEqual(quarter.play.scale, 0.88, accuracy: 0.0001)
        XCTAssertEqual(quarter.play.opacity, 0.75)
        XCTAssertEqual(quarter.pause.scale, 0.64, accuracy: 0.0001)
        XCTAssertEqual(quarter.pause.opacity, 0.25)

        let end = ScalingPlayPauseIcon.appearance(progress: 1)
        XCTAssertEqual(end.play.scale, 0.52, accuracy: 0.0001)
        XCTAssertEqual(end.play.opacity, 0)
        XCTAssertEqual(end.pause.scale, 1)
        XCTAssertEqual(end.pause.opacity, 1)
    }

    func testTransportReleaseExpandsAndFadesRipple() {
        for control in [TransportTapStyle.Control.playPause, .previous, .next] {
            let start = TransportTapStyle.Release(control: control, iconSize: 30, progress: 0)
            let end = TransportTapStyle.Release(control: control, iconSize: 30, progress: 1)
            XCTAssertGreaterThan(end.rippleDiameter, start.rippleDiameter)
            XCTAssertGreaterThan(start.rippleOpacity, 0)
            XCTAssertEqual(end.rippleOpacity, 0)
        }
    }

    func testRippleDiameterFollowsTheIconSize() {
        let miniPlayer = TransportTapStyle.Release(control: .playPause, iconSize: 22, progress: 1)
        let fullScreen = TransportTapStyle.Release(control: .playPause, iconSize: 44, progress: 1)
        XCTAssertLessThan(miniPlayer.rippleDiameter, fullScreen.rippleDiameter)
    }

    func testExpandedMiniPlayerTransportFitsNarrowerTapTargets() {
        XCTAssertTrue(TransportTapStyle.containsTap(at: CGPoint(x: 37, y: 43), width: 38))
        XCTAssertFalse(TransportTapStyle.containsTap(at: CGPoint(x: 39, y: 22), width: 38))
    }

    func testSkipReleaseBringsInTheNewGlyphFromTheOppositeSide() {
        let next = TransportTapStyle.Release(control: .next, iconSize: 30, progress: 0.5)
        let previous = TransportTapStyle.Release(control: .previous, iconSize: 30, progress: 0.5)
        XCTAssertLessThan(next.incomingOffset, 0)
        XCTAssertEqual(previous.incomingOffset, -next.incomingOffset)
        XCTAssertGreaterThan(next.incomingProgress, 0)

        let end = TransportTapStyle.Release(control: .next, iconSize: 30, progress: 1)
        XCTAssertEqual(end.outgoingOpacity, 0)
        XCTAssertEqual(end.incomingProgress, 1)
        XCTAssertEqual(end.incomingOffset, 0)
    }
}
