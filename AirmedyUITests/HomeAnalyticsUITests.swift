import XCTest

@MainActor
final class HomeAnalyticsUITests: XCTestCase {
    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    func testHomeTabsAreMandatoryAndRangesAreIndependentOnEmptyLibrary() {
        let app = launch()
        defer { app.terminate() }

        let overview = app.buttons["home.overview.tab"]
        let analytics = app.buttons["home.analytics.tab"]
        XCTAssertTrue(overview.waitForExistence(timeout: 5))
        XCTAssertTrue(overview.isSelected)
        analytics.click()
        XCTAssertTrue(analytics.isSelected)
        analytics.click()
        XCTAssertTrue(analytics.isSelected)
        XCTAssertTrue(app.staticTexts["No tracks in your library yet."].waitForExistence(timeout: 5))

        let libraryRange = app.descendants(matching: .any)["home.analytics.libraryRange"].firstMatch
        let listeningRange = app.descendants(matching: .any)["home.analytics.listeningRange"].firstMatch
        libraryRange.buttons["30D"].click()
        XCTAssertTrue(libraryRange.buttons["30D"].isSelected)

        let content = app.scrollViews["home.content"].firstMatch
        content.scroll(byDeltaX: 0, deltaY: -450)
        XCTAssertTrue(listeningRange.buttons["7D"].waitForExistence(timeout: 5))
        XCTAssertTrue(listeningRange.buttons["7D"].isSelected)
        listeningRange.buttons["All"].click()
        XCTAssertTrue(listeningRange.buttons["All"].isSelected)
        XCTAssertTrue(app.staticTexts["No listening data for this period yet."].waitForExistence(timeout: 5))
        let device = app.buttons["home.analytics.device"]
        device.click()
        app.buttons["This device"].click()
        XCTAssertEqual(device.value as? String, "This device")

        content.scroll(byDeltaX: 0, deltaY: 1_000)
        XCTAssertTrue(libraryRange.buttons["30D"].isSelected)
        overview.click()
        XCTAssertTrue(overview.isSelected)
        XCTAssertTrue(app.buttons["home.librarySettings"].waitForExistence(timeout: 5))
    }

    func testRankedTracksExpandAndPlayTheVisibleRanking() {
        let app = launch(withHistory: true)
        defer { app.terminate() }
        let analytics = app.buttons["home.analytics.tab"]
        XCTAssertTrue(analytics.waitForExistence(timeout: 5))
        analytics.click()

        let content = app.scrollViews["home.content"].firstMatch
        let expand = app.buttons["home.analytics.expandTracks"]
        let ranking = app.descendants(matching: .any)["home.analytics.topTracks.table"].firstMatch
        XCTAssertTrue(app.staticTexts["Lossless"].firstMatch.waitForExistence(timeout: 5))
        content.scroll(byDeltaX: 0, deltaY: -2_500)
        XCTAssertTrue(expand.waitForExistence(timeout: 5))
        XCTAssertFalse(ranking.staticTexts["Analytics Track 6"].exists)
        expand.click()
        XCTAssertTrue(ranking.staticTexts["Analytics Track 6"].waitForExistence(timeout: 5))
        if !ranking.staticTexts["Analytics Track 2"].isHittable {
            content.scroll(byDeltaX: 0, deltaY: 260)
        }
        ranking.staticTexts["Analytics Track 2"].doubleClick()

        app.buttons["layout.toggle.queue"].click()
        let drawer = app.groups["layout.drawer"]
        let sixth = drawer.staticTexts["Analytics Track 6"].firstMatch
        let seventh = drawer.staticTexts["Analytics Track 7"].firstMatch
        XCTAssertTrue(sixth.waitForExistence(timeout: 5))
        XCTAssertTrue(seventh.exists)
        XCTAssertLessThan(sixth.frame.minY, seventh.frame.minY)
    }

    private func launch(withHistory: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.HomeAnalytics.\(UUID().uuidString)"
        if withHistory { app.launchEnvironment["AIRMEDY_UI_TEST_ANALYTICS_FIXTURE"] = "1" }
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        return app
    }
}
