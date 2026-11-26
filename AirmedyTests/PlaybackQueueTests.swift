import XCTest
@testable import Airmedy

final class PlaybackQueueTests: XCTestCase {
    func testShuffleKeepsCurrentAndHistoryAndUnshuffleRestoresSourceOrder() {
        var queue = PlaybackQueue()
        queue.replace(["a", "b", "c", "d"], start: 1)
        queue.setShuffle(true)
        XCTAssertEqual(Array(queue.order.prefix(2)), ["a", "b"])
        XCTAssertEqual(Set(queue.order.suffix(2)), Set(["c", "d"]))
        XCTAssertEqual(queue.current, "b")
        queue.setShuffle(false)
        XCTAssertEqual(queue.order, ["a", "b", "c", "d"])
        XCTAssertEqual(queue.current, "b")
    }

    func testPlayNextMovesExistingTrackWithoutDuplicatingIt() {
        var queue = PlaybackQueue()
        queue.replace(["a", "b", "c", "d"], start: 1)
        queue.playNext("a")
        XCTAssertEqual(queue.order, ["b", "a", "c", "d"])
        XCTAssertEqual(queue.current, "b")
        XCTAssertEqual(queue.next, "a")
    }

    func testPlayNextBatchMovesExistingTracksInSelectionOrderAtCapacity() {
        var queue = PlaybackQueue()
        queue.setMaxSize(4)
        queue.restore(original: ["current", "future", "history", "last"],
                      order: ["history", "current", "future", "last"], current: "current", shuffle: true)

        XCTAssertEqual(queue.playNext(contentsOf: ["current", "future", "new", "future", "history", "extra"]),
                       ["future", "new", "history"])
        XCTAssertEqual(queue.order, ["current", "future", "new", "history"])
        XCTAssertEqual(queue.current, "current")
        queue.setShuffle(false)
        XCTAssertEqual(queue.order, ["current", "future", "new", "history"])
    }

    func testRepeatAfterQueueEndAndCapPreservesCurrent() {
        var queue = PlaybackQueue()
        queue.replace(["a", "b", "c"], start: 2)
        XCTAssertNil(queue.advance())
        queue.repeatMode = .one
        XCTAssertEqual(queue.advance(), "c")
        queue.repeatMode = .all
        queue.setMaxSize(2)
        XCTAssertEqual(queue.order, ["b", "c"])
        XCTAssertEqual(queue.current, "c")
        XCTAssertEqual(queue.advance(), "b")
    }

    func testAppendAtCapKeepsIncomingTrackAndCurrent() {
        var queue = PlaybackQueue()
        queue.setMaxSize(2)
        queue.replace(["a", "b"], start: 0)
        queue.append("c")
        XCTAssertEqual(queue.order, ["a", "c"])
        XCTAssertEqual(queue.current, "a")
    }

    func testAppendingBatchAtCapKeepsFirstNewTracksInSelectionOrder() {
        var queue = PlaybackQueue()
        queue.setMaxSize(3)
        queue.restore(original: ["current", "future", "history"], order: ["history", "current", "future"],
                      current: "current", shuffle: true)

        XCTAssertEqual(queue.append(contentsOf: ["future", "one", "one", "two", "three"]), ["one", "two"])
        XCTAssertEqual(queue.order, ["current", "one", "two"])
        XCTAssertEqual(queue.current, "current")
        queue.setShuffle(false)
        XCTAssertEqual(queue.order, ["current", "one", "two"])
    }

    func testRemovingSeveralTracksKeepsShuffledOrderAndWrapsOnlyForRepeatAll() {
        for mode in [RepeatMode.off, .one, .all] {
            var queue = PlaybackQueue()
            queue.restore(original: ["a", "b", "c", "d"], order: ["d", "b", "a", "c"],
                          current: "a", shuffle: true)
            queue.repeatMode = mode
            queue.removeAll(["b", "a", "c"])
            XCTAssertEqual(queue.order, ["d"])
            XCTAssertEqual(queue.original, ["d"])
            XCTAssertEqual(queue.current, mode == .all ? "d" : nil)
            XCTAssertTrue(queue.shuffle)
        }
    }
}
