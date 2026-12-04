import XCTest
@testable import Airmedy

final class HomeGreetingTests: XCTestCase {
    @MainActor
    func testGreetingChangesAtAndroidHourBoundaries() {
        XCTAssertEqual(HomeView.greetingTitle(hour: 23).key, "home_greeting_night")
        XCTAssertEqual(HomeView.greetingTitle(hour: 0).key, "home_greeting_morning")
        XCTAssertEqual(HomeView.greetingTitle(hour: 11).key, "home_greeting_morning")
        XCTAssertEqual(HomeView.greetingTitle(hour: 12).key, "home_greeting_afternoon")
        XCTAssertEqual(HomeView.greetingTitle(hour: 16).key, "home_greeting_afternoon")
        XCTAssertEqual(HomeView.greetingTitle(hour: 17).key, "home_greeting_evening")
        XCTAssertEqual(HomeView.greetingTitle(hour: 20).key, "home_greeting_evening")
        XCTAssertEqual(HomeView.greetingTitle(hour: 21).key, "home_greeting_night")
    }
}
