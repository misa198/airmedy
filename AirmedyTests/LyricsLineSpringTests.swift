import XCTest
@testable import Airmedy

final class LyricsLineSpringTests: XCTestCase {
    private let rows = (0..<6).map { LyricsTimeline.Row.group($0) }

    func testCascadeFollowsScrollDirectionAndCapsDelay() {
        var spring = LyricsLineSpring()
        spring.move(rows: rows, reference: .group(0), delta: 100, at: 0)
        XCTAssertEqual(spring.offset(for: .group(0), at: 0.1), 72.78316488131712, accuracy: 0.000001)
        XCTAssertLessThan(spring.offset(for: .group(1), at: 0.1), 100)
        XCTAssertEqual(spring.offset(for: .group(2), at: 0.1), 100)
        XCTAssertEqual(spring.offset(for: .group(4), at: 0.2), 100)
        XCTAssertEqual(spring.offset(for: .group(5), at: 0.25), spring.offset(for: .group(4), at: 0.25))

        spring.stop()
        spring.move(rows: rows, reference: .group(5), delta: -100, at: 0)
        XCTAssertEqual(spring.offset(for: .group(5), at: 0.1), -72.78316488131712, accuracy: 0.000001)
        XCTAssertEqual(spring.offset(for: .group(3), at: 0.1), -100)
    }

    func testInterruptedFollowPreservesVisualPositionMomentumAndPendingDelay() {
        var spring = LyricsLineSpring()
        spring.move(rows: rows, reference: .group(1), delta: 100, at: 0)
        let before = spring.offset(for: .group(1), at: 0.1)
        spring.move(rows: rows, reference: .group(2), delta: 100, at: 0.1)
        XCTAssertEqual(spring.offset(for: .group(1), at: 0.1) - 100, before, accuracy: 0.000001)
        // Same-direction interruptions retain momentum.
        XCTAssertEqual(spring.offset(for: .group(1), at: 0.15), 145.4356151951157, accuracy: 0.000001)
        XCTAssertEqual(spring.offset(for: .group(5), at: 0.2), 200)

        let reverse = spring.offset(for: .group(1), at: 0.15)
        spring.move(rows: rows, reference: .group(0), delta: -200, at: 0.15)
        XCTAssertEqual(spring.offset(for: .group(1), at: 0.15) + 200, reverse, accuracy: 0.000001)
    }

    func testFollowNeverReboundsInEitherDirection() {
        for delta in [100.0, -100.0] {
            var spring = LyricsLineSpring()
            spring.move(rows: rows, reference: .group(0), delta: delta, at: 0)
            assertApproachesTarget(spring, from: 0)
        }
    }

    func testInterruptedFollowNeverReboundsAfterReversalOrShorterMove() {
        for direction in [1.0, -1.0] {
            for delta in [-200.0, -70.0, 20.0] {
                var spring = LyricsLineSpring()
                spring.move(rows: rows, reference: .group(0), delta: 100 * direction, at: 0)
                let before = spring.offset(for: .group(0), at: 0.1)
                spring.move(rows: rows, reference: .group(0), delta: delta * direction, at: 0.1)
                XCTAssertEqual(spring.offset(for: .group(0), at: 0.1), before + delta * direction,
                               accuracy: 0.000001)
                assertApproachesTarget(spring, from: 0.1)
            }
        }
    }

    private func assertApproachesTarget(_ spring: LyricsLineSpring, from start: Double,
                                        file: StaticString = #filePath, line: UInt = #line) {
        for row in rows {
            let initial = spring.offset(for: row, at: start)
            var previous = abs(initial)
            for step in 1...150 {
                let offset = spring.offset(for: row, at: start + Double(step) / 100)
                XCTAssertGreaterThanOrEqual(offset * initial, 0, file: file, line: line)
                XCTAssertLessThanOrEqual(abs(offset), previous + 0.000001, file: file, line: line)
                previous = abs(offset)
            }
            XCTAssertEqual(previous, 0, file: file, line: line)
        }
    }

    func testArrivalDoesNotCrawlThroughTheLastPixels() {
        var spring = LyricsLineSpring()
        spring.move(rows: rows, reference: .group(0), delta: 100, at: 0)
        // A plain critically damped spring still has about 0.7 pt left at 0.7 s.
        XCTAssertEqual(spring.offset(for: .group(0), at: 0.6), 0)
        let start = (0...600).map { Double($0) / 1_000 }.first { spring.offset(for: .group(0), at: $0) < 3 }!
        let end = (0...600).map { Double($0) / 1_000 }.first { spring.offset(for: .group(0), at: $0) == 0 }!
        XCTAssertLessThan(end - start, 0.12)
    }

    func testSettlingAndCancellationRemoveAllOffsets() {
        var spring = LyricsLineSpring()
        spring.move(rows: rows, reference: .group(0), delta: 100, at: 0)
        for row in rows { XCTAssertEqual(spring.offset(for: row, at: 1.5), 0) }
        spring.move(rows: rows, reference: .group(0), delta: 50, at: 2)
        XCTAssertEqual(spring.offset(for: .group(0), at: 2), 50)
        spring.stop()
        XCTAssertNil(spring.endTime)
        for row in rows { XCTAssertEqual(spring.offset(for: row, at: 2), 0) }
        spring.move(rows: rows, reference: .group(0), delta: 0.1, at: 3)
        XCTAssertNil(spring.endTime)
    }
}
