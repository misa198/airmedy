import AppKit
import XCTest

@MainActor
final class ArtistArtworkPluginsUITests: XCTestCase {
    func testArtistArtworkEditorPreviewsLocalFileAndCancels() throws {
        try withArtistArtworkEditor { app, directory, edit in
            let filePicker = app.buttons["artistArtwork.chooseFile"]
            XCTAssertTrue(filePicker.waitForExistence(timeout: 5))
            XCTAssertTrue(app.staticTexts["Current Image"].exists)
            XCTAssertFalse(app.buttons["artistArtwork.save"].isEnabled)
            filePicker.click()
            let open = app.buttons["Open"].firstMatch
            XCTAssertTrue(open.waitForExistence(timeout: 5))
            app.typeKey("g", modifierFlags: [.command, .shift])
            app.typeText(directory.appendingPathComponent("artwork.png").path)
            app.typeKey(.return, modifierFlags: [])
            XCTAssertTrue(open.wait(for: \.isEnabled, toEqual: true, timeout: 5))
            open.click()
            XCTAssertTrue(app.staticTexts["New Image"].waitForExistence(timeout: 5))
            app.buttons["Cancel"].firstMatch.click()
            XCTAssertTrue(filePicker.waitForNonExistence(timeout: 5))

            edit.hover()
            edit.click()
            XCTAssertTrue(filePicker.waitForExistence(timeout: 5))
            XCTAssertFalse(app.staticTexts["New Image"].exists)
            XCTAssertFalse(app.buttons["artistArtwork.save"].isEnabled)
        }
    }

    func testArtistArtworkSearchShowsProviderBelowImageAndSavesSelectedResult() throws {
        try withArtistArtworkEditor { app, directory, _ in
            let search = app.buttons["artistArtwork.search"]
            let save = app.buttons["artistArtwork.save"]
            XCTAssertTrue(search.waitForExistence(timeout: 5))
            XCTAssertFalse(save.isEnabled)
            XCTAssertEqual(app.textFields["artistArtwork.query"].value as? String, "Fixture Artist")
            let request = directory.appendingPathComponent("requested-Fixture Artist").path
            XCTAssertFalse(FileManager.default.fileExists(atPath: request))
            search.click()
            let result = app.buttons["artistArtwork.result"].firstMatch
            XCTAssertTrue(result.wait(for: \.isEnabled, toEqual: true, timeout: 5))
            let provider = app.staticTexts["Fixture"].firstMatch
            XCTAssertTrue(provider.exists)
            XCTAssertGreaterThanOrEqual(provider.frame.minY, result.frame.maxY)
            XCTAssertTrue(FileManager.default.fileExists(atPath: request))
            result.click()
            XCTAssertTrue(save.wait(for: \.isEnabled, toEqual: true, timeout: 5))
            save.click()
            XCTAssertTrue(save.waitForNonExistence(timeout: 5))
        }
    }

    private func withArtistArtworkEditor(_ action: (XCUIApplication, URL, XCUIElement) -> Void) throws {
        continueAfterFailure = false
        let suite = "Airmedy.ArtistArtworkEditor.\(UUID().uuidString)"
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let image = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAABgAAAAYCAIAAABvFaqvAAAAH0lEQVR4nGN4JXSSKohh1KBRg0YNGjVo1KBRgwbeIADcePtui0enLwAAAABJRU5ErkJggg=="))
        let file = directory.appendingPathComponent("artwork.png")
        try image.write(to: file)
        try image.write(to: directory.appendingPathComponent("release-artist-artwork"))
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = suite
        app.launchEnvironment["AIRMEDY_UI_TEST_TRACK_INFO_FIXTURE"] = "1"
        app.launchEnvironment["AIRMEDY_UI_TEST_ARTIST_ARTWORK_FIXTURE"] = directory.path
        app.launchEnvironment["AIRMEDY_UI_TEST_ARTIST_ARTWORK_MANUAL"] = "1"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer {
            app.terminate()
            try? FileManager.default.removeItem(at: directory)
        }

        let navigation = app.buttons["sidebar.artists"]
        XCTAssertTrue(navigation.waitForExistence(timeout: 5))
        navigation.click()
        let artist = app.buttons["library.entity.track-info-fixture-artist"]
        XCTAssertTrue(artist.waitForExistence(timeout: 5))
        artist.click()
        let edit = app.buttons["artistDetail.editArtwork"]
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        edit.hover()
        edit.click()
        action(app, directory, edit)
    }

