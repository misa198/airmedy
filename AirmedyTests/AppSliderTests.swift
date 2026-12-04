import AppKit
import SwiftUI
import XCTest
@testable import Airmedy

@MainActor
final class AppSliderTests: XCTestCase {
    func testRenderedProgressHasNoGapBeforeThumbAcrossTrack() throws {
        let control = AppSlider.Control(frame: NSRect(x: 0, y: 0, width: 300, height: 16))
        let cell = AppSlider.Cell()
        control.cell = cell
        control.controlSize = .small
        control.minValue = 0
        control.maxValue = 1
        control.hovering = true
        cell.fill = .systemPink

        for value in [0, 0.01, 0.02, 0.1, 0.5, 0.9, 0.99, 1] {
            control.doubleValue = value
            let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 300, pixelsHigh: 16,
                                                       bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                                       isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
                                                       bitsPerPixel: 0))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
            cell.draw(withFrame: control.bounds, in: control)
            NSGraphicsContext.restoreGraphicsState()

            let center = Int(min(294, max(6, 300 * value)))
            let pixels = (0...center).map { bitmap.colorAt(x: $0, y: 8)!.alphaComponent }
            let start = try XCTUnwrap(pixels.firstIndex(where: { $0 > 0.9 }))
            XCTAssertTrue(pixels[start...].allSatisfy { $0 > 0.9 }, "Gap before thumb at \(value)")
            XCTAssertGreaterThan(bitmap.colorAt(x: 1, y: 8)!.alphaComponent, 0.9,
                                 "Unfilled segment before thumb at \(value)")
            XCTAssertGreaterThan(bitmap.colorAt(x: 298, y: 8)!.alphaComponent, 0.1)
            if value == 0.5 {
                XCTAssertEqual(bitmap.colorAt(x: center, y: 11), bitmap.colorAt(x: 20, y: 8),
                               "The thumb must use the same color as the filled track")
            }
            if value == 1 {
                XCTAssertGreaterThan(bitmap.colorAt(x: 298, y: 8)!.alphaComponent, 0.9)
            }
        }
    }

    func testUnhoveredTrackFillMatchesValueIncludingEndpoints() throws {
        let control = AppSlider.Control(frame: NSRect(x: 0, y: 0, width: 300, height: 16))
        let cell = AppSlider.Cell()
        control.cell = cell
        control.controlSize = .small
        control.minValue = 0
        control.maxValue = 1
        cell.fill = .white

        for value in [0, 0.01, 0.1, 0.5, 0.99, 1] {
            control.doubleValue = value
            let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 300, pixelsHigh: 16,
                                                       bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                                       isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
                                                       bitsPerPixel: 0))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
            cell.draw(withFrame: control.bounds, in: control)
            NSGraphicsContext.restoreGraphicsState()
            let filledPixels = (0..<300).filter { bitmap.colorAt(x: $0, y: 8)!.alphaComponent > 0.9 }.count
            XCTAssertEqual(Double(filledPixels), 300 * value, accuracy: 2, "Incorrect fill at \(value)")
            if value == 0 { XCTAssertEqual(filledPixels, 0) }
        }
    }

    func testScrollPassesToParentWithoutChangingValueOrCommitting() throws {
        var value = 0.5
        var commits = 0
        let slider = AppSlider(value: Binding(get: { value }, set: { value = $0 }),
                               onEditingChanged: { _ in commits += 1 })
        let coordinator = slider.makeCoordinator()
        let control = AppSlider.Control()
        control.minValue = 0
        control.maxValue = 1
        control.doubleValue = value
        control.target = coordinator
        control.action = #selector(AppSlider.Coordinator.changed(_:))
        let parent = ScrollReceiver()
        control.nextResponder = parent

        let deltas: [(Int32, Int32)] = [(1, 0), (-1, 0), (0, 1)]
        for (vertical, horizontal) in deltas {
            let cgEvent = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2,
                                                wheel1: vertical, wheel2: horizontal, wheel3: 0))
            control.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: cgEvent)))
        }

        XCTAssertEqual(value, 0.5)
        XCTAssertEqual(control.doubleValue, 0.5)
        XCTAssertEqual(commits, 0)
        XCTAssertEqual(parent.events, 3)
    }

    func testOptedInScrollAdjustsClampsCommitsAndRespectsDisabledState() throws {
        var value = 0.5
        var committed: [Double] = []
        let slider = AppSlider(value: Binding(get: { value }, set: { value = $0 }),
                               allowsScrollWheel: true,
                               onEditingChanged: { editing in if !editing { committed.append(value) } })
        let coordinator = slider.makeCoordinator()
        let control = AppSlider.Control()
        control.allowsScrollWheel = slider.allowsScrollWheel
        control.minValue = 0
        control.maxValue = 1
        control.doubleValue = value
        control.target = coordinator
        control.action = #selector(AppSlider.Coordinator.changed(_:))
        let parent = ScrollReceiver()
        control.nextResponder = parent

        let cases: [(Int32, Double)] = [(1, 0.51), (-2, 0.49), (100, 1), (-200, 0)]
        for (delta, expected) in cases {
            let cgEvent = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                                wheel1: delta, wheel2: 0, wheel3: 0))
            control.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: cgEvent)))
            XCTAssertEqual(value, expected, accuracy: 0.00001)
            XCTAssertEqual(try XCTUnwrap(committed.last), expected, accuracy: 0.00001)
        }
        XCTAssertEqual(committed.count, 4)
        XCTAssertEqual(parent.events, 0)

        let precise = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                            wheel1: 10, wheel2: 0, wheel3: 0))
        precise.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        control.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: precise)))
        XCTAssertEqual(value, 0.01, accuracy: 0.00001)
        XCTAssertEqual(committed.count, 5)

        let horizontal = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2,
                                               wheel1: 0, wheel2: 1, wheel3: 0))
        control.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: horizontal)))
        control.isEnabled = false
        control.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: precise)))
        XCTAssertEqual(value, 0.01, accuracy: 0.00001)
        XCTAssertEqual(committed.count, 5)
        XCTAssertEqual(parent.events, 2)
    }

    func testScrollReversalIgnoresDelayedSnapshotsUntilScrollingEnds() async throws {
        var requested: [Double] = []
        let slider = AppSlider(value: Binding(get: { 0.5 }, set: { requested.append($0) }),
                               allowsScrollWheel: true)
        let coordinator = slider.makeCoordinator()
        let control = AppSlider.Control()
        control.minValue = 0
        control.maxValue = 1
        control.doubleValue = 0.5
        control.allowsScrollWheel = true
        control.target = coordinator
        control.action = #selector(AppSlider.Coordinator.changed(_:))

        for delta: Int32 in [1, 1, -1, -1] {
            let event = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                              wheel1: delta, wheel2: 0, wheel3: 0))
            control.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: event)))
            // Simulate a playback tick carrying the value from before the wheel input.
            control.synchronize(value: 0.5)
        }
        XCTAssertEqual(requested.count, 4)
        for (actual, expected) in zip(requested, [0.51, 0.52, 0.51, 0.5]) {
            XCTAssertEqual(actual, expected, accuracy: 0.00001)
        }
        control.synchronize(value: 0.6)
        XCTAssertEqual(control.doubleValue, 0.5, accuracy: 0.00001)
        // The 0.2s scroll-end timer runs on the main run loop; wait for it with a bound instead of a
        // fixed sleep so a loaded CI runner cannot fail the test on timing alone.
        let deadline = ContinuousClock.now + .seconds(3)
        while abs(control.doubleValue - 0.6) > 0.00001, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(control.doubleValue, 0.6, accuracy: 0.00001)
        control.synchronize(value: 0.7)
        XCTAssertEqual(control.doubleValue, 0.7, accuracy: 0.00001)
    }

    func testSteppedInputUsesRangeOriginAndCommitsAfterWritingValue() {
        var value = -24.0
        var committed: [Double] = []
        let slider = AppSlider(value: Binding(get: { value }, set: { value = $0 }),
                               range: -24 ... -6, step: 1,
                               onEditingChanged: { editing in if !editing { committed.append(value) } })
        let coordinator = slider.makeCoordinator()
        let control = AppSlider.Control()
        control.minValue = -24
        control.maxValue = -6

        for (input, expected) in [(-20.6, -21.0), (-13.5, -13.0), (-30.0, -24.0), (0.0, -6.0)] {
            control.doubleValue = input
            coordinator.changed(control)
            XCTAssertEqual(value, expected)
            XCTAssertEqual(control.doubleValue, expected)
            XCTAssertEqual(committed.last, expected)
        }
    }

    func testContinuousInputKeepsFractionalValue() {
        var value = 0.0
        let slider = AppSlider(value: Binding(get: { value }, set: { value = $0 }))
        let control = AppSlider.Control()
        control.minValue = 0
        control.maxValue = 1
        control.doubleValue = 0.375

        slider.makeCoordinator().changed(control)

        XCTAssertEqual(value, 0.375)
    }

    func testKeyboardAndAccessibilityClampAndRespectDisabledState() throws {
        var value = 0.99
        var commits = 0
        let slider = AppSlider(value: Binding(get: { value }, set: { value = $0 }),
                               onEditingChanged: { editing in if !editing { commits += 1 } })
        let coordinator = slider.makeCoordinator()
        let control = AppSlider.Control()
        control.minValue = 0
        control.maxValue = 1
        control.doubleValue = value
        control.target = coordinator
        control.action = #selector(AppSlider.Coordinator.changed(_:))

        XCTAssertTrue(control.accessibilityPerformIncrement())
        XCTAssertEqual(value, 1)
        XCTAssertTrue(control.accessibilityPerformIncrement())
        XCTAssertEqual(value, 1)
        let left = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                 timestamp: 0, windowNumber: 0, context: nil,
                                                 characters: "", charactersIgnoringModifiers: "",
                                                 isARepeat: false, keyCode: 123))
        control.keyDown(with: left)
        XCTAssertEqual(value, 0.99, accuracy: 0.00001)
        XCTAssertEqual(commits, 3)

        control.isEnabled = false
        XCTAssertFalse(control.accessibilityPerformDecrement())
        control.keyDown(with: left)
        coordinator.changed(control)
        XCTAssertEqual(value, 0.99, accuracy: 0.00001)
        XCTAssertEqual(commits, 3)
    }
}

@MainActor
private final class ScrollReceiver: NSResponder {
    var events = 0

    override func scrollWheel(with event: NSEvent) { events += 1 }
}
