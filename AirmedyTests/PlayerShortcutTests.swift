import AppKit
import XCTest
@testable import Airmedy

final class PlayerShortcutTests: XCTestCase {
    private func match(_ code: UInt16, _ chars: String? = nil, _ flags: NSEvent.ModifierFlags = []) -> PlayerShortcut? {
        PlayerShortcut.match(keyCode: code, characters: chars, modifiers: flags)
    }

    func testDesktopShortcutTable() {
        XCTAssertEqual(match(49, " "), .togglePlayPause)
        XCTAssertEqual(match(124, nil, .command), .next)
        XCTAssertEqual(match(124, nil, [.command, .option]), .fastForward)
        XCTAssertEqual(match(123, nil, .command), .previous)
        XCTAssertEqual(match(123, nil, [.command, .option]), .rewind)
        XCTAssertEqual(match(126, nil, .command), .volumeUp)
        XCTAssertEqual(match(125, nil, .command), .volumeDown)
        XCTAssertEqual(match(125, nil, [.command, .option]), .toggleMute)
        XCTAssertEqual(match(1, "s", .command), .toggleShuffle)
        XCTAssertEqual(match(15, "r", .command), .cycleRepeat)
        XCTAssertEqual(match(3, "f", .command), .search)
    }

    func testArrowKeyDeviceFlagsAreIgnored() {
        // Arrow key events always carry .function and .numericPad.
        XCTAssertEqual(match(124, nil, [.command, .function, .numericPad]), .next)
    }

    func testOtherModifierCombinationsPassThrough() {
        XCTAssertNil(match(49, " ", .command))
        XCTAssertNil(match(124, nil, []))
        XCTAssertNil(match(124, nil, [.command, .shift]))
        XCTAssertNil(match(3, "f", [.command, .control]))  // native Enter Full Screen
        XCTAssertNil(match(1, "s", [.command, .option]))
        XCTAssertNil(match(126, nil, [.command, .option]))
        XCTAssertNil(match(0, "a", .command))
    }

    func testOnlySeekAndVolumeRepeat() {
        XCTAssertTrue(PlayerShortcut.volumeUp.repeats)
        XCTAssertTrue(PlayerShortcut.fastForward.repeats)
        XCTAssertFalse(PlayerShortcut.togglePlayPause.repeats)
        XCTAssertFalse(PlayerShortcut.toggleMute.repeats)
    }
}
