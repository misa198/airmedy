import Foundation
import XCTest
@testable import Airmedy

final class MiniPlayerSwipeTests: XCTestCase {
    func testMetadataSwipeSelectsDirectionAndAcceptsQuickFlicks() throws {
        var swipe = try XCTUnwrap(MiniPlayerSwipe(translation: CGSize(width: -12, height: 2)))
        XCTAssertEqual(swipe.action(at: -32, horizontalVelocity: 0), .next)
        XCTAssertEqual(swipe.action(at: 20, horizontalVelocity: 1_200), .previous)
        XCTAssertNil(swipe.action(at: 20, horizontalVelocity: 200))

        swipe.distance = 90
        XCTAssertEqual(swipe.metadataOffset, 40)
    }

    func testVerticalSwipeIgnoresHorizontalDrift() throws {
        for height in [-12.0, 12.0] {
            var swipe = try XCTUnwrap(MiniPlayerSwipe(translation: CGSize(width: 2, height: height)))
            swipe.distance = 60
            XCTAssertEqual(swipe.metadataOffset, 0)
            XCTAssertNil(swipe.action(at: 60, horizontalVelocity: 1_500))
        }
    }

    func testCancelledSwipeResetsAndDiscardsTheRelease() throws {
        var swipe = try XCTUnwrap(MiniPlayerSwipe(translation: CGSize(width: -40, height: 2)))
        XCTAssertEqual(swipe.metadataOffset, -40)
        swipe.cancel()
        XCTAssertEqual(swipe.metadataOffset, 0)
        XCTAssertNil(swipe.action(at: -80, horizontalVelocity: 0))
    }

    func testMetadataReturnsFromWhereTheFingerWasReleased() throws {
        let swipe = try XCTUnwrap(MiniPlayerSwipe(translation: CGSize(width: 12, height: 2)))
        let release = swipe.release(at: -36, horizontalVelocity: 0)
        XCTAssertEqual(release.action, .next)
        XCTAssertEqual(release.offset, -36)

        let start = Date(timeIntervalSinceReferenceDate: 1)
        let motion = FullScreenPlayerMetadataReturn(origin: release.offset, start: start)
        XCTAssertEqual(motion.offset(at: start), -36)
        XCTAssertGreaterThan(motion.offset(at: start.addingTimeInterval(0.15)), -36)
        XCTAssertEqual(motion.offset(at: start.addingTimeInterval(0.3)), 0, accuracy: 0.001)
    }

    func testShortDragStillHasAnOffsetToReturnFrom() throws {
        let swipe = try XCTUnwrap(MiniPlayerSwipe(translation: CGSize(width: 12, height: 2)))
        let release = swipe.release(at: 20, horizontalVelocity: 0)
        XCTAssertNil(release.action)
        XCTAssertEqual(release.offset, 20)
    }
}
