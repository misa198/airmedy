import XCTest
@testable import Airmedy

@MainActor
final class LibrarySettingsTests: XCTestCase {
    func testDelimiterValidationMatchesDesktopLimits() {
        XCTAssertEqual(DelimiterInput.validationError("", existing: []), "settings.delimiters.error_empty")
        XCTAssertEqual(DelimiterInput.validationError(";", existing: [";"]), "settings.delimiters.error_duplicate")
        XCTAssertEqual(DelimiterInput.validationError("123456", existing: []), "settings.delimiters.error_too_long")
        XCTAssertNil(DelimiterInput.validationError("12345", existing: []))
        XCTAssertNil(DelimiterInput.validationError("\\\\", existing: []))
        // Desktop counts Unicode code points, including combining characters.
        XCTAssertEqual(DelimiterInput.validationError(String(repeating: "e\u{301}", count: 3), existing: []),
                       "settings.delimiters.error_too_long")
    }
}
