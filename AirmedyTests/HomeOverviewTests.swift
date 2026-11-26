import XCTest
@testable import Airmedy

@MainActor
final class HomeOverviewTests: XCTestCase {
    func testCarouselReflowsTheSameCardIntoItsDestinationRow() {
        let wide = PagedCarouselPage(width: 588, itemCount: 13, firstItem: 0)
        let narrow = PagedCarouselPage(width: 384, itemCount: 13, firstItem: 0)
        XCTAssertEqual(wide.itemRange, 0..<6)
        XCTAssertEqual(narrow.itemRange, 0..<4)
        XCTAssertEqual(wide.frame(at: 2, cardHeight: 248, rowSpacing: 32),
                       CGRect(x: 408, y: 0, width: 180, height: 248))
        XCTAssertEqual(narrow.frame(at: 2, cardHeight: 248, rowSpacing: 32),
                       CGRect(x: 0, y: 280, width: 180, height: 248))
        XCTAssertEqual(PagedCarouselPage(width: 384, itemCount: 0, firstItem: 0).itemRange, 0..<0)
    }

    func testCarouselFillsRowsWithoutRepeatingItemsOnTheLastPage() {
        // 588 points hold three 180-point columns with 24-point gaps.
        let first = PagedCarouselPage(width: 588, itemCount: 13, page: 0)
        XCTAssertEqual(first.cardWidth, 180)
        XCTAssertEqual(first.pageCount, 3)
        XCTAssertEqual(first.rows, 2)
        XCTAssertEqual(first.rowRanges, [0..<3, 3..<6])

        let last = PagedCarouselPage(width: 588, itemCount: 13, page: 2)
        XCTAssertEqual(last.rowRanges, [12..<13])
        // The partial last page keeps the full page height.
        XCTAssertEqual(last.height(cardHeight: 100, rowSpacing: 10), 210)

        let clamped = PagedCarouselPage(width: 588, itemCount: 13, page: 9)
        XCTAssertEqual(clamped.page, 2)
    }

    func testCarouselUsesOnlyNeededRowsOnASinglePage() {
        let oneRow = PagedCarouselPage(width: 588, itemCount: 3, page: 0)
        XCTAssertEqual(oneRow.rows, 1)
        XCTAssertEqual(oneRow.rowRanges, [0..<3])
        let partial = PagedCarouselPage(width: 588, itemCount: 2, page: 0)
        XCTAssertEqual(partial.rowRanges, [0..<2])
        let twoRows = PagedCarouselPage(width: 588, itemCount: 5, page: 0, rows: 3)
        XCTAssertEqual(twoRows.rows, 2)
        XCTAssertEqual(twoRows.rowRanges, [0..<3, 3..<5])
        XCTAssertEqual(twoRows.pageCount, 1)
    }

    func testCarouselResizeKeepsFirstVisibleItem() {
        // Page 2 of a 3 x 2 layout starts at item 6.
        let narrow = PagedCarouselPage(width: 384, itemCount: 13, firstItem: 6)
        XCTAssertEqual(narrow.capacity, 4)
        XCTAssertEqual(narrow.rowRanges, [4..<6, 6..<8])
        let wide = PagedCarouselPage(width: 996, itemCount: 13, firstItem: 6)
        XCTAssertEqual(wide.capacity, 10)
        XCTAssertEqual(wide.rowRanges, [0..<5, 5..<10])
    }

    func testReadFailureAndRetryKeepLastSuccessfulSnapshot() async {
        let model = HomeOverviewModel()
        await model.load { throw LibraryError.storageClosed }
        XCTAssertTrue(model.failed)
        XCTAssertNil(model.overview)

        await model.load { self.overview("track") }
        XCTAssertFalse(model.failed)
        await model.load { throw LibraryError.storageClosed }
        XCTAssertTrue(model.failed)
        XCTAssertEqual(model.overview?.leastListened.map(\.id), ["track"])
    }

    func testSupersededAndCancelledLoadsCannotReplaceNewerContent() async {
        let model = HomeOverviewModel()
        let old = AsyncStream<HomeOverview>.makeStream()
        let started = AsyncStream<Void>.makeStream()
        let oldLoad = Task {
            await model.load {
                started.continuation.yield(())
                return await old.stream.first { _ in true } ?? self.overview("cancelled")
            }
        }
        _ = await started.stream.first { _ in true }

        await model.load { self.overview("latest") }
        old.continuation.yield(overview("stale"))
        await oldLoad.value
        XCTAssertEqual(model.overview?.leastListened.map(\.id), ["latest"])

        let cancelledLoad = Task {
            await model.load {
                withUnsafeCurrentTask { $0?.cancel() }
                return self.overview("cancelled")
            }
        }
        await cancelledLoad.value
        XCTAssertEqual(model.overview?.leastListened.map(\.id), ["latest"])
        XCTAssertFalse(model.failed)
    }

    private func overview(_ id: String) -> HomeOverview {
        HomeOverview(recentlyPlayed: [], mostListened: [], leastListened: [Track(id: id)])
    }
}
