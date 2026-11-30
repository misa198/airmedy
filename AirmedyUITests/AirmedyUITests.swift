import AppKit
import XCTest

@MainActor
final class AirmedyUITests: XCTestCase {
    func testMoodRadioIsAnalysisGatedAndSharedAcrossPlayers() {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.MoodRadio.\(UUID().uuidString)"
        app.launchEnvironment["AIRMEDY_UI_TEST_LYRICS_FIXTURE"] = "1"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }

        let artwork = app.buttons["layout.toggle.trackInfo"]
        let start = app.buttons["Start Mood Radio"]
        let info = app.buttons["Track info"]
        let drawer = app.groups["layout.drawer"]
        let queueToggle = app.buttons["layout.toggle.queue"]
        XCTAssertTrue(artwork.waitForExistence(timeout: 5))
        queueToggle.click()
        XCTAssertTrue(drawer.staticTexts["queue.count"].waitForExistence(timeout: 5))
        app.buttons["layout.closeDrawer"].click()
        artwork.rightClick()
        XCTAssertTrue(info.waitForExistence(timeout: 5))
        XCTAssertFalse(start.exists)

        app.buttons["sidebar.home"].click()
        XCTAssertTrue(info.waitForNonExistence(timeout: 5))
        app.buttons["sidebar.settings"].click()
        app.buttons["settings.category.library"].click()
        let analysis = app.descendants(matching: .any)["analysis.enabled"].firstMatch
        XCTAssertTrue(analysis.waitForExistence(timeout: 5))
        if !analysis.isHittable {
            app.descendants(matching: .any)["library.settings"].firstMatch.scroll(byDeltaX: 0, deltaY: -350)
        }
        analysis.click()
        artwork.rightClick()
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        XCTAssertTrue(start.isEnabled)
        start.click()