    func testArtistArtworkLookupStartsOnlyInDetailsAndUpdatesBothViews() async throws {
        continueAfterFailure = false
        let suite = "Airmedy.ArtistArtworkLookup.\(UUID().uuidString)"
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = suite
        app.launchEnvironment["AIRMEDY_UI_TEST_TRACK_INFO_FIXTURE"] = "1"
        app.launchEnvironment["AIRMEDY_UI_TEST_ARTIST_ARTWORK_FIXTURE"] = directory.path
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer {
            app.terminate()
            try? FileManager.default.removeItem(at: directory)
        }

        let navigation = app.buttons["sidebar.artists"]
        let artist = app.buttons["library.entity.track-info-fixture-artist"]
        let tracks = app.scrollViews["groupedAlbumTracks"].firstMatch
        let request = directory.appendingPathComponent("requested-Fixture Artist").path
        let offscreenRequest = directory.appendingPathComponent("requested-Other Artist 24").path
        XCTAssertTrue(navigation.waitForExistence(timeout: 5))
        navigation.click()
        XCTAssertTrue(artist.waitForExistence(timeout: 5))
        XCTAssertFalse(FileManager.default.fileExists(atPath: request))
        XCTAssertFalse(FileManager.default.fileExists(atPath: offscreenRequest))

        artist.click()
        let deadline = ContinuousClock.now + .seconds(5)
        while !FileManager.default.fileExists(atPath: request), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: request))
        XCTAssertFalse(FileManager.default.fileExists(atPath: offscreenRequest))

        XCTAssertTrue(tracks.waitForExistence(timeout: 5))
        XCTAssertTrue(tracks.tables.firstMatch.buttons["Fixture Album"].isHittable)
        let artistFrame = artist.frame
        let trackFrame = tracks.frame
        let window = app.windows.firstMatch
        let heroArea = CGRect(x: trackFrame.minX, y: trackFrame.minY - 165, width: 240, height: 165)
        XCTAssertFalse(hasFixtureColor(in: artistFrame, window: window))
        XCTAssertFalse(hasFixtureColor(in: heroArea, window: window))

        let image = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAABgAAAAYCAIAAABvFaqvAAAAH0lEQVR4nGN4JXSSKohh1KBRg0YNGjVo1KBRgwbeIADcePtui0enLwAAAABJRU5ErkJggg=="))
        try image.write(to: directory.appendingPathComponent("release-artist-artwork"), options: .atomic)
        let artworkDeadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < artworkDeadline {
            if hasFixtureColor(in: artistFrame, window: window), hasFixtureColor(in: heroArea, window: window) { break }
            try await Task.sleep(for: .milliseconds(200))
        }
        XCTAssertTrue(hasFixtureColor(in: artistFrame, window: window))
        XCTAssertTrue(hasFixtureColor(in: heroArea, window: window))
        XCTAssertEqual(artist.frame, artistFrame)
        XCTAssertEqual(tracks.frame, trackFrame)
        XCTAssertFalse(FileManager.default.fileExists(atPath: offscreenRequest))
    }

    private func hasFixtureColor(in region: CGRect, window: XCUIElement) -> Bool {
        let frame = window.frame
        guard let bitmap = NSBitmapImageRep(data: window.screenshot().pngRepresentation), frame.width > 0,
              frame.height > 0 else { return false }
        let xScale = CGFloat(bitmap.pixelsWide) / frame.width
        let yScale = CGFloat(bitmap.pixelsHigh) / frame.height
        let minX = max(0, Int((region.minX - frame.minX) * xScale))
        let maxX = min(bitmap.pixelsWide, Int((region.maxX - frame.minX) * xScale))
        let minY = max(0, Int((region.minY - frame.minY) * yScale))
        let maxY = min(bitmap.pixelsHigh, Int((region.maxY - frame.minY) * yScale))
        for y in stride(from: minY, to: maxY, by: 5) {
            for x in stride(from: minX, to: maxX, by: 5) {
                if let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                   color.redComponent > 0.75, color.blueComponent > 0.60, color.greenComponent < 0.30 {
                    return true
                }
            }
        }
        return false
    }

    func testWikimediaTogglePersistsAcrossRelaunch() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.ArtistArtworkToggle.\(UUID().uuidString)"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        let toggle = app.descendants(matching: .any)["settings.artistArtworkPlugins.enabled.wikimedia"].firstMatch
        let automaticFetch = app.descendants(matching: .any)["settings.artistArtworkPlugins.automaticFetch"].firstMatch

        func openProviders() {
            let settings = app.buttons["sidebar.settings"]
            XCTAssertTrue(settings.waitForExistence(timeout: 5))
            settings.click()
            app.buttons["settings.category.integrations"].click()
            XCTAssertTrue(toggle.waitForExistence(timeout: 5))
            if !toggle.isHittable {
                app.descendants(matching: .any)["settings.content"].firstMatch.scroll(byDeltaX: 0, deltaY: -650)
            }
            XCTAssertTrue(toggle.isHittable)
        }

        app.launch()
        defer { app.terminate() }
        openProviders()
        XCTAssertTrue(automaticFetch.isHittable)
        XCTAssertEqual(String(describing: automaticFetch.value ?? ""), "0")
        XCTAssertEqual(String(describing: toggle.value ?? ""), "1")
        automaticFetch.click()
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            String(describing: automaticFetch.value ?? "") == "1" && automaticFetch.isEnabled
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 5), .completed)
        XCTAssertEqual(String(describing: toggle.value ?? ""), "1")
        toggle.click()
        let disabled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            String(describing: toggle.value ?? "") == "0" && toggle.isEnabled
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [disabled], timeout: 5), .completed)
        app.terminate()
        app.launch()
        openProviders()
        XCTAssertEqual(String(describing: automaticFetch.value ?? ""), "1")
        XCTAssertEqual(String(describing: toggle.value ?? ""), "0")
    }

    func testInstallReorderWithMouseAndKeyboardAndUninstall() throws {
        continueAfterFailure = false
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let a = try makeArchive(in: directory, number: 1, id: "first", name: "First Artwork Provider")
        let b = try makeArchive(in: directory, number: 2, id: "second", name: "Second Artwork Provider")

        let app = XCUIApplication()
        app.launchEnvironment["AIRMEDY_UI_TEST_PREFERENCES"] = "Airmedy.ArtistArtwork.\(UUID().uuidString)"
        app.launchArguments = ["-AppleLanguages", "(en)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }

        let install = app.buttons["settings.artistArtworkPlugins.install"]
        let content = app.descendants(matching: .any)["settings.content"].firstMatch
        func openProviders() {
            let settings = app.buttons["sidebar.settings"]
            XCTAssertTrue(settings.waitForExistence(timeout: 5))
            settings.click()
            app.buttons["settings.category.integrations"].click()
            XCTAssertTrue(install.waitForExistence(timeout: 5))
            if !install.isHittable { content.scroll(byDeltaX: 0, deltaY: -650) }
            XCTAssertTrue(install.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        }

        func installArchive(_ archive: URL) {
            install.click()
            let open = app.buttons["Open"].firstMatch
            XCTAssertTrue(open.waitForExistence(timeout: 5))
            app.typeKey("g", modifierFlags: [.command, .shift])
            app.typeText(archive.path)
            app.typeKey(.return, modifierFlags: [])
            XCTAssertTrue(open.wait(for: \.isEnabled, toEqual: true, timeout: 5))
            open.click()
            XCTAssertTrue(open.waitForNonExistence(timeout: 5))
        }

        let first = app.descendants(matching: .any)["settings.artistArtworkPlugins.reorder.first"].firstMatch
        let second = app.descendants(matching: .any)["settings.artistArtworkPlugins.reorder.second"].firstMatch
        let wikimedia = app.descendants(matching: .any)["settings.artistArtworkPlugins.reorder.wikimedia"].firstMatch
        let remove = app.buttons["settings.artistArtworkPlugins.remove.second"]
        func assertOrder(first upper: XCUIElement, second lower: XCUIElement) {
            let ordered = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                upper.exists && lower.exists && upper.frame.midY < lower.frame.midY
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [ordered], timeout: 5), .completed)
        }

        openProviders()
        XCTAssertTrue(wikimedia.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["settings.artistArtworkPlugins.remove.wikimedia"].exists)
        installArchive(a)
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        installArchive(b)
        XCTAssertTrue(second.waitForExistence(timeout: 5))
        if !second.isHittable { content.scroll(byDeltaX: 0, deltaY: -250) }
        XCTAssertTrue(first.isHittable)
        XCTAssertTrue(second.isHittable)
        assertOrder(first: wikimedia, second: first)
        assertOrder(first: first, second: second)

        let start = second.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let end = first.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.click(forDuration: 0.15, thenDragTo: end)
        assertOrder(first: second, second: first)
        XCTAssertTrue(remove.wait(for: \.isEnabled, toEqual: true, timeout: 5))

        second.click()
        app.typeKey(.downArrow, modifierFlags: [])
        assertOrder(first: first, second: second)
        XCTAssertTrue(remove.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        first.click()
        app.typeKey(.upArrow, modifierFlags: [])
        assertOrder(first: first, second: wikimedia)

        app.terminate()
        app.launch()
        openProviders()
        XCTAssertTrue(second.waitForExistence(timeout: 5))
        if !remove.isHittable { content.scroll(byDeltaX: 0, deltaY: -250) }
        assertOrder(first: first, second: second)
        assertOrder(first: first, second: wikimedia)
        remove.click()
        let confirm = app.buttons["Uninstall"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        app.buttons["Cancel"].click()
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 5))
        XCTAssertTrue(second.exists)
        remove.click()
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.click()
        XCTAssertTrue(second.waitForNonExistence(timeout: 5))
    }

    private func makeArchive(in directory: URL, number: Int, id: String, name: String) throws -> URL {
        let plugin = directory.appendingPathComponent(id)
        try FileManager.default.createDirectory(at: plugin, withIntermediateDirectories: true)
        let manifest = #"{"api_version":1,"type":"artist_artwork_provider","id":"\#(id)","name":"\#(name)","entry":"main.lua","allowed_hosts":["example.com"]}"#
        try Data(manifest.utf8).write(to: plugin.appendingPathComponent("plugin.json"))
        try Data("return {search=function() return {} end}".utf8).write(to: plugin.appendingPathComponent("main.lua"))
        let archive = directory.appendingPathComponent("\(number).zip")
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        zip.arguments = ["-c", "-k", "--keepParent", plugin.path, archive.path]
        try zip.run()
        zip.waitUntilExit()
        XCTAssertEqual(zip.terminationStatus, 0)
        return archive
    }
}
