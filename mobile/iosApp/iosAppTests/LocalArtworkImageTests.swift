import UIKit
import XCTest
@testable import Airmedy

final class LocalArtworkImageTests: XCTestCase {
    @MainActor
    func testArtworkRemainsVisibleUntilReplacementResolves() throws {
        let first = URL(fileURLWithPath: "/first.jpg")
        let second = URL(fileURLWithPath: "/second.jpg")
        let image = try XCTUnwrap(UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).image { _ in }.cgImage)
        var state = LocalArtworkImageState()

        XCTAssertNil(state.displayed(for: first, retainsArtworkWhileLoading: true))
        state.resolve(image, for: first)

        XCTAssertEqual(state.displayed(for: second, retainsArtworkWhileLoading: true)?.url, first)
        XCTAssertNil(state.displayed(for: second, retainsArtworkWhileLoading: false))
        XCTAssertNil(state.displayed(for: nil, retainsArtworkWhileLoading: true))

        state.resolve(image, for: second)
        XCTAssertEqual(state.displayed(for: second, retainsArtworkWhileLoading: true)?.url, second)

        state.resolve(nil, for: first)
        XCTAssertNil(state.displayed(for: first, retainsArtworkWhileLoading: true))
    }
}