        let indicator = "player.moodRadioActive"
        queueToggle.click()
        XCTAssertTrue(drawer.descendants(matching: .any)[indicator].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(drawer.staticTexts["queue.count"].exists)
        app.buttons["layout.closeDrawer"].click()
        app.buttons["sidebar.home"].click()
        app.buttons["player.fullscreen"].click()
        let upNext = app.descendants(matching: .any)["fullscreen.tabs"].buttons["Up Next"]
        XCTAssertTrue(upNext.waitForExistence(timeout: 5))
        upNext.click()
        XCTAssertTrue(app.groups["fullscreen.panel.queue"].descendants(matching: .any)[indicator].firstMatch.waitForExistence(timeout: 5))
        app.buttons["fullscreen.close"].click()

        app.buttons["player.miniPlayer"].click()
        let mini = app.windows["miniPlayer.window"]
        XCTAssertTrue(mini.waitForExistence(timeout: 5))
        mini.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).hover()
        let queue = mini.buttons["miniPlayer.queue"]
        XCTAssertTrue(queue.waitForExistence(timeout: 5))
        if !mini.descendants(matching: .any)[indicator].firstMatch.exists { queue.click() }
        XCTAssertTrue(mini.descendants(matching: .any)[indicator].firstMatch.waitForExistence(timeout: 5))
    }

    func testMiniPlayerLyricsLanguageMenu() {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.MiniPlayerLyrics.\(UUID().uuidString)"
        app.launchEnvironment["AIRMEDY_UI_TEST_LYRICS_FIXTURE"] = "auxiliary"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }

        let playPause = app.buttons["player.playPause"]
        XCTAssertTrue(playPause.waitForExistence(timeout: 5))
        playPause.click()
        XCTAssertTrue(playPause.wait(for: \.label, toEqual: "Pause", timeout: 5))
        playPause.click()
        XCTAssertTrue(playPause.wait(for: \.label, toEqual: "Play", timeout: 5))

        app.buttons["sidebar.settings"].click()
        app.buttons["settings.category.playback"].click()
        let fullscreenBackground = app.buttons["playback.fullscreenBackground"]
        let lyricsBackground = app.buttons["playback.lyricsBackground"]
        XCTAssertTrue(lyricsBackground.waitForExistence(timeout: 3))
        XCTAssertTrue(fullscreenBackground.exists)
        XCTAssertLessThan(fullscreenBackground.frame.minY, lyricsBackground.frame.minY)
        XCTAssertEqual(lyricsBackground.value as? String, "Living artwork")
        lyricsBackground.click()
        app.buttons["Solid"].click()
        XCTAssertEqual(lyricsBackground.value as? String, "Solid")
        lyricsBackground.click()
        app.buttons["Living artwork"].click()
        XCTAssertEqual(lyricsBackground.value as? String, "Living artwork")

        app.buttons["player.miniPlayer"].click()
        let mini = app.windows["miniPlayer.window"]
        XCTAssertTrue(mini.waitForExistence(timeout: 5))
        let controls = mini.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1))
        controls.hover()
        let lyrics = mini.buttons["miniPlayer.lyrics"]
        let language = mini.buttons["lyrics.auxiliary.menu"]
        XCTAssertFalse(language.exists)
        XCTAssertTrue(lyrics.waitForExistence(timeout: 3))
        lyrics.click()
        XCTAssertTrue(language.waitForExistence(timeout: 5))
        XCTAssertTrue(mini.scrollViews["lyrics.timed"].waitForExistence(timeout: 5))
        let artworkScreenshot = XCTAttachment(screenshot: mini.screenshot())
        artworkScreenshot.name = "Mini Player Lyrics with Living artwork"
        artworkScreenshot.lifetime = .keepAlways
        add(artworkScreenshot)
        XCTAssertLessThan(language.frame.maxX, lyrics.frame.minX)
        XCTAssertEqual(language.frame.midY, lyrics.frame.midY, accuracy: 2)

        language.click()
        let vietnamese = app.buttons["Vietnamese"]
        XCTAssertTrue(vietnamese.waitForExistence(timeout: 3))
        vietnamese.hover()
        XCTAssertTrue(mini.buttons["miniPlayer.close"].exists)
        XCTAssertTrue(lyrics.exists)
        vietnamese.click()
        let first = mini.buttons["lyrics.line.0"]
        XCTAssertTrue(NSPredicate { _, _ in
            first.exists && first.label.contains("Vietnamese phrase")
        }.evaluateEventually(timeout: 3))

        controls.hover()
        XCTAssertTrue(language.waitForExistence(timeout: 3))
        XCTAssertTrue(language.isSelected)
        mini.buttons["miniPlayer.queue"].click()
        XCTAssertTrue(language.waitForNonExistence(timeout: 3))
        lyrics.click()
        XCTAssertTrue(language.waitForExistence(timeout: 5))
        XCTAssertTrue(language.isSelected)

        let second = mini.buttons["lyrics.line.1"]
        XCTAssertTrue(second.waitForExistence(timeout: 3))
        second.click()
        XCTAssertTrue(second.wait(for: \.isSelected, toEqual: true, timeout: 3))
        controls.hover()
        lyrics.click()
        XCTAssertTrue(second.waitForNonExistence(timeout: 3))
        lyrics.click()
        XCTAssertTrue(second.waitForExistence(timeout: 5))
        let viewport = mini.scrollViews["lyrics.timed"].frame
        XCTAssertTrue(second.isSelected)
        XCTAssertEqual(second.frame.minY + second.frame.height * 64 / viewport.height,
                       viewport.minY + 64, accuracy: 3)
    }

    func testMiniPlayerPanelTabsAndVolumeInactivity() throws {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.MiniPlayerPanels.\(UUID().uuidString)"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }
        let open = app.buttons["player.miniPlayer"]
        XCTAssertTrue(open.waitForExistence(timeout: 10))
        open.click()
        let mini = app.windows["miniPlayer.window"]
        XCTAssertTrue(mini.waitForExistence(timeout: 5))
        mini.hover()
        let lyrics = mini.buttons["miniPlayer.lyrics"]
        let queue = mini.buttons["miniPlayer.queue"]
        let volume = mini.buttons["miniPlayer.volume"]
        XCTAssertTrue(lyrics.waitForExistence(timeout: 3))
        let windowOrigin = mini.frame.origin
        for button in [mini.buttons["miniPlayer.pin"], volume] {
            let start = button.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 40, dy: 40)))
            XCTAssertEqual(mini.frame.minX, windowOrigin.x, accuracy: 1)
            XCTAssertEqual(mini.frame.minY, windowOrigin.y, accuracy: 1)
        }
        mini.hover()
        lyrics.click()
        let opened = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            abs(mini.frame.height - 640) <= 1
        }, object: nil)
        wait(for: [opened], timeout: 3)
        XCTAssertTrue(lyrics.isSelected)
        queue.click()
        XCTAssertTrue(queue.isSelected)
        XCTAssertFalse(lyrics.isSelected)
        XCTAssertEqual(mini.frame.height, 640, accuracy: 1)
        let queueHeaderButton = mini.buttons["queue.scrollToCurrent"]
        XCTAssertTrue(queueHeaderButton.waitForExistence(timeout: 3))
        lyrics.click()
        XCTAssertTrue(queueHeaderButton.waitForNonExistence(timeout: 3))
        XCTAssertTrue(lyrics.isSelected)
        XCTAssertEqual(mini.frame.height, 640, accuracy: 1)
        queue.click()
        XCTAssertTrue(queueHeaderButton.waitForExistence(timeout: 3))
        let speakerFrame = volume.frame
        let slider = mini.sliders["miniPlayer.volumeSlider"]
        let initialVolume = try XCTUnwrap(volume.value as? String)
        volume.scroll(byDeltaX: 0, deltaY: -80)
        let decreased = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard let current = volume.value as? String else { return false }
            return current != initialVolume
        }, object: nil)
        wait(for: [decreased], timeout: 3)
        XCTAssertFalse(slider.exists)
        XCTAssertTrue(queue.isSelected)
        volume.scroll(byDeltaX: 0, deltaY: 160)
        let restored = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            (volume.value as? String) == initialVolume
        }, object: nil)
        wait(for: [restored], timeout: 3)
        XCTAssertFalse(slider.exists)
        volume.click()
        XCTAssertTrue(slider.waitForExistence(timeout: 3))
        XCTAssertEqual(volume.frame.midX, speakerFrame.midX, accuracy: 1)
        XCTAssertEqual(volume.frame.midY, speakerFrame.midY, accuracy: 1)
        XCTAssertLessThan(slider.frame.maxX, volume.frame.minX)
        volume.click()
        XCTAssertTrue(slider.waitForNonExistence(timeout: 3))
        XCTAssertTrue(queue.waitForExistence(timeout: 3))
        volume.click()
        XCTAssertTrue(slider.waitForExistence(timeout: 3))
        let beforeVolume = slider.value as? String
        let sliderOrigin = mini.frame.origin
        let dragStart = slider.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5))
        let dragEnd = slider.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5))
        dragStart.press(forDuration: 0.1, thenDragTo: dragEnd)
        XCTAssertNotEqual(slider.value as? String, beforeVolume)
        XCTAssertEqual(mini.frame.minX, sliderOrigin.x, accuracy: 1)
        XCTAssertEqual(mini.frame.minY, sliderOrigin.y, accuracy: 1)
        XCTAssertEqual(volume.frame.midX, speakerFrame.midX, accuracy: 1)
        XCTAssertTrue(slider.waitForNonExistence(timeout: 7))
        XCTAssertTrue(queue.waitForExistence(timeout: 3))
        XCTAssertTrue(queue.isSelected)
        queue.click()
        let closed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            abs(mini.frame.height - 320) <= 1
        }, object: nil)
        wait(for: [closed], timeout: 3)
        XCTAssertFalse(queue.isSelected)
    }

    @MainActor
    func testMiniPlayerOpensClosesAndReopensWithoutTitleBar() {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.MiniPlayer.\(UUID().uuidString)"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }
        let open = app.buttons["player.miniPlayer"]
        XCTAssertTrue(open.waitForExistence(timeout: 10))
        let main = app.windows.containing(.button, identifier: "player.miniPlayer").firstMatch
        open.click()
        let mini = app.descendants(matching: .any)["miniPlayer.window"]
        XCTAssertTrue(mini.waitForExistence(timeout: 5))
        XCTAssertTrue(main.waitForNonExistence(timeout: 5))
        func waitForHeight(_ height: CGFloat) {
            let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                abs(mini.frame.height - height) <= 1
            }, object: nil)
            wait(for: [settled], timeout: 3)
        }
        XCTAssertEqual(mini.frame.width, 320, accuracy: 1)
        waitForHeight(320)
        mini.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
            .withOffset(CGVector(dx: -30, dy: -30)).hover()
        let close = mini.buttons["miniPlayer.close"]
        let pin = mini.buttons["miniPlayer.pin"]
        XCTAssertTrue(close.waitForNonExistence(timeout: 3))
        XCTAssertFalse(pin.exists)
        let favorite = mini.buttons["miniPlayer.favorite"]
        XCTAssertTrue(favorite.waitForNonExistence(timeout: 3))
        mini.hover()
        XCTAssertTrue(favorite.waitForExistence(timeout: 3))
        XCTAssertTrue(close.waitForExistence(timeout: 3))
        XCTAssertTrue(pin.exists)
        XCTAssertLessThan(close.frame.maxX, pin.frame.midX)
        XCTAssertLessThan(close.frame.minY, mini.frame.minY + 20)
        XCTAssertEqual(pin.label, "Pin Window")
        pin.click()
        XCTAssertTrue(pin.wait(for: \.label, toEqual: "Unpin Window", timeout: 3))
        pin.click()
        XCTAssertTrue(pin.wait(for: \.label, toEqual: "Pin Window", timeout: 3))
        let title = mini.descendants(matching: .any)["miniPlayer.title"].firstMatch
        let artist = mini.descendants(matching: .any)["miniPlayer.artist"].firstMatch
        let progress = mini.sliders["miniPlayer.progress"]
        XCTAssertTrue(progress.waitForExistence(timeout: 3))
        XCTAssertEqual(title.frame.minX, artist.frame.minX, accuracy: 1)
        XCTAssertLessThan(title.frame.maxX, favorite.frame.minX)
        XCTAssertLessThan(artist.frame.maxY, progress.frame.minY)
        mini.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
            .withOffset(CGVector(dx: -30, dy: -30)).hover()
        XCTAssertTrue(favorite.waitForNonExistence(timeout: 3))
        XCTAssertEqual(mini.buttons.matching(identifier: "_XCUI:CloseWindow").count, 0)
        let bottom = mini.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 1))
            .withOffset(CGVector(dx: 0, dy: 2))
        bottom.press(forDuration: 0.1, thenDragTo: bottom.withOffset(CGVector(dx: 0, dy: -110)))
        XCTAssertEqual(mini.frame.width, 320, accuracy: 1)
        waitForHeight(155)
        XCTAssertTrue(favorite.waitForExistence(timeout: 3))
        XCTAssertEqual(title.frame.minX, artist.frame.minX, accuracy: 1)
        XCTAssertGreaterThan(title.frame.minX, mini.frame.minX + 60)
        XCTAssertLessThan(title.frame.maxX, favorite.frame.minX)
        XCTAssertLessThan(artist.frame.maxY, progress.frame.minY)
        XCTAssertFalse(mini.buttons["miniPlayer.togglePanel"].exists)
        mini.hover()
        XCTAssertTrue(close.waitForExistence(timeout: 3))
        XCTAssertTrue(pin.exists)
        let beforeCompactMove = mini.frame
        let metadataDrag = mini.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
        metadataDrag.press(forDuration: 0.1, thenDragTo: metadataDrag.withOffset(CGVector(dx: 30, dy: 20)))
        let compactMoved = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            abs(mini.frame.minX - beforeCompactMove.minX - 30) <= 1 && abs(mini.frame.minY - beforeCompactMove.minY - 20) <= 1
        }, object: nil)
        wait(for: [compactMoved], timeout: 3)
        XCTAssertEqual(mini.frame.size, beforeCompactMove.size)
        let right = mini.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
            .withOffset(CGVector(dx: 2, dy: 0))
        right.press(forDuration: 0.1, thenDragTo: right.withOffset(CGVector(dx: 80, dy: 0)))
        XCTAssertEqual(mini.frame.width, 400, accuracy: 1)
        waitForHeight(155)
        XCTAssertTrue(mini.descendants(matching: .any)["miniPlayer.control.compact"].exists)
        let savedCompactFrame = mini.frame
        app.terminate()
        app.launch()
        XCTAssertTrue(open.waitForExistence(timeout: 10))
        open.click()
        XCTAssertTrue(mini.waitForExistence(timeout: 5))
        waitForHeight(155)
        XCTAssertEqual(mini.frame.width, savedCompactFrame.width, accuracy: 1)
        XCTAssertEqual(mini.frame.minX, savedCompactFrame.minX, accuracy: 1)
        XCTAssertEqual(mini.frame.minY, savedCompactFrame.minY, accuracy: 1)
        XCTAssertTrue(mini.descendants(matching: .any)["miniPlayer.control.compact"].exists)
        let compactBottom = mini.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 1))
            .withOffset(CGVector(dx: 0, dy: 2))
        compactBottom.press(forDuration: 0.1, thenDragTo: compactBottom.withOffset(CGVector(dx: 0, dy: 245)))
        XCTAssertEqual(mini.frame.width, 400, accuracy: 1)
        waitForHeight(400)
        mini.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(mini.waitForNonExistence(timeout: 5))
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        XCTAssertTrue(main.exists)
        open.click()
        XCTAssertTrue(mini.waitForExistence(timeout: 5))
        XCTAssertTrue(main.waitForNonExistence(timeout: 5))
        waitForHeight(400)
        mini.hover()
        XCTAssertTrue(mini.buttons["miniPlayer.control.playPause"].waitForExistence(timeout: 3))
        close.click()
        XCTAssertTrue(mini.waitForNonExistence(timeout: 5))
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        XCTAssertTrue(main.exists)
        open.click()
        XCTAssertTrue(mini.waitForExistence(timeout: 5))
        XCTAssertTrue(main.waitForNonExistence(timeout: 5))
        mini.hover()
        XCTAssertTrue(pin.waitForExistence(timeout: 3))
        XCTAssertEqual(pin.label, "Pin Window")
    }

    func testMiniPlayerTopCornersResizeInsteadOfDraggingTitleBar() {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.MiniPlayerCorners.\(UUID().uuidString)"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }
        let open = app.buttons["player.miniPlayer"]
        XCTAssertTrue(open.waitForExistence(timeout: 10))
        open.click()
        let mini = app.descendants(matching: .any)["miniPlayer.window"]
        XCTAssertTrue(mini.waitForExistence(timeout: 5))
        let beforeMove = mini.frame
        mini.hover()
        let metadataDrag = mini.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 1))
            .withOffset(CGVector(dx: 0, dy: -112))
        metadataDrag.press(forDuration: 0.1, thenDragTo: metadataDrag.withOffset(CGVector(dx: 40, dy: 30)))
        let moved = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            abs(mini.frame.minX - beforeMove.minX - 40) <= 1 && abs(mini.frame.minY - beforeMove.minY - 30) <= 1
        }, object: nil)
        wait(for: [moved], timeout: 3)
        XCTAssertEqual(mini.frame.size.width, beforeMove.width, accuracy: 1)
        XCTAssertEqual(mini.frame.size.height, beforeMove.height, accuracy: 1)
        for left in [true, false] {
            let before = mini.frame
            let corner = mini.coordinate(withNormalizedOffset: CGVector(dx: left ? 0 : 1, dy: 0))
                .withOffset(CGVector(dx: left ? -2 : 2, dy: -2))
            corner.press(forDuration: 0.1, thenDragTo: corner.withOffset(CGVector(dx: left ? -40 : 40, dy: -40)))
            let resized = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                abs(mini.frame.width - before.width - 40) <= 1 && abs(mini.frame.height - before.height - 40) <= 1
            }, object: nil)
            wait(for: [resized], timeout: 3)
            XCTAssertEqual(left ? mini.frame.maxX : mini.frame.minX, left ? before.maxX : before.minX, accuracy: 1)
            XCTAssertEqual(mini.frame.maxY, before.maxY, accuracy: 1)
        }
    }

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testEmptyTracksMessageIsCenteredInListArea() {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.EmptyTracksUITests.\(UUID().uuidString)"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }

        let tracks = app.buttons["sidebar.tracks"]
        XCTAssertTrue(tracks.waitForExistence(timeout: 5))
        tracks.click()

        let message = app.staticTexts["No tracks found"].firstMatch
        XCTAssertTrue(message.waitForExistence(timeout: 5))
        let content = app.descendants(matching: .any)["layout.content"].firstMatch
        XCTAssertTrue(content.exists)
        XCTAssertEqual(message.frame.midX, content.frame.midX, accuracy: 2)
        let options = app.descendants(matching: .any)["tracks.options"].firstMatch
        XCTAssertTrue(options.exists)
        let listTop = options.frame.maxY + 24 // LibraryPageLayout's bottom header padding.
        XCTAssertEqual(message.frame.midY, (listTop + content.frame.maxY) / 2, accuracy: 2)
    }

    func testTracksFilterOpensOptionsMenu() {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.TracksFilterUITests.\(UUID().uuidString)"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }

        let tracks = app.buttons["sidebar.tracks"]
        XCTAssertTrue(tracks.waitForExistence(timeout: 5))
        tracks.click()

        let filter = app.descendants(matching: .any)["tracks.options"].firstMatch
        XCTAssertTrue(filter.waitForExistence(timeout: 5))
        XCTAssertTrue(filter.isHittable)
        filter.click()

        let sort = app.buttons["Sort By"]
        let columns = app.buttons.matching(NSPredicate(format: "label == %@ AND identifier != %@",
                                                       "Columns", "tracks.options")).firstMatch
        let compact = app.buttons["Compact Mode"]
        XCTAssertTrue(sort.waitForExistence(timeout: 3))
        XCTAssertTrue(columns.exists)
        XCTAssertTrue(compact.exists)

        sort.click()
        let title = app.buttons["Title"]
        XCTAssertTrue(title.waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["Release Date"].exists)
        XCTAssertTrue(app.buttons["Original Date"].exists)
        XCTAssertTrue(app.buttons["Composer"].exists)
        XCTAssertTrue(compact.isHittable)
        let parent = sort.frame
        let submenuX = title.frame.midX
        XCTAssertTrue(submenuX < parent.minX || submenuX > parent.maxX)
        app.buttons["Composer"].click()
        XCTAssertTrue(NSPredicate { _, _ in !title.exists && !compact.exists }.evaluateEventually(timeout: 3))

        filter.click()
        XCTAssertTrue(columns.waitForExistence(timeout: 3))
        columns.click()
        let artist = app.buttons["Artist"]
        XCTAssertTrue(artist.waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["Release Date"].exists)
        XCTAssertTrue(app.buttons["Original Date"].exists)
        XCTAssertTrue(app.buttons["Composer"].exists)
        XCTAssertTrue(compact.isHittable)
        app.typeKey(.leftArrow, modifierFlags: [])
        XCTAssertTrue(NSPredicate { _, _ in !artist.exists && compact.isHittable }.evaluateEventually(timeout: 3))
        compact.click()
        XCTAssertTrue(NSPredicate { _, _ in !compact.exists }.evaluateEventually(timeout: 3))
    }

    func testEntitySearchAcceptsKeyboardInputInSafeAreaBar() {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.EntitySearchUITests.\(UUID().uuidString)"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["sidebar.artists"].waitForExistence(timeout: 5))

        for destination in ["artists", "genres", "composers"] {
            app.buttons["sidebar.\(destination)"].click()
            let search = app.textFields["library.entitySearch"]
            XCTAssertTrue(search.waitForExistence(timeout: 3))
            XCTAssertTrue(search.isHittable)
            search.click()
            search.typeText("glass search")
            XCTAssertEqual(search.value as? String, "glass search")
            search.typeKey("a", modifierFlags: .command)
            search.typeKey(.delete, modifierFlags: [])
            XCTAssertEqual(search.value as? String, "")
        }
    }

    func testArtistDetailsOpensBesideTheSearchableArtistList() throws {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.ArtistDetailsUITests.\(UUID().uuidString)"
        app.launchEnvironment["AIRMEDY_UI_TEST_TRACK_INFO_FIXTURE"] = "1"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }

        let artists = app.buttons["sidebar.artists"]
        XCTAssertTrue(artists.waitForExistence(timeout: 5))
        artists.click()
        let search = app.textFields["library.entitySearch"]
        let artist = app.buttons["library.entity.track-info-fixture-artist"]
        XCTAssertTrue(artist.waitForExistence(timeout: 5))
        search.click()
        search.typeText("a")
        artist.click()

        let groupedTracks = app.scrollViews["groupedAlbumTracks"].firstMatch
        XCTAssertTrue(groupedTracks.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["artistDetail.back"].exists)
        XCTAssertTrue(artist.isHittable)
        XCTAssertTrue(artists.isSelected)
        XCTAssertEqual(search.value as? String, "a")
        XCTAssertGreaterThan(groupedTracks.frame.minX, search.frame.maxX)
        XCTAssertEqual(groupedTracks.tables.count, 1)
        let table = groupedTracks.tables.firstMatch
        let album = table.buttons["Fixture Album"].firstMatch
        let header = table.staticTexts["trackTable.header.title"].firstMatch
        XCTAssertTrue(album.isHittable)
        XCTAssertTrue(header.isHittable)
        let artistTitles = app.staticTexts.matching(NSPredicate(format: "label == %@", "Fixture Artist"))
        let heroTitle = try XCTUnwrap(artistTitles.allElementsBoundByIndex.first {
            $0.frame.minX > search.frame.maxX && $0.frame.minY < album.frame.minY
        })
        XCTAssertEqual(heroTitle.frame.minX, album.frame.minX, accuracy: 1)
        XCTAssertGreaterThanOrEqual(header.frame.minY, album.frame.maxY)

        let screenshot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        screenshot.name = "Artist Hero and album group divider"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    func testDirectArtistDetailsScrollsToSelectionAndRowClickKeepsPosition() {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.EntityScrollUITests.\(UUID().uuidString)"
        app.launchEnvironment["AIRMEDY_UI_TEST_TRACK_INFO_FIXTURE"] = "entity-scroll"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }

        let artists = app.buttons["sidebar.artists"]
        XCTAssertTrue(artists.waitForExistence(timeout: 5))
        artists.click()
        let firstArtist = app.buttons["library.entity.Early Artist 10"]
        let target = app.buttons["library.entity.track-info-fixture-artist"]
        XCTAssertTrue(firstArtist.waitForExistence(timeout: 5))
        XCTAssertFalse(target.isHittable)

        app.buttons["sidebar.tracks"].click()
        let track = app.staticTexts["Drawer Fixture"].firstMatch
        XCTAssertTrue(track.waitForExistence(timeout: 5))
        track.rightClick()
        let goToArtist = app.buttons["Go to Artist"].firstMatch
        XCTAssertTrue(goToArtist.waitForExistence(timeout: 5))
        goToArtist.click()
        XCTAssertTrue(NSPredicate { _, _ in target.isHittable && target.isSelected }.evaluateEventually(timeout: 5))
        XCTAssertFalse(firstArtist.isHittable)

        let neighbor = app.buttons["library.entity.Early Artist 48"]
        XCTAssertTrue(neighbor.isHittable)
        let originalY = neighbor.frame.minY
        neighbor.click()
        XCTAssertTrue(NSPredicate { _, _ in neighbor.isSelected }.evaluateEventually(timeout: 5))
        let tracks = app.scrollViews["groupedAlbumTracks"].firstMatch
        XCTAssertTrue(tracks.staticTexts["Entity Scroll Fixture"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(neighbor.frame.minY, originalY, accuracy: 1)
    }

    func testGenreAndComposerHeroesOmitArtworkAndKeepArtistHeroHeight() throws {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.EntityDetailsUITests.\(UUID().uuidString)"
        app.launchEnvironment["AIRMEDY_UI_TEST_TRACK_INFO_FIXTURE"] = "1"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }

        var artistTitleFrame: CGRect?
        var artistTableTop: CGFloat?
        for (sidebar, sectionTitle, id, title) in [
            ("artists", "Artists", "artist", "Fixture Artist"),
            ("genres", "Genres", "genre", "Fixture Genre"),
            ("composers", "Composers", "composer", "Fixture Composer"),
        ] {
            let destination = app.buttons["sidebar.\(sidebar)"]
            XCTAssertTrue(destination.waitForExistence(timeout: 5))
            destination.click()
            let heading = app.staticTexts["library.entityTitle"]
            XCTAssertTrue(heading.waitForExistence(timeout: 5))
            XCTAssertEqual(heading.label, sectionTitle)
            let search = app.textFields["library.entitySearch"]
            let row = app.buttons["library.entity.track-info-fixture-\(id)"]
            XCTAssertTrue(row.waitForExistence(timeout: 5))
            search.click()
            search.typeText("i")
            row.click()

            let tracks = app.scrollViews["groupedAlbumTracks"].firstMatch
            XCTAssertTrue(tracks.waitForExistence(timeout: 5))
            let table = tracks.tables.firstMatch
            XCTAssertTrue(table.buttons["Fixture Album"].firstMatch.isHittable)
            XCTAssertTrue(table.staticTexts["Drawer Fixture"].firstMatch.exists)
            XCTAssertTrue(destination.isSelected)
            XCTAssertEqual(search.value as? String, "i")
            let heroTitle = try XCTUnwrap(app.staticTexts.matching(
                NSPredicate(format: "label == %@", title)
            ).allElementsBoundByIndex.first { $0.frame.minX > search.frame.maxX })
            if let artistTitleFrame, let artistTableTop {
                XCTAssertEqual(artistTitleFrame.minX - heroTitle.frame.minX, 202.8 * 0.6 + 24, accuracy: 1)
                XCTAssertEqual(heroTitle.frame.minY, artistTitleFrame.minY, accuracy: 1)
                XCTAssertEqual(tracks.frame.minY, artistTableTop, accuracy: 1)
            } else {
                artistTitleFrame = heroTitle.frame
                artistTableTop = tracks.frame.minY
            }
        }
    }

    func testTracksAndAlbumsRestoreScrollPositionAfterSidebarNavigation() {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.LibraryScroll.\(UUID().uuidString)"
        app.launchEnvironment["AIRMEDY_UI_TEST_LIBRARY_SCROLL_FIXTURE"] = "1"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }

        let home = app.buttons["sidebar.home"]
        let tracks = app.buttons["sidebar.tracks"]
        let albums = app.buttons["sidebar.albums"]
        XCTAssertTrue(tracks.waitForExistence(timeout: 5))

        func assertRestores(_ destination: XCUIElement, first: XCUIElement, last: XCUIElement,
                            delta: CGFloat, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(first.waitForExistence(timeout: 5), file: file, line: line)
            XCTAssertFalse(last.isHittable, file: file, line: line)
            first.scroll(byDeltaX: 0, deltaY: delta)
            XCTAssertTrue(last.wait(for: \.isHittable, toEqual: true, timeout: 5), file: file, line: line)
            let y = last.frame.minY
            home.click()
            destination.click()
            XCTAssertTrue(last.wait(for: \.isHittable, toEqual: true, timeout: 5), file: file, line: line)
            XCTAssertEqual(last.frame.minY, y, accuracy: 2, file: file, line: line)
            XCTAssertFalse(first.isHittable, file: file, line: line)
        }

        tracks.click()
        assertRestores(tracks, first: app.staticTexts["Scroll Track 10"].firstMatch,
                       last: app.staticTexts["Scroll Track 59"].firstMatch, delta: -3_000)

        albums.click()
        let firstAlbum = app.staticTexts["Scroll Album 10"].firstMatch
        let lastAlbum = app.staticTexts["Scroll Album 59"].firstMatch
        assertRestores(albums, first: firstAlbum, last: lastAlbum, delta: -18_000)

        app.buttons["albums.options"].click()
        app.buttons["Layout"].click()
        app.buttons["List"].click()
        assertRestores(albums, first: firstAlbum, last: lastAlbum, delta: -3_000)
    }

    func testAlbumsDestinationShowsSearchAndEmptyLibrary() {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.AlbumsUITests.\(UUID().uuidString)"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }

        let albums = app.buttons["sidebar.albums"]
        XCTAssertTrue(albums.waitForExistence(timeout: 5))
        albums.click()
        let emptyMessage = app.staticTexts["No albums found"]
        XCTAssertTrue(emptyMessage.waitForExistence(timeout: 5))
        let search = app.textFields["albums.search"]
        XCTAssertTrue(search.isHittable)
        let clear = app.buttons["Clear Text"]
        XCTAssertFalse(clear.exists)
        search.click()
        search.typeText("123")
        XCTAssertEqual(search.value as? String, "123")
        XCTAssertTrue(clear.waitForExistence(timeout: 3))
        clear.click()
        XCTAssertTrue(clear.waitForNonExistence(timeout: 3))
        app.typeText("456")
        XCTAssertEqual(search.value as? String, "456")
        emptyMessage.click()
        app.typeKey("7", modifierFlags: [])
        XCTAssertEqual(search.value as? String, "456")
        XCTAssertTrue(app.descendants(matching: .any)["albums.options"].firstMatch.isHittable)
    }

    func testAlbumDetailHeaderStaysInPlaceWhenSearchHasNoResults() {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.AlbumDetailLayoutUITests.\(UUID().uuidString)"
        app.launchEnvironment["AIRMEDY_UI_TEST_TRACK_INFO_FIXTURE"] = "1"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["sidebar.artists"].waitForExistence(timeout: 5))
        app.buttons["sidebar.artists"].click()
        let artist = app.buttons["library.entity.track-info-fixture-artist"]
        XCTAssertTrue(artist.waitForExistence(timeout: 5))
        artist.click()
        let album = app.buttons["Fixture Album"].firstMatch
        XCTAssertTrue(album.waitForExistence(timeout: 5))
        album.click()
        let search = app.textFields["albumDetail.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Drawer Fixture"].firstMatch.waitForExistence(timeout: 5))
        let originalY = search.frame.minY
        search.click()
        search.typeText("no matching album tracks")
        XCTAssertTrue(NSPredicate { _, _ in
            !app.staticTexts["Drawer Fixture"].firstMatch.exists
        }.evaluateEventually(timeout: 3))
        XCTAssertEqual(search.frame.minY, originalY, accuracy: 1)
    }

    func testAlbumsOptionsUsesSharedMenuAndEnablesColumnsInListMode() {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.AlbumsOptionsUITests.\(UUID().uuidString)"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }

        let albums = app.buttons["sidebar.albums"]
        XCTAssertTrue(albums.waitForExistence(timeout: 5))
        albums.click()
        let options = app.buttons["albums.options"]
        XCTAssertTrue(options.waitForExistence(timeout: 3))
        options.click()

        let layout = app.buttons["Layout"]
        XCTAssertTrue(layout.waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["Sort By"].exists)
        let compact = app.buttons["Compact Mode"]
        XCTAssertFalse(compact.exists)
        let columns = app.buttons.matching(NSPredicate(format: "label == %@ AND identifier != %@",
                                                       "Columns", "albums.options")).firstMatch
        XCTAssertTrue(columns.exists)
        XCTAssertFalse(columns.isEnabled)
        layout.click()
        let list = app.buttons["List"]
        XCTAssertTrue(list.waitForExistence(timeout: 3))
        list.click()
        XCTAssertTrue(NSPredicate { _, _ in !layout.exists }.evaluateEventually(timeout: 3))

        options.click()
        XCTAssertTrue(columns.waitForExistence(timeout: 3))
        XCTAssertTrue(columns.isEnabled)
        XCTAssertTrue(compact.exists)
        XCTAssertFalse(compact.isSelected)
        compact.click()
        XCTAssertTrue(NSPredicate { _, _ in !compact.exists }.evaluateEventually(timeout: 3))

        options.click()
        XCTAssertTrue(compact.waitForExistence(timeout: 3))
        XCTAssertTrue(compact.isSelected)
        columns.click()
        XCTAssertTrue(app.buttons["Date Added"].waitForExistence(timeout: 3))
    }

    func testFullscreenBackgroundAndDismissal() {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.FullscreenUITests.\(UUID().uuidString)"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }
        let open = app.buttons["player.fullscreen"]
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        open.click()
        let close = app.buttons["fullscreen.close"]
        XCTAssertTrue(close.waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["sidebar.settings"].isHittable)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(open.waitForExistence(timeout: 3))
        open.click()
        XCTAssertTrue(close.wait(for: \.isHittable, toEqual: true, timeout: 5))
        close.click()
        let settings = app.buttons["sidebar.settings"]
        XCTAssertTrue(settings.wait(for: \.isHittable, toEqual: true, timeout: 5))
        settings.click()
        app.buttons["settings.category.playback"].click()
        let artwork = app.buttons["playback.fullscreenVinyl"]
        XCTAssertTrue(artwork.waitForExistence(timeout: 3))
        XCTAssertEqual(artwork.value as? String, "Square cover")
        artwork.click()
        XCTAssertTrue(app.buttons["Square cover"].exists)
        app.buttons["Vinyl record"].click()
        XCTAssertEqual(artwork.value as? String, "Vinyl record")
        let mode = app.buttons["playback.fullscreenBackground"]
        XCTAssertTrue(mode.waitForExistence(timeout: 3))
        XCTAssertEqual(mode.value as? String, "Living artwork")
        mode.click()
        app.buttons["Solid"].click()
        XCTAssertEqual(mode.value as? String, "Solid")
        open.click()
        XCTAssertTrue(close.wait(for: \.isHittable, toEqual: true, timeout: 5))
        close.click()
        XCTAssertTrue(app.buttons["settings.category.playback"].wait(for: \.isSelected, toEqual: true, timeout: 5))
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["sidebar.settings"].waitForExistence(timeout: 5))
        app.buttons["sidebar.settings"].click()
        app.buttons["settings.category.playback"].click()
        XCTAssertTrue(mode.waitForExistence(timeout: 3))
        XCTAssertEqual(mode.value as? String, "Solid")
        XCTAssertEqual(artwork.value as? String, "Vinyl record")
        artwork.click()
        app.buttons["Square cover"].click()
        XCTAssertEqual(artwork.value as? String, "Square cover")
        mode.click()
        app.buttons["Living artwork"].click()
        open.click()
        XCTAssertTrue(close.waitForExistence(timeout: 3))
    }

    func testFullscreenPanelsKeepIndependentDrawerAndArtworkSize() {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.FullscreenPanels.\(UUID().uuidString)"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }
        let open = app.buttons["player.fullscreen"]
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        let drawerLyrics = app.buttons["layout.toggle.lyrics"]
        drawerLyrics.click()
        XCTAssertTrue(drawerLyrics.isSelected)
        open.click()
        let artwork = app.descendants(matching: .any)["fullscreen.artwork"].firstMatch
        XCTAssertTrue(artwork.waitForExistence(timeout: 3))
        let window = app.windows.firstMatch
        XCTAssertTrue(NSPredicate { _, _ in
            abs(artwork.frame.midX - window.frame.midX) < 2
        }.evaluateEventually(timeout: 3))
        let size = artwork.frame.size
        let tabs = app.descendants(matching: .any)["fullscreen.tabs"]
        XCTAssertTrue(tabs.exists)
        let lyrics = tabs.buttons["Lyrics"]
        let queue = tabs.buttons["Up Next"]
        lyrics.click()
        let lyricsPanel = app.groups["fullscreen.panel.lyrics"]
        XCTAssertTrue(lyricsPanel.waitForExistence(timeout: 3))
        XCTAssertTrue(NSPredicate { _, _ in
            artwork.frame.midX < window.frame.midX - 100
        }.evaluateEventually(timeout: 3))
        let sizeWithLyrics = artwork.frame.size
        XCTAssertEqual(sizeWithLyrics.width, size.width, accuracy: 0.5)
        XCTAssertEqual(sizeWithLyrics.height, size.height, accuracy: 0.5)
        queue.click()
        let closeQueue = app.buttons["fullscreen.panel.close.queue"]
        XCTAssertTrue(closeQueue.waitForExistence(timeout: 3))
        XCTAssertFalse(lyricsPanel.exists)
        lyrics.click()
        XCTAssertTrue(lyricsPanel.waitForExistence(timeout: 3))
        queue.click()
        XCTAssertTrue(closeQueue.waitForExistence(timeout: 3))
        app.buttons["fullscreen.close"].click()
        XCTAssertTrue(app.buttons["layout.toggle.queue"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["layout.toggle.queue"].isSelected)
        XCTAssertTrue(drawerLyrics.isSelected)
        app.buttons["layout.closeDrawer"].click()
        open.click()
        XCTAssertTrue(NSPredicate { _, _ in
            !closeQueue.exists && !queue.isSelected && !lyrics.isSelected
                && abs(artwork.frame.midX - window.frame.midX) < 2
        }.evaluateEventually(timeout: 3))
        queue.click()
        XCTAssertTrue(closeQueue.waitForExistence(timeout: 3))
        XCTAssertTrue(queue.isSelected)
        queue.click()
        XCTAssertTrue(NSPredicate { _, _ in
            !closeQueue.exists && abs(artwork.frame.midX - window.frame.midX) < 2
        }.evaluateEventually(timeout: 3))
        XCTAssertEqual(artwork.frame.size, size)
        lyrics.click()
        XCTAssertTrue(lyricsPanel.waitForExistence(timeout: 3))
        XCTAssertTrue(lyrics.isSelected)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(app.buttons["sidebar.settings"].isHittable)
        open.click()
        XCTAssertTrue(NSPredicate { _, _ in !lyricsPanel.exists && !lyrics.isSelected }.evaluateEventually(timeout: 3))
        lyrics.click()
        XCTAssertTrue(lyricsPanel.waitForExistence(timeout: 3))
        XCTAssertTrue(lyrics.isSelected)
        lyrics.click()
        XCTAssertTrue(NSPredicate { _, _ in !lyricsPanel.exists }.evaluateEventually(timeout: 3))
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(app.buttons["sidebar.settings"].isHittable)
    }

    func testFullscreenQueueRevealsReordersAndPlaysExistingRows() {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.FullscreenQueue.\(UUID().uuidString)"
        app.launchEnvironment["AIRMEDY_UI_TEST_QUEUE_FIXTURE"] = "1"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }
        let playbackError = app.buttons["OK"].firstMatch
        XCTAssertTrue(playbackError.waitForExistence(timeout: 5))
        playbackError.click()
        app.buttons["player.fullscreen"].click()

        let queue = app.descendants(matching: .any)["fullscreen.tabs"].buttons["Up Next"]
        XCTAssertTrue(queue.waitForExistence(timeout: 3))
        queue.click()
        let panel = app.groups["fullscreen.panel.queue"]
        let table = panel.tables.firstMatch
        XCTAssertTrue(table.waitForExistence(timeout: 3))
        let current = table.staticTexts["Queue Track 32"]
        let next = table.staticTexts["Queue Track 33"]
        let following = table.staticTexts["Queue Track 34"]
        XCTAssertTrue(current.wait(for: \.isHittable, toEqual: true, timeout: 3))
        XCTAssertTrue(next.isHittable)
        XCTAssertTrue(following.isHittable)
        XCTAssertLessThan(next.frame.midY, following.frame.midY)
        let grip = next.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
            .withOffset(CGVector(dx: table.frame.minX + 14 - next.frame.minX, dy: 0))
        grip.click(forDuration: 0.15, thenDragTo: grip.withOffset(CGVector(dx: 0, dy: following.frame.midY - next.frame.midY)))
        XCTAssertTrue(NSPredicate { _, _ in
            next.isHittable && following.isHittable && following.frame.midY < next.frame.midY
        }.evaluateEventually(timeout: 3))

        table.scroll(byDeltaX: 0, deltaY: -2_500)
        XCTAssertTrue(current.wait(for: \.isHittable, toEqual: false, timeout: 3))
        panel.buttons["fullscreen.queue.scrollToCurrent"].click()
        XCTAssertTrue(current.wait(for: \.isHittable, toEqual: true, timeout: 3))
        table.scroll(byDeltaX: 0, deltaY: -2_500)
        XCTAssertTrue(current.wait(for: \.isHittable, toEqual: false, timeout: 3))
        queue.click()
        queue.click()
        XCTAssertTrue(current.wait(for: \.isHittable, toEqual: true, timeout: 3))

        next.doubleClick()
        // Selecting a queued item attempts to play its unavailable fixture file.
        XCTAssertTrue(playbackError.waitForExistence(timeout: 5))
    }

    func testFullscreenQueueRestoresSelectionAfterRightClickMenuCloses() {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.FullscreenQueueMenu.\(UUID().uuidString)"
        app.launchEnvironment["AIRMEDY_UI_TEST_QUEUE_FIXTURE"] = "1"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }
        let restoreError = app.buttons["OK"].firstMatch
        XCTAssertTrue(restoreError.waitForExistence(timeout: 5))
        restoreError.click()
        app.buttons["player.fullscreen"].click()
        let queue = app.descendants(matching: .any)["fullscreen.tabs"].buttons["Up Next"]
        XCTAssertTrue(queue.waitForExistence(timeout: 3))
        queue.click()

        let panel = app.groups["fullscreen.panel.queue"]
        let table = panel.tables.firstMatch
        XCTAssertTrue(table.waitForExistence(timeout: 3))
        let rows = table.descendants(matching: .tableRow)
        let first = rows.containing(.staticText, identifier: "Queue Track 32").firstMatch
        let clicked = rows.containing(.staticText, identifier: "Queue Track 34").firstMatch
        first.staticTexts["Queue Track 32"].click()
        XCTAssertFalse(first.isSelected)
        clicked.staticTexts["Queue Track 34"].rightClick()
        let remove = app.buttons["Remove from Queue"].firstMatch
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        XCTAssertTrue(clicked.isSelected)
        XCTAssertFalse(first.isSelected)

        panel.buttons["fullscreen.queue.scrollToCurrent"].click()
        XCTAssertTrue(remove.waitForNonExistence(timeout: 5))
        XCTAssertFalse(clicked.isSelected)
        XCTAssertFalse(first.isSelected)
    }

    func testFullscreenCloseButtonTracksNativeFullscreen() {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.FullscreenPosition.\(UUID().uuidString)"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }
        let open = app.buttons["player.fullscreen"]
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        open.click()
        let close = app.buttons["fullscreen.close"]
        XCTAssertTrue(close.waitForExistence(timeout: 3))
        let window = app.windows.firstMatch
        let normalInset = close.frame.minY - window.frame.minY
        let title = app.staticTexts["fullscreen.nowPlaying"]
        let tabs = app.descendants(matching: .any)["fullscreen.tabs"]
        XCTAssertEqual(app.staticTexts.matching(identifier: "fullscreen.nowPlaying").count, 1)
        XCTAssertEqual(title.frame.midY, tabs.frame.midY, accuracy: 2)
        XCTAssertEqual(close.frame.midY - title.frame.midY, 16, accuracy: 2)
        app.typeKey("f", modifierFlags: [.control, .command])
        let movedUp = NSPredicate { _, _ in
            close.frame.minY - window.frame.minY < normalInset - 20
        }
        expectation(for: movedUp, evaluatedWith: close)
        waitForExpectations(timeout: 8)
        XCTAssertTrue(close.isHittable)
        XCTAssertEqual(close.frame.midY, title.frame.midY, accuracy: 2)
        XCTAssertEqual(title.frame.midY, tabs.frame.midY, accuracy: 2)
        app.typeKey("f", modifierFlags: [.control, .command])
        let restored = NSPredicate { _, _ in
            abs(close.frame.minY - window.frame.minY - normalInset) < 2
        }
        expectation(for: restored, evaluatedWith: close)
        waitForExpectations(timeout: 8)
        XCTAssertTrue(close.isHittable)
    }

    func testQuitAfterStorageStartup() {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.StorageUITests.\(UUID().uuidString)"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["sidebar.settings"].waitForExistence(timeout: 5))
        app.typeKey("q", modifierFlags: .command)
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 5))
    }

    func testIdlePlayerFooterUpdatesWhenLanguageChanges() {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.FooterLanguageUITests.\(UUID().uuidString)"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }

        let footer = app.descendants(matching: .any)["layout.footer"].firstMatch
        XCTAssertTrue(footer.staticTexts["Playback"].waitForExistence(timeout: 5))
        XCTAssertTrue(footer.staticTexts["Select a track"].exists)

        app.buttons["sidebar.settings"].click()
        let language = app.buttons["appearance.language"]
        XCTAssertTrue(language.waitForExistence(timeout: 5))
        language.click()
        app.buttons["Tiếng Việt"].click()
        XCTAssertTrue(footer.staticTexts["Phát lại"].waitForExistence(timeout: 5))
        XCTAssertTrue(footer.staticTexts["Chọn bài hát"].exists)

        language.click()
        app.buttons["Français"].click()
        XCTAssertTrue(footer.staticTexts["Lecture"].waitForExistence(timeout: 5))
        XCTAssertTrue(footer.staticTexts["Sélectionnez une piste"].exists)
    }

    func testAppearanceSettingsPersistAcrossLaunches() {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.ThemeUITests.\(UUID().uuidString)"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        XCTAssertTrue(app.buttons["sidebar.settings"].waitForExistence(timeout: 5))
        defer { app.terminate() }
        app.buttons["sidebar.settings"].click()
        let language = app.buttons["appearance.language"]
        XCTAssertTrue(language.waitForExistence(timeout: 5))
        language.click()
        app.buttons["Tiếng Việt"].click()
        XCTAssertEqual(language.value as? String, "Tiếng Việt")
        let theme = app.buttons["appearance.theme"]
        XCTAssertTrue(theme.waitForExistence(timeout: 5))
        let content = app.descendants(matching: .any)["settings.content"].firstMatch.frame
        let expectedRight = content.midX + min(content.width - 64, 768) / 2 - 20
        XCTAssertEqual(language.frame.maxX, expectedRight, accuracy: 5)
        XCTAssertEqual(theme.frame.maxX, expectedRight, accuracy: 5)
        for name in ["Sáng", "Tối", "Đen", "Hệ thống", "Đen"] {
            theme.click()
            app.buttons[name].click()
            XCTAssertEqual(theme.value as? String, name)
        }
        let blue = app.buttons["appearance.preset.#2563EB"]
        blue.click()
        XCTAssertTrue(blue.isSelected)
        XCTAssertTrue(app.descendants(matching: .any)["appearance.customColor"].firstMatch.exists)

        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["sidebar.settings"].waitForExistence(timeout: 5))
        app.buttons["sidebar.settings"].click()
        XCTAssertTrue(theme.waitForExistence(timeout: 5))
        XCTAssertEqual(language.value as? String, "Tiếng Việt")
        XCTAssertEqual(theme.value as? String, "Đen")
        XCTAssertTrue(blue.isSelected)
    }

    func testMainWindowStaysUniqueAndReopensAfterClosing() {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.SingleWindow.\(UUID().uuidString)"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["sidebar.settings"].waitForExistence(timeout: 5))

        app.typeKey("n", modifierFlags: .command)
        XCTAssertEqual(app.windows.count, 1)

        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(app.windows.firstMatch.waitForNonExistence(timeout: 5))
        XCTAssertEqual(app.state, .runningForeground)
        app.typeKey(",", modifierFlags: .command)
        XCTAssertTrue(app.buttons["appearance.language"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.windows.count, 1)
    }

    func testGeneralBehaviorSettingsWithoutSystemIntegrations() {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.Updates.\(UUID().uuidString)"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }

        XCTAssertTrue(app.buttons["sidebar.settings"].waitForExistence(timeout: 5))
        app.buttons["sidebar.settings"].click()
        let startAtLogin = app.descendants(matching: .any)["behavior.startAtLogin"].firstMatch
        let automatic = app.descendants(matching: .any)["updates.automatic"].firstMatch
        let appearance = app.buttons["appearance.language"]
        XCTAssertTrue(startAtLogin.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Automatically launch Airmedy when you sign in"].exists)
        XCTAssertTrue(automatic.waitForExistence(timeout: 5))
        XCTAssertTrue(appearance.waitForExistence(timeout: 5))
        XCTAssertFalse(startAtLogin.isEnabled)
        XCTAssertFalse(automatic.isEnabled)
        XCTAssertLessThan(startAtLogin.frame.midY, automatic.frame.midY)
        XCTAssertLessThan(automatic.frame.midY, appearance.frame.midY)
        let content = app.descendants(matching: .any)["settings.content"].firstMatch.frame
        let expectedRight = content.midX + min(content.width - 64, 768) / 2 - 20
        XCTAssertEqual(startAtLogin.frame.maxX, expectedRight, accuracy: 5)
        XCTAssertEqual(automatic.frame.maxX, expectedRight, accuracy: 5)

        app.menuBars.menuBarItems["Airmedy"].click()
        let check = app.menuBars.menuItems["Check for Updates…"]
        XCTAssertTrue(check.exists)
        XCTAssertFalse(check.isEnabled)
        app.typeKey(XCUIKeyboardKey.escape.rawValue, modifierFlags: [])
    }

    func testSettingsShortcutOpensGeneralInMainWindow() {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.SettingsShortcut.\(UUID().uuidString)"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["sidebar.settings"].waitForExistence(timeout: 5))
        app.typeKey(",", modifierFlags: .command)
        XCTAssertTrue(app.buttons["appearance.language"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["settings.category.general"].isSelected)
        app.buttons["settings.category.library"].click()
        XCTAssertTrue(app.buttons["library.addFolder"].exists)
        app.typeKey(",", modifierFlags: .command)
        XCTAssertTrue(app.buttons["appearance.language"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["settings.category.general"].isSelected)
        XCTAssertEqual(app.windows.count, 1)
    }

    func testNavigationMenuReplacesViewAndOpensSettings() throws {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.NavigationMenu.\(UUID().uuidString)"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["sidebar.settings"].waitForExistence(timeout: 5))

        let menus = app.menuBars.menuBarItems
        let menu = menus["Navigation"]
        let menuTitles = menus.allElementsBoundByIndex.map(\.title)
        let editIndex = try XCTUnwrap(menuTitles.firstIndex(of: "Edit"))
        XCTAssertEqual(Array(menuTitles.dropFirst(editIndex).prefix(5)), ["Edit", "Playback", "Audio", "Navigation", "Window"])
        XCTAssertFalse(menuTitles.contains("View"))

        menu.click()
        let items = menu.menuItems
        XCTAssertEqual(items.allElementsBoundByIndex.map(\.title),
                       ["Library", "Integrations", "Playback", "Mobile"])
        items["Library"].click()
        XCTAssertTrue(app.buttons["library.addFolder"].waitForExistence(timeout: 5))

        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(app.windows.firstMatch.waitForNonExistence(timeout: 5))
        menu.click()
        items["Library"].click()
        XCTAssertTrue(app.buttons["library.addFolder"].waitForExistence(timeout: 5))

        app.buttons["settings.category.general"].click()
        app.buttons["appearance.language"].click()
        app.buttons["Tiếng Việt"].click()
        let localizedMenu = menus["Điều hướng"]
        XCTAssertTrue(localizedMenu.waitForExistence(timeout: 5))
        XCTAssertFalse(menus["View"].exists)
        localizedMenu.click()
        XCTAssertEqual(localizedMenu.menuItems.allElementsBoundByIndex.map(\.title),
                       ["Thư viện", "Tích hợp", "Phát lại", "Di động"])
        localizedMenu.menuItems["Di động"].click()
        XCTAssertTrue(app.buttons["settings.category.mobile_devices"].wait(for: \.isSelected, toEqual: true, timeout: 5))
    }

    func testPlaybackMenuControlsPlayer() {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.PlaybackMenu.\(UUID().uuidString)"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }

        let mute = app.buttons["player.mute"]
        XCTAssertTrue(mute.waitForExistence(timeout: 5))
        let menu = app.menuBars.menuBarItems["Playback"]
        menu.click()
        let items = menu.menuItems
        XCTAssertEqual(items.allElementsBoundByIndex.map(\.title).filter { !$0.isEmpty },
                       ["Play/Pause", "Next Track", "Previous Track", "Fast Forward", "Rewind", "Increase Volume",
                        "Decrease Volume", "Mute", "Shuffle", "Repeat"])
        items["Mute"].click()
        XCTAssertTrue(mute.wait(for: \.label, toEqual: "Unmute", timeout: 5))
        app.typeKey(XCUIKeyboardKey.downArrow.rawValue, modifierFlags: [.command, .option])
        XCTAssertTrue(mute.wait(for: \.label, toEqual: "Mute", timeout: 5))

        app.typeKey(",", modifierFlags: .command)
        app.buttons["settings.category.library"].click()
        let input = app.textFields["library.delimiters.artists.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.click()
        input.typeText("a b")
        XCTAssertEqual(input.value as? String, "a b")
    }

    func testSettingsCategories() {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.SettingsUITests.\(UUID().uuidString)"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        XCTAssertTrue(app.buttons["sidebar.settings"].waitForExistence(timeout: 5))
        defer { app.terminate() }

        app.buttons["sidebar.settings"].click()
        XCTAssertTrue(app.buttons["appearance.language"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["settings.category.general"].isSelected)
        XCTAssertFalse(app.buttons["settings.category.remote"].exists)
        for key in ["library", "integrations", "playback", "mobile_devices", "about", "general"] {
            let button = app.buttons["settings.category.\(key)"]
            XCTAssertTrue(button.isHittable)
            button.click()
            if key == "library" {
                XCTAssertTrue(app.buttons["library.addFolder"].exists)
            } else if key == "integrations" {
                XCTAssertTrue(app.staticTexts["Last.fm"].exists)
            } else if key == "playback" {
                XCTAssertFalse(app.buttons["equalizer.open"].exists)
            } else if key == "mobile_devices" {
                XCTAssertTrue(app.staticTexts["TRUSTED DEVICES"].exists)
            } else if key == "general" {
                XCTAssertTrue(app.buttons["appearance.language"].exists)
            }
            XCTAssertTrue(button.isSelected)
        }
        let categories = app.descendants(matching: .any)["settings.categories"].firstMatch
        let content = app.descendants(matching: .any)["settings.content"].firstMatch
        XCTAssertEqual(categories.frame.width, 224, accuracy: 1)
        XCTAssertGreaterThan(content.frame.minX, categories.frame.maxX)
        XCTAssertTrue(app.buttons["layout.toggle.queue"].exists)
    }

    func testAboutSettings() {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.AboutSettings.\(UUID().uuidString)"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }

        let settings = app.buttons["sidebar.settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.click()
        app.buttons["settings.category.about"].click()

        let content = app.descendants(matching: .any)["settings.content"].firstMatch
        let version = content.staticTexts["settings.about.version"]
        XCTAssertTrue(version.waitForExistence(timeout: 5))
        XCTAssertTrue((version.value as? String)?.hasPrefix("Version ") == true)
        XCTAssertTrue(content.buttons["GitHub Repository"].isHittable)
        XCTAssertTrue(content.buttons["Sponsor"].isHittable)
        let license = content.buttons["License Info"]
        let thirdPartyLicenses = content.buttons["Third-Party Licenses"]
        XCTAssertTrue(license.isHittable)
        XCTAssertTrue(thirdPartyLicenses.isHittable)
        XCTAssertGreaterThan(thirdPartyLicenses.frame.minY, license.frame.minY)
        XCTAssertTrue(content.buttons["Open Application Data Folder"].isEnabled)
        XCTAssertFalse(content.buttons["Check for updates"].exists)
        XCTAssertFalse(content.staticTexts["Support Development"].exists)

        let screenshot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        screenshot.name = "About settings"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    func testSettingsUseSelectedLanguage() {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.SettingsLanguage.\(UUID().uuidString)"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }

        let settings = app.buttons["sidebar.settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.click()
        let language = app.buttons["appearance.language"]
        XCTAssertTrue(language.waitForExistence(timeout: 5))
        language.click()
        app.buttons["Français"].click()

        let content = app.descendants(matching: .any)["settings.content"].firstMatch
        content.scroll(byDeltaX: 0, deltaY: -280)
        XCTAssertTrue(app.staticTexts["Apparence de l’indicateur"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Apparence de la fenêtre"].exists)
        let trayTheme = app.buttons["tray.theme"]
        XCTAssertEqual(trayTheme.value as? String, "Système")
        trayTheme.click()
        let light = app.buttons["Clair"]
        XCTAssertTrue(light.waitForExistence(timeout: 5))
        light.click()
        XCTAssertTrue(NSPredicate { _, _ in trayTheme.value as? String == "Clair" }.evaluateEventually(timeout: 5))

        content.scroll(byDeltaX: 0, deltaY: 280)
        language.click()
        app.buttons["Tiếng Việt"].click()
        app.buttons["settings.category.integrations"].click()
        XCTAssertTrue(app.staticTexts["GHI NHẬN LƯỢT NGHE"].waitForExistence(timeout: 5))
        content.scroll(byDeltaX: 0, deltaY: -470)
        XCTAssertTrue(app.staticTexts["Nhà cung cấp lời bài hát"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["settings.lyricsPlugins.install"].label, "Cài đặt từ ZIP")
        XCTAssertTrue(app.staticTexts["Thứ tự ưu tiên định dạng"].exists)
        XCTAssertTrue(app.staticTexts["Lời đồng bộ (LRC)"].exists)
        let reorder = app.descendants(matching: .any)["settings.lyricsPlugins.reorder.LRC"].firstMatch
        XCTAssertEqual(reorder.label, "Đổi thứ tự Lời đồng bộ (LRC)")

        let audioMenu = app.menuBars.menuBarItems["Âm thanh"]
        audioMenu.click()
        audioMenu.menuItems["Bộ cân bằng âm"].click()
        XCTAssertTrue(app.windows["Bộ cân bằng âm"].waitForExistence(timeout: 5))
        let profiles = app.buttons["equalizer.profilePicker"]
        XCTAssertTrue(profiles.waitForExistence(timeout: 5))
        XCTAssertEqual(profiles.value as? String, "Phẳng")
        profiles.click()
        let classical = app.buttons["Cổ điển"]
        XCTAssertTrue(classical.waitForExistence(timeout: 5))
        classical.click()
        XCTAssertTrue(NSPredicate { _, _ in profiles.value as? String == "Cổ điển" }.evaluateEventually(timeout: 5))
        let menu = app.descendants(matching: .any)["equalizer.profileMenu"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        menu.click()
        let newProfile = app.buttons["equalizer.newProfile"]
        XCTAssertTrue(newProfile.waitForExistence(timeout: 5))
        XCTAssertEqual(newProfile.label, "Hồ sơ mới")
        newProfile.click()

        let name = app.textFields["equalizer.profileName"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Hồ sơ mới"].exists)
        XCTAssertEqual(name.placeholderValue, "Tên hồ sơ")
        XCTAssertTrue(app.buttons["Thêm hồ sơ"].exists)
        XCTAssertTrue(app.buttons["Hủy"].exists)
    }

    func testAudioMenuTogglesSharePlaybackSettings() {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.AudioMenu.\(UUID().uuidString)"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }

        XCTAssertTrue(app.buttons["sidebar.settings"].waitForExistence(timeout: 5))
        let audio = app.menuBars.menuBarItems["Audio"]
        let normalization = audio.menuItems["Volume Normalization"]
        audio.click()
        XCTAssertTrue(normalization.exists)
        XCTAssertFalse(normalization.isEnabled)
        audio.menuItems["Prevent sleep while playing"].click()
        audio.click()
        audio.menuItems["Crossfade"].click()

        app.buttons["sidebar.settings"].click()
        app.buttons["settings.category.library"].click()
        let analysis = app.descendants(matching: .any)["analysis.enabled"].firstMatch
        XCTAssertTrue(analysis.waitForExistence(timeout: 5))
        if !analysis.isHittable {
            app.descendants(matching: .any)["library.settings"].firstMatch.scroll(byDeltaX: 0, deltaY: -350)
        }
        analysis.click()
        audio.click()
        XCTAssertTrue(normalization.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        normalization.click()

        app.buttons["settings.category.playback"].click()
        let toggles = [
            ("Prevent sleep while playing", "playback.preventSleep"),
            ("Crossfade", "playback.crossfade"),
            ("Volume Normalization", "playback.normalization")
        ]
        for (title, identifier) in toggles {
            let setting = app.descendants(matching: .any)[identifier].firstMatch
            XCTAssertTrue(setting.waitForExistence(timeout: 5), title)
            XCTAssertTrue(NSPredicate { _, _ in
                (setting.value as? NSNumber)?.boolValue == true || setting.value as? String == "1"
            }.evaluateEventually(timeout: 5), title)
            audio.click()
            audio.menuItems[title].click()
            XCTAssertTrue(NSPredicate { _, _ in
                (setting.value as? NSNumber)?.boolValue == false || setting.value as? String == "0"
            }.evaluateEventually(timeout: 5), title)
        }
    }

    func testLastFmCallbackKeepsEqualizerClosed() async throws {
        let app = XCUIApplication()
        let suite = "Airmedy.LastFmCallback.\(UUID().uuidString)"
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = suite
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }

        XCTAssertTrue(app.buttons["sidebar.settings"].waitForExistence(timeout: 5))
        let equalizer = app.windows["Equalizer"]
        XCTAssertFalse(equalizer.exists)

        let appURL = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("Airmedy.app")
        let callback = try XCTUnwrap(URL(string: "airmedy://auth"))
        _ = try await NSWorkspace.shared.open([callback], withApplicationAt: appURL, configuration: .init())

        let log = FileManager.default.temporaryDirectory
            .appendingPathComponent("AirmedyUITests-\(suite)", isDirectory: true)
            .appendingPathComponent("logs/airmedy.log")
        XCTAssertTrue(NSPredicate { _, _ in
            (try? String(contentsOf: log, encoding: .utf8))?.contains("Rejected Last.fm callback") == true
        }.evaluateEventually(timeout: 5))
        XCTAssertFalse(equalizer.waitForExistence(timeout: 2))
        XCTAssertTrue(app.windows["Airmedy"].exists)
    }

    func testEqualizerPreampCanBeDragged() throws {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.EqualizerUITests.\(UUID().uuidString)"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }

        XCTAssertTrue(app.buttons["sidebar.settings"].waitForExistence(timeout: 5))
        let window = app.windows["Equalizer"]
        XCTAssertFalse(window.exists)
        let audioMenu = app.menuBars.menuBarItems["Audio"]
        audioMenu.click()
        audioMenu.menuItems["Equalizer"].click()
        XCTAssertTrue(window.waitForExistence(timeout: 5))
        XCTAssertTrue(app.windows["Airmedy"].exists)
        let enabled = window.buttons["equalizer.powerButton"]
        XCTAssertTrue(enabled.waitForExistence(timeout: 5))
        enabled.click()
        XCTAssertTrue(enabled.isSelected)
        let preamp = window.sliders["Preamp"]
        XCTAssertTrue(preamp.waitForExistence(timeout: 5))
        func preampGain() -> Double? {
            let value = preamp.value
            return (value as? NSNumber)?.doubleValue ?? Double(value as? String ?? "")
        }
        let before = try XCTUnwrap(preampGain())
        preamp.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.1, thenDragTo: preamp.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)))
        let after = try XCTUnwrap(preampGain())
        XCTAssertGreaterThan(after, before)
        XCTAssertLessThan(after, 12)

        audioMenu.click()
        audioMenu.menuItems["Equalizer"].click()
        XCTAssertEqual(app.windows.matching(identifier: "Equalizer").count, 1)
        window.buttons[XCUIIdentifierCloseWindow].click()
        XCTAssertTrue(window.waitForNonExistence(timeout: 5))
        audioMenu.click()
        audioMenu.menuItems["Equalizer"].click()
        XCTAssertTrue(window.waitForExistence(timeout: 5))
        XCTAssertTrue(preamp.waitForExistence(timeout: 5))
        XCTAssertTrue(enabled.isSelected)
        XCTAssertEqual(preampGain(), after)
    }

    func testEqualizerProfileMenuMatchesSelectedProfile() {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.EQMenuUITests.\(UUID().uuidString)"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }

        XCTAssertTrue(app.buttons["sidebar.settings"].waitForExistence(timeout: 5))
        let audioMenu = app.menuBars.menuBarItems["Audio"]
        audioMenu.click()
        audioMenu.menuItems["Equalizer"].click()
        let menu = app.descendants(matching: .any)["equalizer.profileMenu"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        menu.click()
        XCTAssertTrue(app.buttons["equalizer.newProfile"].exists)
        XCTAssertFalse(app.buttons["equalizer.renameProfile"].exists)
        XCTAssertFalse(app.buttons["equalizer.deleteProfile"].exists)
        app.buttons["equalizer.newProfile"].click()
        let name = app.textFields["equalizer.profileName"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.click()
        // Keep typed fixtures compatible with the Vietnamese Telex input source.
        let profileName = "My Melody"
        name.typeText(profileName)
        app.buttons["Add Profile"].click()

        let picker = app.descendants(matching: .any)["equalizer.profilePicker"].firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(picker.frame.width, 400)
        expectation(for: NSPredicate(format: "value == %@", profileName), evaluatedWith: picker)
        waitForExpectations(timeout: 5)
        picker.click()
        XCTAssertTrue(app.buttons["Flat"].waitForExistence(timeout: 5))
        app.buttons["Flat"].click()
        picker.click()
        let presets = app.scrollViews.containing(.button, identifier: "Flat").firstMatch
        XCTAssertTrue(presets.waitForExistence(timeout: 5))
        presets.scroll(byDeltaX: 0, deltaY: -1500)
        let customProfile = presets.buttons[profileName]
        XCTAssertTrue(customProfile.waitForExistence(timeout: 5))
        customProfile.click()
        menu.click()
        XCTAssertTrue(app.buttons["equalizer.newProfile"].exists)
        XCTAssertTrue(app.buttons["equalizer.renameProfile"].exists)
        XCTAssertTrue(app.buttons["equalizer.deleteProfile"].exists)
        app.buttons["equalizer.renameProfile"].click()
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.click()
        app.typeKey("a", modifierFlags: .command)
        let renamedProfile = "My Tune"
        name.typeText(renamedProfile)
        app.buttons["Rename Profile"].click()
        expectation(for: NSPredicate(format: "value == %@", renamedProfile), evaluatedWith: picker)
        waitForExpectations(timeout: 5)
        menu.click()
        app.buttons["equalizer.deleteProfile"].click()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        XCTAssertTrue(alert.staticTexts[renamedProfile].exists)
        alert.buttons["Cancel"].click()
        XCTAssertEqual(picker.value as? String, renamedProfile)
        menu.click()
        app.buttons["equalizer.deleteProfile"].click()
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["Delete"].click()
        expectation(for: NSPredicate(format: "value != %@", renamedProfile), evaluatedWith: picker)
        waitForExpectations(timeout: 5)
    }

    func testFooterAndFullscreenVolumeShareSliderInput() throws {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.SliderUITests.\(UUID().uuidString)"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }

        for identifier in ["player.volume", "fullscreen.volume"] {
            if identifier == "fullscreen.volume" { app.buttons["player.fullscreen"].click() }
            let slider = app.sliders[identifier]
            XCTAssertTrue(slider.waitForExistence(timeout: 5))
            XCTAssertEqual(slider.label, "Volume")
            slider.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5))
                .press(forDuration: 0.1, thenDragTo: slider.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5)))
            let dragged = try XCTUnwrap(Double(slider.value as? String ?? ""))
            XCTAssertGreaterThan(dragged, 0)
            XCTAssertLessThan(dragged, 0.8)
            app.typeKey(.leftArrow, modifierFlags: [])
            expectation(for: NSPredicate { _, _ in
                guard let value = Double(slider.value as? String ?? "") else { return false }
                return abs(value - (dragged - 0.01)) < 0.0001
            }, evaluatedWith: slider)
            waitForExpectations(timeout: 3)
        }
    }

    func testStereoWidthCanBeDraggedAndSaved() {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.StereoWidthUITests.\(UUID().uuidString)"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }

        XCTAssertTrue(app.buttons["sidebar.settings"].waitForExistence(timeout: 5))
        app.buttons["sidebar.settings"].click()
        app.buttons["settings.category.playback"].click()
        let width = app.sliders["Stereo Width"]
        XCTAssertTrue(width.waitForExistence(timeout: 5))
        XCTAssertTrue(width.isEnabled)
        width.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.1, thenDragTo: width.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.5)))
        let dragged = Double(width.value as? String ?? "")
        XCTAssertGreaterThan(dragged ?? 0, 100)

        app.buttons["settings.category.general"].click()
        app.buttons["settings.category.playback"].click()
        let saved = app.sliders["Stereo Width"]
        XCTAssertTrue(saved.waitForExistence(timeout: 5))
        XCTAssertEqual(Double(saved.value as? String ?? ""), dragged?.rounded())
    }

    func testLibrarySettingsPersistedControls() {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.LibraryUITests.\(UUID().uuidString)"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        XCTAssertTrue(app.buttons["sidebar.settings"].waitForExistence(timeout: 5))
        defer { app.terminate() }
        app.buttons["sidebar.settings"].click()
        app.buttons["settings.category.library"].click()

        XCTAssertTrue(app.staticTexts["library.empty"].exists ||
                      app.descendants(matching: .any)["library.empty"].firstMatch.exists)
        XCTAssertFalse(app.buttons["library.sync"].isEnabled)
        XCTAssertFalse(app.buttons["library.optimize"].isEnabled)
        let interval = app.buttons["library.interval"]
        XCTAssertEqual(interval.value as? String, "Every hour")
        interval.click()
        app.buttons["Manual only"].click()
        XCTAssertEqual(interval.value as? String, "Manual only")

        let input = app.textFields["library.delimiters.artists.input"]
        if !input.isHittable {
            app.descendants(matching: .any)["library.settings"].firstMatch
                .scroll(byDeltaX: 0, deltaY: -200)
        }
        input.click()
        app.typeText("pipe\r")
        let remove = app.buttons["library.delimiters.artists.remove.pipe"]
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["library.pendingResync"].exists)
        app.typeText("pipe\r")
        XCTAssertTrue(app.staticTexts["library.delimiters.artists.error"].exists)
        remove.click()
        XCTAssertTrue(remove.waitForNonExistence(timeout: 5))

        app.buttons["sidebar.home"].click()
        app.buttons["sidebar.settings"].click()
        app.buttons["settings.category.library"].click()
        XCTAssertEqual(app.buttons["library.interval"].value as? String, "Manual only")

        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["sidebar.settings"].waitForExistence(timeout: 5))
        app.buttons["sidebar.settings"].click()
        app.buttons["settings.category.library"].click()
        XCTAssertEqual(app.buttons["library.interval"].value as? String, "Manual only")
        app.buttons["library.addFolder"].click()
        let cancel = app.buttons["CancelButton"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        cancel.click()
        XCTAssertTrue(app.buttons["library.addFolder"].isHittable)

        let screenshot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        screenshot.name = "Library settings"
        screenshot.lifetime = .keepAlways
        add(screenshot)

    }

    func testDelimiterChipsWrapAndKeepKeyboardFocus() {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.DelimiterUITests.\(UUID().uuidString)"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["sidebar.settings"].waitForExistence(timeout: 5))
        app.buttons["sidebar.settings"].click()
        app.buttons["settings.category.library"].click()

        let input = app.textFields["library.delimiters.artists.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        if !input.isHittable {
            app.descendants(matching: .any)["library.settings"].firstMatch
                .scroll(byDeltaX: 0, deltaY: -400)
        }
        input.click()
        let initialInput = input.frame
        for index in 0...10 {
            let value = "tag\(10 + index)"
            app.typeText(value + "\r")
            let chip = app.buttons["library.delimiters.artists.remove.\(value)"]
            guard chip.waitForExistence(timeout: 5) else {
                XCTFail("Keyboard input did not create \(value)")
                return
            }
            let field = input.frame
            XCTAssertGreaterThanOrEqual(field.width, 99)
            XCTAssertEqual(field.maxX, initialInput.maxX, accuracy: 2)
            if index == 0 { XCTAssertLessThan(field.width, initialInput.width) }
        }
        let first = app.buttons["library.delimiters.artists.remove.;"]
        let newest = app.buttons["library.delimiters.artists.remove.tag20"]
        XCTAssertGreaterThan(newest.frame.midY, first.frame.midY)

        let backspace = XCUIKeyboardKey.delete.rawValue
        app.typeText("x" + backspace)
        XCTAssertTrue(newest.exists)
        app.typeText(backspace)
        XCTAssertTrue(newest.waitForNonExistence(timeout: 5))
        XCTAssertTrue(first.exists)
        app.typeText("again\r")
        XCTAssertTrue(app.buttons["library.delimiters.artists.remove.again"].waitForExistence(timeout: 5))
    }

    func testSidebarNavigation() {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.SidebarUITests.\(UUID().uuidString)"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        XCTAssertTrue(app.buttons["sidebar.settings"].waitForExistence(timeout: 5))
        defer { app.terminate() }

        let greeting = app.staticTexts["home.greeting"]
        XCTAssertTrue(greeting.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["sidebar.home"].isSelected)
        let destinations = [
            ("search", "Search"), ("recently_added", "Recently Added"),
            ("artists", "Artists"), ("albums", "Albums"), ("tracks", "Tracks"),
            ("genres", "Genres"), ("composers", "Composers"),
            ("all_playlists", "Playlists"), ("playlist.favorites", "Favorites"), ("settings", "Settings")
        ]
        for (key, label) in destinations {
            let button = app.buttons["sidebar.\(key)"]
            XCTAssertTrue(button.isHittable, key)
            button.click()
            let title = app.staticTexts.matching(NSPredicate(format: "label == %@ OR value == %@", label, label)).firstMatch
            XCTAssertTrue(title.waitForExistence(timeout: 3), key)
            XCTAssertTrue(button.isSelected, key)
        }
        app.buttons["sidebar.home"].click()
        XCTAssertTrue(greeting.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["sidebar.home"].isSelected)
        app.buttons["sidebar.new_playlist"].click()
        XCTAssertTrue(app.textFields["playlists.name"].waitForExistence(timeout: 5))
        app.buttons["Cancel"].click()
        XCTAssertTrue(app.buttons["sidebar.home"].isSelected)

        let screenshot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        screenshot.name = "Sidebar navigation"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    func testSearchFocusesInputEachTimeItOpens() {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.SearchUITests.\(UUID().uuidString)"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }

        let search = app.buttons["sidebar.search"]
        let input = app.textFields["search.input"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.click()
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        app.typeText("123")
        XCTAssertEqual(input.value as? String, "123")

        app.buttons["sidebar.home"].click()
        XCTAssertTrue(input.waitForNonExistence(timeout: 5))
        app.typeKey("f", modifierFlags: .command)
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        app.typeKey("a", modifierFlags: .command)
        app.typeText("456")
        XCTAssertEqual(input.value as? String, "456")
    }

    func testPinnedSidebarPlaylistsCanBeReorderedAcrossRelaunch() {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.SidebarOrderUITests.\(UUID().uuidString)"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }

        let all = app.buttons["sidebar.all_playlists"]
        let favorites = app.buttons["sidebar.playlist.favorites"]
        XCTAssertTrue(favorites.waitForExistence(timeout: 5))
        app.buttons["sidebar.new_playlist"].click()
        let name = app.textFields["playlists.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.click()
        name.typeText("Piano")
        app.buttons["playlists.confirm"].click()

        let actions = app.buttons["Track Actions"]
        XCTAssertTrue(actions.waitForExistence(timeout: 5))
        actions.click()
        app.buttons["Pin to Sidebar"].click()
        let piano = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@",
                                                      "sidebar.playlist.", "Piano")).firstMatch
        XCTAssertTrue(piano.waitForExistence(timeout: 5))
        XCTAssertLessThan(favorites.frame.midY, piano.frame.midY)
        let start = piano.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let outsideX = piano.frame.maxX - piano.frame.midX + 60
        let horizontal = start.withOffset(CGVector(dx: outsideX, dy: 0))
        start.click(forDuration: 0.15, thenDragTo: horizontal)
        XCTAssertLessThan(favorites.frame.midY, piano.frame.midY)

        let diagonal = start.withOffset(CGVector(dx: outsideX, dy: favorites.frame.midY - piano.frame.midY))
        start.click(forDuration: 0.15, thenDragTo: diagonal)
        XCTAssertTrue(NSPredicate { _, _ in piano.frame.midY < favorites.frame.midY }.evaluateEventually(timeout: 3))
        XCTAssertLessThan(all.frame.midY, piano.frame.midY)

        app.terminate()
        app.launch()
        XCTAssertTrue(piano.waitForExistence(timeout: 5))
        XCTAssertLessThan(all.frame.midY, piano.frame.midY)
        XCTAssertLessThan(piano.frame.midY, favorites.frame.midY)
        piano.rightClick()
        let unpin = app.buttons["Unpin from Sidebar"]
        XCTAssertTrue(unpin.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Export Playlist"].exists)
        XCTAssertTrue(app.buttons["Rename"].exists)
        unpin.click()
        XCTAssertTrue(piano.waitForNonExistence(timeout: 5))
    }

    func testLyricsSubfolderNameDoesNotTakeFocusAutomatically() {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.LyricsFocus.\(UUID().uuidString)"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }

        let settings = app.buttons["sidebar.settings"]
        let integrations = app.buttons["settings.category.integrations"]
        let name = app.textFields["settings.lyrics.subfolderName"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.click()
        integrations.click()
        let subfolder = app.checkBoxes["lyrics.subfolder_enabled"]
        XCTAssertTrue(subfolder.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        subfolder.click()
        XCTAssertTrue(name.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        app.buttons["settings.category.general"].click()
        integrations.click()
        XCTAssertTrue(name.wait(for: \.isEnabled, toEqual: true, timeout: 5))

        app.typeKey("x", modifierFlags: [])
        XCTAssertEqual(name.value as? String, "lyrics")
        name.click()
        name.typeKey("a", modifierFlags: .command)
        name.typeKey("x", modifierFlags: [])
        XCTAssertEqual(name.value as? String, "x")
    }

    func testLocalLyricsSettingsSaveWithoutApply() {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.LocalLyrics.\(UUID().uuidString)"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        let settings = app.buttons["sidebar.settings"]
        let preferLocal = app.descendants(matching: .any)["lyrics.prefer_local"].firstMatch
        let subfolder = app.descendants(matching: .any)["lyrics.subfolder_enabled"].firstMatch
        let dedicated = app.descendants(matching: .any)["lyrics.folder_enabled"].firstMatch
        let name = app.textFields["settings.lyrics.subfolderName"]
        let choose = app.buttons["Choose Folder"]
        let preferenceIsOff = NSPredicate { _, _ in
            ["0", "false"].contains(String(describing: preferLocal.value ?? ""))
        }

        func openSettings() {
            XCTAssertTrue(settings.waitForExistence(timeout: 5))
            settings.click()
            app.buttons["settings.category.integrations"].click()
            XCTAssertTrue(preferLocal.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        }

        app.launch()
        defer { app.terminate() }
        openSettings()
        let formats = app.staticTexts["settings.lyrics.supportedExtensions"]
        XCTAssertTrue(formats.waitForExistence(timeout: 5))
        let formatText = formats.label.isEmpty ? formats.value as? String : formats.label
        XCTAssertEqual(formatText, "Supported lyric file extensions are .ttml, .lqe, .lys, .yrc, .qrc, .spl, .lrc, .lyl, .txt.")
        preferLocal.click()
        XCTAssertTrue(preferenceIsOff.evaluateEventually(timeout: 5))

        subfolder.click()
        XCTAssertTrue(name.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        name.click()
        name.typeKey("a", modifierFlags: .command)
        name.typeText("SyncedLyrics\r")
        XCTAssertTrue(dedicated.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        dedicated.click()
        XCTAssertTrue(choose.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        XCTAssertFalse(app.buttons["Apply"].exists)

        app.terminate()
        app.launch()
        openSettings()
        XCTAssertTrue(preferenceIsOff.evaluate(with: nil))
        XCTAssertEqual(name.value as? String, "SyncedLyrics")
        XCTAssertTrue(choose.exists)
    }

    func testLyricsFormatPriorityShowsFileExtensions() {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.LyricsFormatLabels.\(UUID().uuidString)"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }

        let settings = app.buttons["sidebar.settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.click()
        app.buttons["settings.category.integrations"].click()

        let formats = ["TTML", "LQE", "LYS", "YRC", "QRC", "SPL", "LRC", "LYL", "PLAIN_TEXT"]
            .map { app.descendants(matching: .any)["settings.lyricsPlugins.reorder.\($0)"].firstMatch }
        XCTAssertTrue(formats[0].waitForExistence(timeout: 5))
        XCTAssertEqual(formats.map(\.label), [
            "Reorder TTML (.ttml)", "Reorder Lyricify Quick Export (.lqe)", "Reorder Lyricify Syllable (.lys)",
            "Reorder NetEase YRC (.yrc)", "Reorder QQ QRC (.qrc)", "Reorder SPL (.spl)", "Reorder LRC (.lrc)",
            "Reorder Lyricify Lines (.lyl)", "Reorder Plain Text (.txt)"
        ])
    }

    func testLyricsFormatPrioritySavesReorderAcrossFormats() {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.LyricsFormatPriority.\(UUID().uuidString)"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }

        let settings = app.buttons["sidebar.settings"]
        let content = app.descendants(matching: .any)["settings.content"].firstMatch
        let formats = ["TTML", "LQE", "LYS", "YRC", "QRC", "SPL", "LRC", "LYL", "PLAIN_TEXT"]
            .map { app.descendants(matching: .any)["settings.lyricsPlugins.reorder.\($0)"].firstMatch }
        let ttml = formats[0]
        let lys = formats[2]

        func openFormats() {
            XCTAssertTrue(settings.waitForExistence(timeout: 5))
            settings.click()
            app.buttons["settings.category.integrations"].click()
            XCTAssertTrue(ttml.waitForExistence(timeout: 5))
        }

        openFormats()
        XCTAssertTrue(formats.allSatisfy(\.exists))
        for (first, second) in zip(formats, formats.dropFirst()) {
            XCTAssertLessThan(first.frame.midY, second.frame.midY)
        }
        for _ in 0..<5 where !ttml.isHittable || !lys.isHittable {
            content.scroll(byDeltaX: 0, deltaY: -300)
        }
        XCTAssertTrue(ttml.isHittable)
        XCTAssertTrue(lys.isHittable)
        let start = ttml.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let end = lys.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.click(forDuration: 0.15, thenDragTo: end)
        XCTAssertTrue(NSPredicate { _, _ in lys.frame.midY < ttml.frame.midY }.evaluateEventually(timeout: 3))

        app.terminate()
        app.launch()
        openFormats()
        XCTAssertLessThan(lys.frame.midY, ttml.frame.midY)
    }

    func testIntegrationSettingsShowVersionAfterBuiltInPluginType() {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.PluginVersions.\(UUID().uuidString)"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }

        let settings = app.buttons["sidebar.settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.click()
        app.buttons["settings.category.integrations"].click()

        let versions = app.staticTexts.matching(identifier: "Built-in · 1.0.0")
        XCTAssertTrue(versions.firstMatch.waitForExistence(timeout: 5))
        let threeBundledProviders = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in versions.count == 3 }, object: nil
        )
        XCTAssertEqual(XCTWaiter.wait(for: [threeBundledProviders], timeout: 5), .completed)
    }

    func testLyricsPluginUninstallRequiresConfirmationAndCanBeCancelled() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let plugin = directory.appendingPathComponent("example")
        try FileManager.default.createDirectory(at: plugin, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let manifest = #"{"api_version":1,"type":"lyrics_provider","id":"example","name":"Example Lyrics","entry":"main.lua","allowed_hosts":["example.com"],"formats":["PLAIN_TEXT"]}"#
        try Data(manifest.utf8).write(to: plugin.appendingPathComponent("plugin.json"))
        try Data("return {fetch=function() return {} end}".utf8).write(to: plugin.appendingPathComponent("main.lua"))
        let archive = directory.appendingPathComponent("example.zip")
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        zip.arguments = ["-c", "-k", "--keepParent", plugin.path, archive.path]
        try zip.run()
        zip.waitUntilExit()
        XCTAssertEqual(zip.terminationStatus, 0)

        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.PluginRemoval.\(UUID().uuidString)"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }
        let settings = app.buttons["sidebar.settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.click()
        app.buttons["settings.category.integrations"].click()
        let content = app.descendants(matching: .any)["settings.content"].firstMatch
        let install = app.buttons["settings.lyricsPlugins.install"]
        XCTAssertTrue(install.waitForExistence(timeout: 5))
        if !install.isHittable { content.scroll(byDeltaX: 0, deltaY: -350) }
        install.click()
        let open = app.buttons["Open"].firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        app.typeKey("g", modifierFlags: [.command, .shift])
        app.typeText(archive.path)
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(open.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        open.click()

        let remove = app.buttons["settings.lyricsPlugins.remove.example"]
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        if !remove.isHittable { content.scroll(byDeltaX: 0, deltaY: -200) }
        remove.click()
        let confirm = app.buttons["settings.lyricsPlugins.confirmRemove"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Are you sure you want to uninstall Example Lyrics?"].exists)
        app.buttons["settings.lyricsPlugins.cancelRemove"].click()
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 5))
        XCTAssertTrue(remove.exists)

        remove.click()
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.click()
        XCTAssertTrue(remove.waitForNonExistence(timeout: 5))
    }

    func testLyricsProviderDragIgnoresHorizontalMovementAndSavesVerticalReorder() {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.LyricsOrder.\(UUID().uuidString)"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }

        let settings = app.buttons["sidebar.settings"]
        let integrations = app.buttons["settings.category.integrations"]
        let content = app.descendants(matching: .any)["settings.content"].firstMatch
        let first = app.descendants(matching: .any)["settings.lyricsPlugins.reorder.lrc-red"].firstMatch
        let second = app.descendants(matching: .any)["settings.lyricsPlugins.reorder.lrclib"].firstMatch

        func openProviders() {
            XCTAssertTrue(settings.waitForExistence(timeout: 5))
            settings.click()
            integrations.click()
            XCTAssertTrue(first.waitForExistence(timeout: 5))
            if !first.isHittable || !second.isHittable {
                content.scroll(byDeltaX: 0, deltaY: -350)
            }
            XCTAssertTrue(first.isHittable)
            XCTAssertTrue(second.isHittable)
        }

        openProviders()
        XCTAssertLessThan(first.frame.midY, second.frame.midY)
        let start = second.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let horizontal = start.withOffset(CGVector(dx: 160, dy: 0))
        start.click(forDuration: 0.15, thenDragTo: horizontal)
        XCTAssertLessThan(first.frame.midY, second.frame.midY)

        let diagonal = start.withOffset(CGVector(dx: 160, dy: first.frame.midY - second.frame.midY))
        start.click(forDuration: 0.15, thenDragTo: diagonal)
        XCTAssertTrue(NSPredicate { _, _ in second.frame.midY < first.frame.midY }.evaluateEventually(timeout: 3))
        let providerSwitch = app.descendants(matching: .any)["settings.lyricsPlugins.enabled.lrclib"].firstMatch
        XCTAssertTrue(providerSwitch.wait(for: \.isEnabled, toEqual: true, timeout: 3))

        app.terminate()
        app.launch()
        openProviders()
        XCTAssertLessThan(second.frame.midY, first.frame.midY)
    }

    func testCreatePlaylistDialogUsesAppLanguage() {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.PlaylistDialogLanguageUITests.\(UUID().uuidString)"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }

        let settings = app.buttons["sidebar.settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.click()
        let language = app.buttons["appearance.language"]
        XCTAssertTrue(language.waitForExistence(timeout: 5))
        language.click()
        app.buttons["Tiếng Việt"].click()
        app.buttons["sidebar.new_playlist"].click()

        let name = app.textFields["playlists.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Danh sách phát mới"].exists)
        XCTAssertEqual(name.placeholderValue, "Tên danh sách phát")
        XCTAssertTrue(app.buttons["Hủy"].exists)
        XCTAssertEqual(app.buttons["playlists.confirm"].label, "Tạo")
        app.typeText("Piano")
        let clear = app.buttons["Xóa văn bản"]
        XCTAssertTrue(clear.waitForExistence(timeout: 3))
        clear.click()
        XCTAssertTrue(clear.waitForNonExistence(timeout: 3))
        XCTAssertFalse(app.buttons["playlists.confirm"].isEnabled)
    }

    func testPlaylistMenuUsesAppLanguage() {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.PlaylistMenuLanguageUITests.\(UUID().uuidString)"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }

        XCTAssertTrue(app.buttons["sidebar.settings"].waitForExistence(timeout: 5))
        app.buttons["sidebar.settings"].click()
        let language = app.buttons["appearance.language"]
        XCTAssertTrue(language.waitForExistence(timeout: 5))
        language.click()
        app.buttons["Tiếng Việt"].click()
        app.buttons["sidebar.all_playlists"].click()
        app.buttons["playlists.create"].click()
        XCTAssertTrue(app.buttons["Danh sách phát thông minh mới"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Nhập danh sách phát"].exists)
    }

    func testImportPlaylistPreviewsNameAndOpensPlaylist() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("playlist.m3u8")
        try Data("#EXTM3U\n#PLAYLIST:Imported mix\n".utf8).write(to: file)

        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.PlaylistImportUITests.\(UUID().uuidString)"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }

        let all = app.buttons["sidebar.all_playlists"]
        XCTAssertTrue(all.waitForExistence(timeout: 5))
        all.click()
        app.buttons["playlists.create"].click()
        app.buttons["Import Playlist"].click()
        let open = app.buttons["Open"].firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        app.typeKey("g", modifierFlags: [.command, .shift])
        app.typeText(file.path)
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(open.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        open.click()

        let name = app.textFields["playlists.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        XCTAssertEqual(name.value as? String, "Imported mix")
        app.buttons["playlists.confirm"].click()
        XCTAssertTrue(app.buttons["playlistDetail.back"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Imported mix"].waitForExistence(timeout: 5))
    }

    func testPlaylistExportCancelsThenSavesM3U8FromDetail() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.PlaylistExportUITests.\(UUID().uuidString)"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }

        let create = app.buttons["sidebar.new_playlist"]
        XCTAssertTrue(create.waitForExistence(timeout: 5))
        create.click()
        let name = app.textFields["playlists.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.click()
        name.typeText("Export mix")
        app.buttons["playlists.confirm"].click()

        let actions = app.buttons["playlistDetail.actions"]
        XCTAssertTrue(actions.waitForExistence(timeout: 5))
        actions.click()
        let export = app.buttons["Export Playlist"]
        XCTAssertTrue(export.waitForExistence(timeout: 5))
        export.click()
        let save = app.buttons["Save"].firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        app.buttons["Cancel"].firstMatch.click()
        XCTAssertTrue(save.waitForNonExistence(timeout: 5))

        actions.click()
        export.click()
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        app.typeKey("g", modifierFlags: [.command, .shift])
        app.typeText(directory.path)
        app.typeKey(.return, modifierFlags: [])
        save.click()

        let files = try XCTUnwrap(eventuallyExportedFiles(in: directory))
        let file = try XCTUnwrap(files.first)
        XCTAssertEqual(files.count, 1)
        XCTAssertEqual(file.pathExtension, "m3u8")
        let filename = file.deletingPathExtension().lastPathComponent
        XCTAssertTrue(filename.hasPrefix("Export mix_"))
        XCTAssertNotNil(Int(filename.dropFirst("Export mix_".count)))
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "#EXTM3U\n#EXTENC:UTF-8\n#PLAYLIST:Export mix\n")
    }

    private func eventuallyExportedFiles(in directory: URL) -> [URL]? {
        let expectFiles = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            (try? FileManager.default.contentsOfDirectory(atPath: directory.path).contains { $0.hasSuffix(".m3u8") }) == true
        }, object: nil)
        guard XCTWaiter.wait(for: [expectFiles], timeout: 5) == .completed else { return nil }
        return try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
    }

    func testPlaylistsBrowserCreatesFiltersAndOpensPlaylist() {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.PlaylistsUITests.\(UUID().uuidString)"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }

        let all = app.buttons["sidebar.all_playlists"]
        XCTAssertTrue(all.waitForExistence(timeout: 5))
        all.click()
        let create = app.buttons["playlists.create"]
        XCTAssertTrue(create.waitForExistence(timeout: 5))
        create.click()
        let name = app.textFields["playlists.name"]
        XCTAssertFalse(name.exists)

        let newPlaylist = app.buttons.matching(NSPredicate(
            format: "label == %@ AND identifier != %@", "New Playlist", "playlists.create"
        )).firstMatch
        XCTAssertTrue(newPlaylist.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["New Smart Playlist"].isEnabled)
        XCTAssertTrue(app.buttons["Import Playlist"].exists)
        XCTAssertTrue(app.buttons["Import Playlist"].isEnabled)
        newPlaylist.click()
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["playlists.confirm"].isEnabled)
        name.click()
        name.typeText("Piano")
        app.buttons["playlists.confirm"].click()

        let back = app.buttons["playlistDetail.back"]
        XCTAssertTrue(back.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Piano"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["0 tracks"].exists)
        XCTAssertFalse(app.staticTexts["Unknown Artist"].exists)
        let content = app.descendants(matching: .any)["layout.content"].firstMatch
        let play = content.buttons["Play"].firstMatch
        XCTAssertTrue(play.exists)
        let listTop = play.frame.maxY + 24 // DetailHeader's bottom padding.
        let emptyState = app.staticTexts["No tracks found"]
        XCTAssertTrue(emptyState.exists)
        let emptyFrame = emptyState.frame
        XCTAssertEqual(emptyFrame.midX, content.frame.midX, accuracy: 2)
        // The label sits below the icon in the centered placeholder.
        XCTAssertEqual(emptyFrame.midY, (listTop + content.frame.maxY) / 2 + 26, accuracy: 8)
        let trackSearch = app.textFields["playlistDetail.search"]
        XCTAssertTrue(trackSearch.exists)
        trackSearch.click()
        trackSearch.typeText("999")
        let noResults = app.staticTexts["No results found"]
        XCTAssertTrue(noResults.waitForExistence(timeout: 5))
        XCTAssertEqual(noResults.frame.midX, emptyFrame.midX, accuracy: 2)
        XCTAssertEqual(noResults.frame.midY, emptyFrame.midY, accuracy: 2)
        back.click()

        let search = app.textFields["playlists.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.click()
        search.typeText("999")
        XCTAssertTrue(app.staticTexts["No playlists found"].waitForExistence(timeout: 5))
        search.typeKey("a", modifierFlags: .command)
        search.typeText("Piano")
        let card = app.buttons["Piano"]
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        card.click()
        XCTAssertTrue(back.waitForExistence(timeout: 5))
    }

    func testCreatesSmartPlaylistFromFilters() {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.SmartFiltersUITests.\(UUID().uuidString)"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }

        openSmartPlaylistCreation(in: app)
        XCTAssertEqual(app.buttons["playlists.smart.mode"].value as? String, "Filters")
        app.textFields["playlists.smart.name"].typeText("Jazz Filters")
        let create = app.buttons["playlists.smart.confirm"]
        XCTAssertFalse(create.isEnabled)
        app.buttons["playlists.smart.addGroup"].click()
        XCTAssertFalse(create.isEnabled)
        app.buttons["playlists.smart.addRule"].click()
        let value = app.textFields["playlists.smart.ruleValue"]
        XCTAssertTrue(value.waitForExistence(timeout: 5))
        XCTAssertFalse(create.isEnabled)
        let ruleError = app.staticTexts["playlists.smart.ruleError"]
        XCTAssertFalse(ruleError.exists)
        let field = app.buttons["playlists.smart.ruleField"]
        let ruleOperator = app.buttons["playlists.smart.ruleOperator"]
        let order = app.buttons["playlists.smart.limitOrder"]
        XCTAssertEqual(field.value as? String, "Genre")
        XCTAssertEqual(ruleOperator.value as? String, "is")
        XCTAssertEqual(order.value as? String, "Random")
        XCTAssertFalse(order.isEnabled)
        field.click()
        app.buttons["Artist"].click()
        XCTAssertEqual(field.value as? String, "Artist")
        XCTAssertTrue(ruleError.waitForExistence(timeout: 5))
        XCTAssertFalse(create.isEnabled)
        ruleOperator.click()
        app.buttons["contains"].click()
        XCTAssertEqual(ruleOperator.value as? String, "contains")
        value.click()
        value.typeText("Jazz")
        XCTAssertTrue(create.isEnabled)
        XCTAssertFalse(ruleError.exists)
        create.click()

        XCTAssertTrue(app.buttons["playlistDetail.back"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Jazz Filters"].waitForExistence(timeout: 5))

        app.buttons["playlistDetail.editRules"].click()
        XCTAssertTrue(value.waitForExistence(timeout: 5))
        XCTAssertEqual(value.value as? String, "Jazz")
        XCTAssertEqual(field.value as? String, "Artist")
        XCTAssertEqual(ruleOperator.value as? String, "contains")
        value.click()
        value.typeKey("a", modifierFlags: .command)
        value.typeText("Blues")
        app.textFields["playlists.smart.name"].click()
        app.textFields["playlists.smart.name"].typeKey("a", modifierFlags: .command)
        app.textFields["playlists.smart.name"].typeText("Blues Filters")
        create.click()
        XCTAssertTrue(app.staticTexts["Blues Filters"].waitForExistence(timeout: 5))

        app.buttons["playlistDetail.actions"].click()
        let editRulesMenuItem = app.buttons.matching(NSPredicate(
            format: "label == %@ AND identifier != %@", "Edit Rules", "playlistDetail.editRules"
        )).firstMatch
        XCTAssertTrue(editRulesMenuItem.waitForExistence(timeout: 5))
        editRulesMenuItem.click()
        XCTAssertTrue(value.waitForExistence(timeout: 5))
        XCTAssertEqual(value.value as? String, "Blues")
        app.buttons["Cancel"].click()

        app.buttons["playlistDetail.back"].click()
        let card = app.buttons["Blues Filters"]
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        card.rightClick()
        XCTAssertTrue(editRulesMenuItem.waitForExistence(timeout: 5))
        editRulesMenuItem.click()
        XCTAssertTrue(value.waitForExistence(timeout: 5))
        XCTAssertEqual(value.value as? String, "Blues")
    }

    func testCreatesMoodPlaylistAfterEnablingAnalysis() {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.SmartMoodUITests.\(UUID().uuidString)"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }

        openSmartPlaylistCreation(in: app)
        app.textFields["playlists.smart.name"].typeText("Quiet Mood")
        let mode = app.buttons["playlists.smart.mode"]
        mode.click()
        let mood = app.buttons["Mood"]
        XCTAssertTrue(mood.waitForExistence(timeout: 5))
        mood.click()
        XCTAssertTrue(app.staticTexts["playlists.smart.moodRequiresAnalysis"].waitForExistence(timeout: 5))
        XCTAssertEqual(mode.value as? String, "Mood")
        XCTAssertFalse(app.buttons["playlists.smart.confirm"].isEnabled)
        app.buttons["Cancel"].click()

        app.buttons["sidebar.settings"].click()
        app.buttons["settings.category.library"].click()
        let toggle = app.descendants(matching: .any)["analysis.enabled"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        if !toggle.isHittable {
            app.descendants(matching: .any)["library.settings"].firstMatch.scroll(byDeltaX: 0, deltaY: -350)
        }
        toggle.click()

        openSmartPlaylistCreation(in: app)
        app.textFields["playlists.smart.name"].typeText("Quiet Mood")
        mode.click()
        mood.click()
        let coverage = app.staticTexts["playlists.smart.moodCoverage"]
        XCTAssertTrue(coverage.waitForExistence(timeout: 5))
        XCTAssertEqual(coverage.label.isEmpty ? coverage.value as? String : coverage.label, "0 / 0 tracks analyzed")
        app.buttons["playlists.smart.confirm"].click()
        XCTAssertTrue(app.buttons["playlistDetail.back"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Quiet Mood"].waitForExistence(timeout: 5))
        app.buttons["playlistDetail.editRules"].click()
        XCTAssertTrue(coverage.waitForExistence(timeout: 5))
        XCTAssertEqual(mode.value as? String, "Mood")
    }

    private func openSmartPlaylistCreation(in app: XCUIApplication) {
        let all = app.buttons["sidebar.all_playlists"]
        XCTAssertTrue(all.waitForExistence(timeout: 5))
        all.click()
        let menu = app.buttons["playlists.create"]
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        menu.click()
        let item = app.buttons["New Smart Playlist"]
        XCTAssertTrue(item.waitForExistence(timeout: 5))
        item.click()
        XCTAssertTrue(app.textFields["playlists.smart.name"].waitForExistence(timeout: 5))
    }

    func testFavoritesCoverCanBeSelectedAndRemoved() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).png")
        let image = try XCTUnwrap(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC"))
        try image.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.PlaylistCoverUITests.\(UUID().uuidString)"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }

        let favorites = app.buttons["sidebar.playlist.favorites"]
        XCTAssertTrue(favorites.waitForExistence(timeout: 5))
        favorites.click()
        let edit = app.buttons["playlistDetail.editCover"]
        let remove = app.buttons["playlistDetail.removeCover"]
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        XCTAssertFalse(remove.exists)

        edit.hover()
        edit.click()
        let cancel = app.buttons["Cancel"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        cancel.click()
        XCTAssertFalse(remove.exists)

        edit.hover()
        edit.click()
        let open = app.buttons["Open"].firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        app.typeKey("g", modifierFlags: [.command, .shift])
        app.typeText(file.path)
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(open.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        open.click()
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        remove.hover()
        remove.click()
        XCTAssertTrue(remove.waitForNonExistence(timeout: 5))
    }

    func testEmptyHomeOpensLibrarySettings() {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.HomeUITests.\(UUID().uuidString)"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }

        let openLibrary = app.buttons["home.librarySettings"]
        XCTAssertTrue(openLibrary.waitForExistence(timeout: 5))
        openLibrary.click()
        let addFolder = app.buttons["library.addFolder"]
        XCTAssertTrue(addFolder.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["settings.category.library"].isSelected)

        app.buttons["sidebar.home"].click()
        XCTAssertTrue(openLibrary.waitForExistence(timeout: 5))
        app.buttons["sidebar.settings"].click()
        XCTAssertTrue(app.buttons["settings.category.general"].isSelected)
    }

    func testTrackInfoOpensFromTrackRowWithPersistedMetadata() throws {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.TrackInfoUITests.\(UUID().uuidString)"
        app.launchEnvironment["AIRMEDY_UI_TEST_TRACK_INFO_FIXTURE"] = "1"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }
        let tracks = app.buttons["sidebar.tracks"]
        XCTAssertTrue(tracks.waitForExistence(timeout: 5))
        tracks.click()
        let track = app.staticTexts["Drawer Fixture"].firstMatch
        XCTAssertTrue(track.waitForExistence(timeout: 5))
        XCTAssertFalse(app.groups["layout.drawer"].exists)
        track.rightClick()
        let info = app.buttons["Track info"].firstMatch
        XCTAssertTrue(info.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Refresh Lyrics"].exists)
        info.click()

        let close = app.buttons["layout.closeDrawer"]
        let details = app.descendants(matching: .any)["trackInfo.details"].firstMatch
        XCTAssertTrue(details.waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["track_info.copyright"].firstMatch.exists)
        XCTAssertTrue(app.descendants(matching: .any)["trackInfo.quality"].firstMatch.exists)
        close.click()
        XCTAssertTrue(NSPredicate { _, _ in !details.exists }.evaluateEventually(timeout: 3))
    }

    func testFindLyricsModalUsesSelectedTrack() {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.FindLyricsUITests.\(UUID().uuidString)"
        app.launchEnvironment["AIRMEDY_UI_TEST_TRACK_INFO_FIXTURE"] = "1"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }

        let settings = app.buttons["sidebar.settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.click()
        let language = app.buttons["appearance.language"]
        XCTAssertTrue(language.waitForExistence(timeout: 5))
        language.click()
        app.buttons["Tiếng Việt"].click()

        let tracks = app.buttons["sidebar.tracks"]
        XCTAssertTrue(tracks.waitForExistence(timeout: 5))
        tracks.click()
        let track = app.staticTexts["Drawer Fixture"].firstMatch
        XCTAssertTrue(track.waitForExistence(timeout: 5))
        track.rightClick()
        let find = app.buttons["Tìm lời bài hát"].firstMatch
        XCTAssertTrue(find.waitForExistence(timeout: 5))
        find.click()

        let title = app.textFields["lyrics.find.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertEqual(title.value as? String, "Drawer Fixture")
        let artist = app.textFields["lyrics.find.artist"]
        let preview = app.staticTexts["lyrics.find.previewPlaceholder"]
        let previewMode = app.descendants(matching: .any)["lyrics.find.previewMode"].firstMatch
        let saveFile = app.descendants(matching: .any)["lyrics.find.saveFile"].firstMatch
        let search = app.buttons["lyrics.find.search"]
        let select = app.buttons["lyrics.find.select"]
        let cancel = app.buttons["lyrics.find.cancel"]
        XCTAssertTrue(app.staticTexts["Tìm lời bài hát"].exists)
        XCTAssertTrue(app.staticTexts["Nội dung"].exists)
        let previewPrompt = "Chọn một kết quả để xem trước lời bài hát"
        XCTAssertTrue(NSPredicate(format: "value == %@ OR label == %@", previewPrompt, previewPrompt).evaluate(with: preview))
        XCTAssertEqual(search.label, "Tìm kiếm")
        XCTAssertEqual(select.label, "Chọn")
        XCTAssertEqual(cancel.label, "Hủy")
        XCTAssertTrue(artist.exists && preview.exists && saveFile.exists && select.exists)
        XCTAssertTrue(previewMode.exists)
        XCTAssertFalse(previewMode.isEnabled)
        XCTAssertEqual((previewMode.value as? NSNumber)?.intValue, 0)
        for button in [search, cancel, select] {
            XCTAssertEqual(button.frame.height, 38, accuracy: 1)
        }
        XCTAssertGreaterThan(search.frame.width, title.frame.width)
        XCTAssertGreaterThan(artist.frame.minY, title.frame.maxY)
        XCTAssertGreaterThan(preview.frame.minX, title.frame.maxX)
        XCTAssertLessThan(saveFile.frame.maxX, cancel.frame.minX)
        XCTAssertLessThan(cancel.frame.maxX, select.frame.minX)
        XCTAssertTrue(saveFile.isEnabled)
        XCTAssertFalse(select.isEnabled)
        XCTAssertEqual((saveFile.value as? NSNumber)?.intValue, 0)
        let saveLabel = saveFile.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
            .withOffset(CGVector(dx: 24, dy: 0))
        saveLabel.click()
        XCTAssertEqual((saveFile.value as? NSNumber)?.intValue, 1)
        saveFile.click()
        XCTAssertEqual((saveFile.value as? NSNumber)?.intValue, 0)

        let clearTitle = app.buttons["lyrics.find.title.clear"]
        XCTAssertTrue(clearTitle.exists)
        clearTitle.click()
        XCTAssertTrue(clearTitle.waitForNonExistence(timeout: 3))
        XCTAssertEqual(title.placeholderValue, "Tiêu đề bài hát")
        XCTAssertFalse(search.isEnabled)
        app.typeText("Updated title")
        XCTAssertEqual(title.value as? String, "Updated title")
        XCTAssertTrue(clearTitle.exists)
        XCTAssertTrue(search.isEnabled)

        app.typeKey(.leftArrow, modifierFlags: .command)
        app.typeText("Start ")
        XCTAssertEqual(title.value as? String, "Start Updated title")
        app.typeKey(.rightArrow, modifierFlags: .command)
        app.typeText(" End")
        XCTAssertEqual(title.value as? String, "Start Updated title End")

        preview.click()
        app.typeKey("x", modifierFlags: [])
        XCTAssertEqual(title.value as? String, "Start Updated title End")

        cancel.click()
        XCTAssertTrue(title.waitForNonExistence(timeout: 5))
    }

    func testAddToPlaylistSubmenuUsesAppLanguageAndCreatesPlaylistWithTrack() {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.PlaylistMenuLanguageUITests.\(UUID().uuidString)"
        app.launchEnvironment["AIRMEDY_UI_TEST_TRACK_INFO_FIXTURE"] = "1"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }

        let settings = app.buttons["sidebar.settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.click()
        let language = app.buttons["appearance.language"]
        XCTAssertTrue(language.waitForExistence(timeout: 5))
        language.click()
        app.buttons["Tiếng Việt"].click()
        app.buttons["sidebar.tracks"].click()

        let track = app.staticTexts["Drawer Fixture"].firstMatch
        XCTAssertTrue(track.waitForExistence(timeout: 5))
        track.rightClick()
        let addToPlaylist = app.buttons["Thêm vào danh sách phát"].firstMatch
        XCTAssertTrue(addToPlaylist.waitForExistence(timeout: 5))
        XCTAssertTrue(NSPredicate { _, _ in addToPlaylist.isEnabled }.evaluateEventually(timeout: 5))
        addToPlaylist.click()

        XCTAssertTrue(app.buttons["Không có danh sách phát"].firstMatch.waitForExistence(timeout: 5))
        let newPlaylist = app.buttons.matching(NSPredicate(
            format: "label == %@ AND identifier != %@", "Danh sách phát mới", "sidebar.new_playlist"
        )).firstMatch
        XCTAssertTrue(newPlaylist.isEnabled)
        newPlaylist.click()

        let name = app.textFields["playlists.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        let confirm = app.buttons["playlists.confirm"]
        XCTAssertFalse(confirm.isEnabled)
        name.click()
        name.typeText("Piano 2")
        confirm.click()
        XCTAssertTrue(name.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["sidebar.tracks"].isSelected)

        app.buttons["sidebar.all_playlists"].click()
        let card = app.buttons["Piano 2"]
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        card.click()
        XCTAssertTrue(app.buttons["playlistDetail.back"].waitForExistence(timeout: 5))
        XCTAssertTrue(track.waitForExistence(timeout: 5))
        let search = app.textFields["playlistDetail.search"]
        search.click()
        search.typeText("999")
        XCTAssertTrue(app.staticTexts["Không tìm thấy kết quả"].waitForExistence(timeout: 5))
        XCTAssertFalse(track.exists)
        app.buttons["sidebar.tracks"].click()
        XCTAssertTrue(track.waitForExistence(timeout: 5))

        track.rightClick()
        XCTAssertTrue(addToPlaylist.waitForExistence(timeout: 5))
        addToPlaylist.click()
        let created = app.buttons["Piano 2"].firstMatch
        XCTAssertTrue(created.waitForExistence(timeout: 5))
        XCTAssertTrue(created.isSelected)
        created.click()
        XCTAssertTrue(created.waitForNonExistence(timeout: 5))
        XCTAssertTrue(addToPlaylist.waitForNonExistence(timeout: 5))

        track.rightClick()
        XCTAssertTrue(addToPlaylist.waitForExistence(timeout: 5))
        addToPlaylist.click()
        XCTAssertTrue(created.waitForExistence(timeout: 5))
        XCTAssertFalse(created.isSelected)

        created.click()
        XCTAssertTrue(addToPlaylist.waitForNonExistence(timeout: 5))
        app.buttons["sidebar.all_playlists"].click()
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        card.click()
        XCTAssertTrue(track.waitForExistence(timeout: 5))
        track.rightClick()
        let remove = app.buttons["Xóa khỏi danh sách phát"].firstMatch
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        XCTAssertFalse(addToPlaylist.exists)
        remove.click()
        XCTAssertTrue(track.waitForNonExistence(timeout: 5))
        app.buttons["sidebar.tracks"].click()
        XCTAssertTrue(track.waitForExistence(timeout: 5))
    }

    func testArtworkContextMenuOpensForCurrentTrackInBothPlayers() {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.ArtworkMenu.\(UUID().uuidString)"
        app.launchEnvironment["AIRMEDY_UI_TEST_QUEUE_FIXTURE"] = "1"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }
        let restoreError = app.buttons["OK"].firstMatch
        XCTAssertTrue(restoreError.waitForExistence(timeout: 5))
        restoreError.click()

        let footerArtwork = app.buttons["layout.toggle.trackInfo"]
        let info = app.buttons["Track info"].firstMatch
        let refresh = app.buttons["Refresh Lyrics"]
        footerArtwork.rightClick()
        XCTAssertTrue(info.waitForExistence(timeout: 5))
        XCTAssertTrue(refresh.exists)
        XCTAssertFalse(app.buttons["Play Next"].exists)
        XCTAssertFalse(app.buttons["Add to Queue"].exists)
        app.buttons["sidebar.home"].click()
        XCTAssertTrue(info.waitForNonExistence(timeout: 5))

        app.buttons["player.fullscreen"].click()
        let fullscreenArtwork = app.descendants(matching: .any)["fullscreen.artwork"].firstMatch
        XCTAssertTrue(fullscreenArtwork.waitForExistence(timeout: 5))
        fullscreenArtwork.click()
        XCTAssertTrue(app.buttons["fullscreen.close"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["trackInfo.details"].exists)
        fullscreenArtwork.rightClick()
        XCTAssertTrue(info.waitForExistence(timeout: 5))
        XCTAssertTrue(refresh.exists)
        XCTAssertTrue(refresh.isEnabled)
        info.click()
        XCTAssertTrue(app.descendants(matching: .any)["trackInfo.details"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["fullscreen.close"].waitForNonExistence(timeout: 5))
    }

    func testTrackContextMenuAddsUnqueuedTrackWithoutStartingPlayback() {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.TrackQueueMenu.\(UUID().uuidString)"
        app.launchEnvironment["AIRMEDY_UI_TEST_TRACK_INFO_FIXTURE"] = "1"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }
        app.buttons["sidebar.tracks"].click()

        let track = app.staticTexts["Drawer Fixture"].firstMatch
        let append = app.buttons["Add to Queue"].firstMatch
        XCTAssertTrue(track.waitForExistence(timeout: 5))
        track.rightClick()
        XCTAssertTrue(append.waitForExistence(timeout: 5))
        XCTAssertTrue(append.isEnabled)
        XCTAssertTrue(app.buttons["Show in Finder"].firstMatch.isEnabled)
        append.click()
        XCTAssertTrue(append.waitForNonExistence(timeout: 5))

        app.buttons["layout.toggle.queue"].click()
        let drawer = app.groups["layout.drawer"]
        XCTAssertTrue(drawer.staticTexts["Drawer Fixture"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["OK"].exists)
        XCTAssertFalse(app.buttons["queue.scrollToCurrent"].isEnabled)
        app.buttons["layout.closeDrawer"].click()
        track.rightClick()
        XCTAssertTrue(append.waitForExistence(timeout: 5))
        XCTAssertFalse(append.isEnabled)
    }

    func testQueueDrawerContextMenuMatchesDesktopForCurrentAndQueuedTracks() {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.QueueMenu.\(UUID().uuidString)"
        app.launchEnvironment["AIRMEDY_UI_TEST_QUEUE_FIXTURE"] = "1"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }
        let restoreError = app.buttons["OK"].firstMatch
        XCTAssertTrue(restoreError.waitForExistence(timeout: 5))
        restoreError.click()
        app.buttons["layout.toggle.queue"].click()

        let drawer = app.groups["layout.drawer"]
        let current = drawer.staticTexts["Queue Track 32"].firstMatch
        let next = drawer.staticTexts["Queue Track 33"].firstMatch
        XCTAssertTrue(current.waitForExistence(timeout: 5))
        XCTAssertTrue(next.isHittable)

        let info = app.buttons["Track info"].firstMatch
        let remove = app.buttons["Remove from Queue"].firstMatch
        let playNext = app.buttons["Play Next"].firstMatch
        let append = app.buttons["Add to Queue"].firstMatch
        let refresh = app.buttons["Refresh Lyrics"]
        current.rightClick()
        XCTAssertTrue(info.waitForExistence(timeout: 5))
        XCTAssertTrue(refresh.exists)
        XCTAssertFalse(remove.exists)
        XCTAssertFalse(playNext.exists)
        XCTAssertFalse(append.exists)
        XCTAssertFalse(app.buttons["Start Mood Radio"].exists)
        info.click()
        let details = app.descendants(matching: .any)["trackInfo.details"].firstMatch
        XCTAssertTrue(details.waitForExistence(timeout: 5))
        app.buttons["layout.toggle.queue"].click()
        XCTAssertTrue(next.waitForExistence(timeout: 5))

        let nextRow = drawer.descendants(matching: .tableRow).containing(.staticText, identifier: "Queue Track 33").firstMatch
        XCTAssertTrue(nextRow.exists)
        XCTAssertFalse(nextRow.isSelected)
        next.rightClick()
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        XCTAssertTrue(refresh.exists)
        XCTAssertFalse(refresh.isEnabled)
        XCTAssertTrue(nextRow.isSelected)
        app.buttons["sidebar.home"].click()
        XCTAssertTrue(remove.waitForNonExistence(timeout: 5))
        XCTAssertFalse(nextRow.isSelected)

        next.rightClick()
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        XCTAssertTrue(playNext.isEnabled)
        XCTAssertTrue(append.exists)
        XCTAssertFalse(append.isEnabled)
        XCTAssertLessThan(remove.frame.midY, playNext.frame.midY)
        XCTAssertLessThan(playNext.frame.midY, append.frame.midY)
        XCTAssertLessThan(append.frame.midY, info.frame.midY)
        let queueActionGap = append.frame.minY - playNext.frame.maxY
        XCTAssertEqual(playNext.frame.minY - remove.frame.maxY, queueActionGap, accuracy: 1)
        XCTAssertGreaterThan(info.frame.minY - append.frame.maxY, queueActionGap)
        remove.click()
        XCTAssertTrue(next.waitForNonExistence(timeout: 5))
        XCTAssertTrue(current.exists)
    }

    func testMiniPlayerTrackMenusHideMainWindowActions() {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.MiniPlayerQueueMenu.\(UUID().uuidString)"
        app.launchEnvironment["AIRMEDY_UI_TEST_QUEUE_FIXTURE"] = "1"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }
        let restoreError = app.buttons["OK"].firstMatch
        XCTAssertTrue(restoreError.waitForExistence(timeout: 5))
        restoreError.click()

        let mainWindowActions = ["Track info", "Find Lyrics", "Go to Album", "Go to Artist", "Edit Metadata"]
        let remove = app.buttons["Remove from Queue"].firstMatch
        app.buttons["layout.toggle.queue"].click()
        let mainTrack = app.groups["layout.drawer"].staticTexts["Queue Track 33"].firstMatch
        XCTAssertTrue(mainTrack.waitForExistence(timeout: 5))
        mainTrack.rightClick()
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        for title in mainWindowActions {
            XCTAssertTrue(app.buttons[title].firstMatch.exists, title)
        }
        app.buttons["sidebar.home"].click()
        XCTAssertTrue(remove.waitForNonExistence(timeout: 5))

        app.buttons["player.miniPlayer"].click()
        // The mini player's playback model also received the fixture's missing-file error.
        XCTAssertTrue(restoreError.waitForExistence(timeout: 5))
        restoreError.click()
        let mini = app.descendants(matching: .any)["miniPlayer.window"]
        XCTAssertTrue(mini.waitForExistence(timeout: 5))
        mini.hover()
        let playPause = mini.buttons["miniPlayer.control.playPause"]
        XCTAssertTrue(playPause.waitForExistence(timeout: 5))
        playPause.rightClick()
        let refresh = app.buttons["Refresh Lyrics"].firstMatch
        XCTAssertTrue(refresh.waitForExistence(timeout: 5))
        XCTAssertTrue(refresh.isEnabled)
        XCTAssertTrue(app.buttons["Show in Finder"].firstMatch.exists)
        XCTAssertFalse(remove.exists)
        XCTAssertFalse(app.buttons["Play Next"].exists)
        for title in mainWindowActions {
            XCTAssertFalse(app.buttons[title].firstMatch.exists, title)
        }

        let queue = mini.buttons["miniPlayer.queue"]
        XCTAssertTrue(queue.waitForExistence(timeout: 5))
        queue.click()
        XCTAssertTrue(refresh.waitForNonExistence(timeout: 5))
        queue.click()
        let miniTrack = mini.staticTexts["Queue Track 33"].firstMatch
        XCTAssertTrue(miniTrack.waitForExistence(timeout: 5))
        miniTrack.rightClick()
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        for title in mainWindowActions {
            XCTAssertFalse(app.buttons[title].firstMatch.exists, title)
        }
        for title in ["Play Next", "Refresh Lyrics", "Show in Finder"] {
            XCTAssertTrue(app.buttons[title].firstMatch.exists, title)
        }
        XCTAssertFalse(refresh.isEnabled)
    }

    func testQueueDrawerClickPlaysWithoutLeavingRowSelected() {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.QueueClick.\(UUID().uuidString)"
        app.launchEnvironment["AIRMEDY_UI_TEST_QUEUE_FIXTURE"] = "1"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }
        let error = app.buttons["OK"].firstMatch
        XCTAssertTrue(error.waitForExistence(timeout: 5))
        error.click()
        app.buttons["layout.toggle.queue"].click()

        let drawer = app.groups["layout.drawer"]
        let nextRow = drawer.descendants(matching: .tableRow)
            .containing(.staticText, identifier: "Queue Track 33").firstMatch
        XCTAssertTrue(nextRow.waitForExistence(timeout: 5))
        let next = nextRow.staticTexts["Queue Track 33"]
        next.click()
        // The fixture has no audio files, so attempting to play the row presents an error.
        XCTAssertTrue(error.waitForExistence(timeout: 5))
        error.click()
        XCTAssertTrue(nextRow.exists)
        XCTAssertFalse(nextRow.isSelected)

        next.rightClick()
        let info = app.buttons["Track info"].firstMatch
        XCTAssertTrue(info.waitForExistence(timeout: 5))
        XCTAssertTrue(nextRow.isSelected)
    }

    func testQueueDrawerRevealsCurrentTrackAndMovesRows() {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.QueueDrawer.\(UUID().uuidString)"
        app.launchEnvironment["AIRMEDY_UI_TEST_QUEUE_FIXTURE"] = "1"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }
        // The queue fixture restores metadata without opening a real music file.
        let restoreError = app.buttons["OK"].firstMatch
        XCTAssertTrue(restoreError.waitForExistence(timeout: 5))
        restoreError.click()

        let queue = app.buttons["layout.toggle.queue"]
        let close = app.buttons["layout.closeDrawer"]
        queue.click()
        XCTAssertTrue(close.waitForExistence(timeout: 3))
        let drawer = app.groups["layout.drawer"]
        let count = drawer.staticTexts["queue.count"]
        XCTAssertTrue(count.exists)
        XCTAssertTrue(count.label == "(48)" || count.value as? String == "(48)")
        func title(_ text: String) -> XCUIElement {
            drawer.staticTexts.matching(NSPredicate(format: "label == %@ OR value == %@", text, text)).firstMatch
        }
        let current = title("Queue Track 32")
        let first = title("Queue Track 33")
        let second = title("Queue Track 34")
        XCTAssertTrue(current.waitForExistence(timeout: 3))
        XCTAssertTrue(first.isHittable)
        XCTAssertTrue(second.isHittable)
        XCTAssertLessThan(first.frame.midY, second.frame.midY)

        let start = first.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let outsideX = drawer.frame.minX - start.screenPoint.x - 20
        let horizontal = start.withOffset(CGVector(dx: outsideX, dy: 0))
        start.click(forDuration: 0.15, thenDragTo: horizontal)
        XCTAssertLessThan(first.frame.midY, second.frame.midY)

        let end = start.withOffset(CGVector(dx: outsideX, dy: second.frame.midY - first.frame.midY))
        start.click(forDuration: 0.15, thenDragTo: end)
        XCTAssertTrue(NSPredicate { _, _ in
            first.isHittable && second.isHittable && second.frame.midY < first.frame.midY
        }.evaluateEventually(timeout: 3))

        drawer.scroll(byDeltaX: 0, deltaY: 2_500)
        XCTAssertTrue(NSPredicate { _, _ in !current.isHittable }.evaluateEventually(timeout: 3))
        app.buttons["queue.scrollToCurrent"].click()
        XCTAssertTrue(NSPredicate { _, _ in current.isHittable }.evaluateEventually(timeout: 3))
        drawer.scroll(byDeltaX: 0, deltaY: 2_500)
        XCTAssertTrue(NSPredicate { _, _ in !current.isHittable }.evaluateEventually(timeout: 3))
        close.click()
        XCTAssertTrue(NSPredicate { _, _ in !close.exists }.evaluateEventually(timeout: 3))
        queue.click()
        XCTAssertTrue(NSPredicate { _, _ in current.isHittable }.evaluateEventually(timeout: 3))
    }

    func testLyricsDrawerRendersTimedLinesAndSeeksWhilePaused() {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.LyricsDrawerUITests.\(UUID().uuidString)"
        app.launchEnvironment["AIRMEDY_UI_TEST_LYRICS_FIXTURE"] = "1"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }

        let playPause = app.buttons["player.playPause"]
        XCTAssertTrue(playPause.waitForExistence(timeout: 5))
        playPause.click()
        XCTAssertTrue(playPause.wait(for: \.label, toEqual: "Pause", timeout: 5))
        playPause.click()
        XCTAssertTrue(playPause.wait(for: \.label, toEqual: "Play", timeout: 5))

        app.buttons["layout.toggle.lyrics"].click()
        let first = app.buttons["lyrics.line.0"]
        let second = app.buttons["lyrics.line.1"]
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        XCTAssertEqual(first.label, "First phrase")
        XCTAssertFalse(app.buttons["lyrics.auxiliary.menu"].exists)
        let firstY = first.frame.minY
        XCTAssertEqual(second.label, "Second phrase")
        second.click()
        XCTAssertTrue(app.staticTexts["0:12"].waitForExistence(timeout: 5))
        XCTAssertEqual(playPause.label, "Play")

        let last = app.buttons["lyrics.line.3"]
        XCTAssertTrue(last.isHittable)
        let initialY = last.frame.minY
        last.click()
        XCTAssertTrue(app.staticTexts["0:20"].waitForExistence(timeout: 5))
        XCTAssertTrue(NSPredicate { _, _ in
            last.isHittable && last.frame.minY < initialY - 25 && abs(last.frame.minY - firstY) < 16
        }.evaluateEventually(timeout: 3))

        app.scrollViews["lyrics.timed"].scroll(byDeltaX: 0, deltaY: -80)
        XCTAssertTrue(NSPredicate { _, _ in
            last.isHittable && last.frame.minY > firstY + 25
        }.evaluateEventually(timeout: 2))
        last.click()
        XCTAssertTrue(NSPredicate { _, _ in
            last.isHittable && abs(last.frame.minY - firstY) < 16
        }.evaluateEventually(timeout: 2))
    }

    func testLyricsDrawerAndFullscreenShareLanguagesAndSeek() {
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.LyricsLanguages.\(UUID().uuidString)"
        app.launchEnvironment["AIRMEDY_UI_TEST_LYRICS_FIXTURE"] = "auxiliary"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }

        let playPause = app.buttons["player.playPause"]
        XCTAssertTrue(playPause.waitForExistence(timeout: 5))
        playPause.click()
        XCTAssertTrue(playPause.wait(for: \.label, toEqual: "Pause", timeout: 5))
        playPause.click()
        XCTAssertTrue(playPause.wait(for: \.label, toEqual: "Play", timeout: 5))

        app.buttons["layout.toggle.lyrics"].click()
        let drawerClose = app.buttons["layout.closeDrawer"]
        let languageMenu = app.buttons["lyrics.auxiliary.menu"]
        let first = app.buttons["lyrics.line.0"]
        XCTAssertTrue(languageMenu.waitForExistence(timeout: 5))
        XCTAssertFalse(languageMenu.isSelected)
        XCTAssertEqual(first.label, "First phrase")
        XCTAssertLessThan(languageMenu.frame.midX, drawerClose.frame.midX)

        func choose(_ label: String, selected: Bool = false) {
            languageMenu.click()
            let option = app.buttons[label]
            XCTAssertTrue(option.waitForExistence(timeout: 3))
            XCTAssertTrue(app.staticTexts["Romanization"].exists)
            XCTAssertTrue(app.staticTexts["Translation"].exists)
            XCTAssertFalse(app.buttons["Hide translation"].exists)
            XCTAssertFalse(app.buttons["Hide romanization"].exists)
            XCTAssertEqual(option.isSelected, selected)
            option.click()
        }

        func shows(romanization: String, translation: String) -> Bool {
            guard first.exists else { return false }
            let label = first.label
            guard let main = label.range(of: "First phrase"),
                  let roman = label.range(of: romanization),
                  let translated = label.range(of: translation) else { return false }
            return main.upperBound <= roman.lowerBound && roman.upperBound <= translated.lowerBound
        }

        choose("Japanese (Latin)")
        XCTAssertTrue(languageMenu.isSelected)
        choose("Vietnamese")
        XCTAssertTrue(NSPredicate { _, _ in
            shows(romanization: "Latin phrase", translation: "Vietnamese phrase")
                && first.label.contains("First phrase, Latin phrase")
        }.evaluateEventually(timeout: 3))
        XCTAssertEqual(app.buttons["lyrics.line.1"].label, "Second phrase")

        app.buttons["player.fullscreen"].click()
        let artwork = app.descendants(matching: .any)["fullscreen.artwork"]
        let window = app.windows.firstMatch
        XCTAssertTrue(NSPredicate { _, _ in
            artwork.exists && abs(artwork.frame.midX - window.frame.midX) < 2
        }.evaluateEventually(timeout: 3))
        let tabs = app.descendants(matching: .any)["fullscreen.tabs"]
        tabs.buttons["Lyrics"].click()
        let lyricsPanel = app.descendants(matching: .any)["fullscreen.panel.lyrics"]
        XCTAssertTrue(lyricsPanel.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["fullscreen.panel.close.lyrics"].exists)
        XCTAssertTrue(languageMenu.waitForExistence(timeout: 5))
        XCTAssertTrue(languageMenu.isSelected)
        XCTAssertTrue(NSPredicate { _, _ in
            abs(languageMenu.frame.midY - tabs.frame.midY) < 2
                && languageMenu.frame.maxX < tabs.frame.minX
                && abs(languageMenu.frame.width - 40) < 2
                && abs(languageMenu.frame.height - 40) < 2
        }.evaluateEventually(timeout: 3))
        XCTAssertTrue(shows(romanization: "Latin phrase", translation: "Vietnamese phrase"))
        app.buttons["lyrics.line.1"].click()
        XCTAssertTrue(app.staticTexts["fullscreen.elapsed"].wait(for: \.label, toEqual: "0:12", timeout: 5))
        XCTAssertEqual(app.buttons["fullscreen.playPause"].label, "Play")
        choose("English")
        XCTAssertTrue(NSPredicate { _, _ in first.label.contains("English phrase") }.evaluateEventually(timeout: 3))
        let timedLyrics = app.scrollViews["lyrics.timed"]
        let lyricsFrame = timedLyrics.exists ? timedLyrics.frame : lyricsPanel.frame
        tabs.buttons["Up Next"].click()
        let queue = app.groups["fullscreen.panel.queue"]
        XCTAssertTrue(NSPredicate { _, _ in
            queue.exists && abs(queue.frame.minX - lyricsFrame.minX) < 2
                && abs(queue.frame.width - lyricsFrame.width / 1.06) < 2
        }.evaluateEventually(timeout: 3))
        app.buttons["fullscreen.close"].click()
        XCTAssertTrue(drawerClose.waitForExistence(timeout: 5))
        XCTAssertTrue(languageMenu.isSelected)
        XCTAssertTrue(shows(romanization: "Latin phrase", translation: "English phrase"))
        choose("Vietnamese")

        choose("Japanese (Katakana)")
        choose("Vietnamese", selected: true)
        XCTAssertTrue(NSPredicate { _, _ in
            languageMenu.isSelected && first.label.contains("Katakana phrase") && !first.label.contains("Latin phrase")
                && !first.label.contains("Vietnamese phrase")
        }.evaluateEventually(timeout: 3))

        choose("English")
        choose("Japanese (Katakana)", selected: true)
        XCTAssertTrue(NSPredicate { _, _ in
            languageMenu.isSelected && first.label.contains("English phrase") && !first.label.contains("Katakana phrase")
        }.evaluateEventually(timeout: 3))
        choose("English", selected: true)
        XCTAssertFalse(languageMenu.isSelected)
        XCTAssertEqual(first.label, "First phrase")
    }

    func testLayoutResizeAndDrawers() {
        let app = XCUIApplication()
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES"]
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.UITests.\(UUID().uuidString)"
        app.launch()
        XCTAssertTrue(app.buttons["sidebar.settings"].waitForExistence(timeout: 5))
        defer { app.terminate() }

        let sidebar = app.descendants(matching: .any)["layout.sidebar"].firstMatch
        let content = app.descendants(matching: .any)["layout.content"].firstMatch
        let footer = app.descendants(matching: .any)["layout.footer"].firstMatch
        XCTAssertTrue(sidebar.waitForExistence(timeout: 5))
        XCTAssertTrue(content.exists)
        XCTAssertTrue(footer.exists)
        XCTAssertEqual(sidebar.frame.width, 250, accuracy: 1)
        XCTAssertEqual(footer.frame.height, 72, accuracy: 1)
        let window = app.windows.firstMatch
        let divider = app.descendants(matching: .any)["layout.sidebarDivider"].firstMatch
        XCTAssertEqual(divider.frame.minY, window.frame.minY, accuracy: 1)
        XCTAssertEqual(footer.frame.width, window.frame.width, accuracy: 1)
        let play = app.buttons["player.playPause"]
        let progress = app.descendants(matching: .any)["player.progress"].firstMatch
        XCTAssertTrue(play.exists)
        XCTAssertTrue(progress.exists)
        XCTAssertEqual(play.frame.midX, footer.frame.midX, accuracy: 2)
        XCTAssertEqual(progress.frame.midX, footer.frame.midX, accuracy: 1)
        let fullContentWidth = content.frame.width
        let footerFrame = footer.frame

        let queue = app.buttons["layout.toggle.queue"]
        let lyrics = app.buttons["layout.toggle.lyrics"]
        let miniPlayer = app.buttons["player.miniPlayer"]
        let fullscreen = app.buttons["player.fullscreen"]
        let mute = app.buttons["player.mute"]
        let volume = app.descendants(matching: .any)["player.volume"].firstMatch
        XCTAssertTrue(volume.exists)
        XCTAssertLessThan(mute.frame.midX, volume.frame.midX)
        XCTAssertLessThan(volume.frame.midX, lyrics.frame.midX)
        XCTAssertLessThan(lyrics.frame.midX, queue.frame.midX)
        XCTAssertLessThan(queue.frame.midX, miniPlayer.frame.midX)
        XCTAssertLessThan(miniPlayer.frame.midX, fullscreen.frame.midX)
        let muteLabel = mute.label
        mute.click()
        XCTAssertNotEqual(mute.label, muteLabel)
        let close = app.buttons["layout.closeDrawer"]
        queue.click()
        XCTAssertTrue(close.waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["queue.scrollToCurrent"].isEnabled)
        XCTAssertTrue(NSPredicate { _, _ in
            abs(content.frame.width - (fullContentWidth - 320)) < 1
        }.evaluateEventually(timeout: 3))
        let drawer = app.groups["layout.drawer"]
        XCTAssertEqual(drawer.frame.minY, window.frame.minY, accuracy: 1)
        XCTAssertEqual(drawer.frame.width, 320, accuracy: 1)
        XCTAssertEqual(drawer.frame.maxY, footer.frame.minY, accuracy: 1)
        let drawerFrame = drawer.frame
        let visibleDrawers = app.groups.matching(identifier: "layout.drawer")
        let scrollToCurrent = app.buttons["queue.scrollToCurrent"]
        lyrics.click()
        XCTAssertTrue(scrollToCurrent.waitForNonExistence(timeout: 3))
        XCTAssertEqual(visibleDrawers.count, 1)
        XCTAssertTrue(close.exists)
        XCTAssertEqual(content.frame.width, fullContentWidth - 320, accuracy: 1)
        XCTAssertTrue(NSPredicate { _, _ in drawer.frame == drawerFrame }.evaluateEventually(timeout: 3))
        XCTAssertFalse(app.buttons["layout.toggle.trackInfo"].isEnabled)
        queue.click()
        XCTAssertTrue(scrollToCurrent.waitForExistence(timeout: 3))
        XCTAssertEqual(visibleDrawers.count, 1)
        XCTAssertEqual(content.frame.width, fullContentWidth - 320, accuracy: 1)
        XCTAssertTrue(NSPredicate { _, _ in drawer.frame == drawerFrame }.evaluateEventually(timeout: 3))
        close.click()
        XCTAssertTrue(NSPredicate { _, _ in
            abs(content.frame.width - fullContentWidth) < 1
        }.evaluateEventually(timeout: 3))
        queue.click()
        queue.click()
        XCTAssertTrue(NSPredicate { _, _ in !close.exists }.evaluateEventually(timeout: 3))
        XCTAssertEqual(footer.frame, footerFrame)

        let start = divider.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.click(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: -200, dy: 0)))
        XCTAssertEqual(sidebar.frame.width, 180, accuracy: 1)
        let newStart = divider.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        newStart.click(forDuration: 0.1, thenDragTo: newStart.withOffset(CGVector(dx: 200, dy: 0)))
        XCTAssertEqual(sidebar.frame.width, 260, accuracy: 1)
        XCTAssertEqual(footer.frame, footerFrame)

        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["sidebar.settings"].waitForExistence(timeout: 5))
        XCTAssertTrue(sidebar.waitForExistence(timeout: 5))
        XCTAssertEqual(sidebar.frame.width, 260, accuracy: 1)
        XCTAssertFalse(close.exists)

        let screenshot = XCTAttachment(screenshot: window.screenshot())
        screenshot.name = "Main layout extends through title bar"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }
}

private extension NSPredicate {
    func evaluateEventually(timeout: TimeInterval) -> Bool {
        XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: self, object: nil)], timeout: timeout) == .completed
    }
}
