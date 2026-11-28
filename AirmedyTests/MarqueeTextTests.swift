import XCTest
@testable import Airmedy

final class MarqueeTextTests: XCTestCase {
    func testOverflowingTextTravelsWidthPlusGap() {
        let metrics = MarqueeMetrics(containerWidth: 100, contentWidth: 200)
        XCTAssertTrue(metrics.isOverflowing)
        XCTAssertEqual(metrics.distance, 232)
        XCTAssertEqual(metrics.duration, 14.6, accuracy: 0.0001)
    }

    func testReservesThreeSecondsRestEachLoop() {
        for contentWidth: CGFloat in [120, 800] {
            let metrics = MarqueeMetrics(containerWidth: 100, contentWidth: contentWidth)
            XCTAssertEqual(metrics.duration * metrics.pauseFraction, 3, accuracy: 0.0001)
            XCTAssertEqual(Double(contentWidth + 32) / (metrics.duration - 3), 20, accuracy: 0.0001)
        }
    }

    func testFittingTextDoesNotScroll() {
        let metrics = MarqueeMetrics(containerWidth: 100, contentWidth: 80)
        XCTAssertFalse(metrics.isOverflowing)
        XCTAssertEqual(metrics.distance, 0)
        // Subpixel rounding tolerance.
        XCTAssertFalse(MarqueeMetrics(containerWidth: 100, contentWidth: 100.5).isOverflowing)
    }

    @MainActor
    func testLabelViewStartsAndStopsScrollAnimation() throws {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 40), styleMask: [], backing: .buffered, defer: true)
        let view = MarqueeLabelView(frame: CGRect(x: 0, y: 0, width: 60, height: 20))
        window.contentView?.addSubview(view)
        let font = NSFont.systemFont(ofSize: 14)
        let strip = try XCTUnwrap(view.subviews.first)

        view.configure(text: "A very long track title that overflows", font: font, color: .labelColor, fade: true, reduceMotion: false)
        view.layoutSubtreeIfNeeded()
        let animation = try XCTUnwrap(strip.layer?.animation(forKey: "airmedy.marquee") as? CAKeyframeAnimation)
        let width = MarqueeLabelView.measure("A very long track title that overflows", font: font).width
        XCTAssertEqual(animation.values?.last as? CGFloat, -(width + 32))
        XCTAssertNotNil(view.layer?.mask)

        // Regression: the trailing copy must be rendered even though it lies outside the
        // container's visible rect; otherwise the loop scrolls to blank and snaps back.
        strip.displayIfNeeded()
        let contents = strip.layer?.contents
        XCTAssertNotNil(contents)
        let image = contents as! CGImage
        let scale = strip.layer?.contentsScale ?? 1
        XCTAssertEqual(CGFloat(image.width) / scale, width * 2 + 32, accuracy: 1)
        let bitmap = NSBitmapImageRep(cgImage: image)
        let copyStart = Int((width + MarqueeMetrics.gap) * scale)
        let hasVisibleCopy = (copyStart..<bitmap.pixelsWide).contains { x in
            (0..<bitmap.pixelsHigh).contains { y in
                (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5
            }
        }
        XCTAssertTrue(hasVisibleCopy, "The trailing copy must be drawn at its point offset at the current backing scale.")

        view.configure(text: "Short", font: font, color: .labelColor, fade: true, reduceMotion: false)
        view.layoutSubtreeIfNeeded()
        XCTAssertNil(strip.layer?.animation(forKey: "airmedy.marquee"))
        XCTAssertNil(view.layer?.mask)

        view.configure(text: "A very long track title that overflows", font: font, color: .labelColor, fade: false, reduceMotion: true)
        view.layoutSubtreeIfNeeded()
        XCTAssertNil(strip.layer?.animation(forKey: "airmedy.marquee"))
    }
}
