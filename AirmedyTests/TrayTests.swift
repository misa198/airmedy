import AppKit
import XCTest
@testable import Airmedy

/// Ported from desktop `tray_pill_darwin_test.go` and `tray_mode_test.go`.
@MainActor
final class TrayTests: XCTestCase {
    private let english: (String) -> String = { AppLanguage.en.localized($0) }

    func testShowAirmedyRevealsMiniPlayerWithoutOpeningMainWindow() throws {
        let suite = "Airmedy.TrayWindowTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let appearance = AppearanceState(preferences: defaults)
        let service = PlaybackService(repository: SQLiteStore(), audio: SettingsAudio(),
                                      power: SettingsPower(), notifier: SettingsNotifier())
        let player = PlaybackModel(service: service)
        let mini = MiniPlayerController(player: player, appearance: appearance, preferences: defaults)
        let tray = TrayController(preferences: TrayPreferences(preferences: defaults),
                                  appearance: appearance, player: player)
        var mainWindowOpened = false
        tray.openMainWindow = { mainWindowOpened = true }
        mini.show()
        defer { mini.window?.close() }
        let window = try XCTUnwrap(mini.window)
        XCTAssertTrue(window.canBecomeKey)
        XCTAssertFalse(window.canBecomeMain)

        tray.showAirmedy()

        XCTAssertTrue(window.isVisible)
        XCTAssertFalse(mainWindowOpened)
        XCTAssertTrue(mini.window === window)
    }

    func testPanelMetadataFallbacks() {
        XCTAssertEqual(TrayRules.metadata(nil, localize: english), .init(title: "No track playing", artist: ""))
        let missing = Track(title: " ", rawArtistNames: " \n")
        XCTAssertEqual(TrayRules.metadata(missing, localize: english), .init(title: "Unknown track", artist: "Unknown Artist"))
    }

    func testSpectrumBarsFollowTheirOwnLevelWithinTheArch() {
        var heights = [CGFloat](repeating: 2, count: 6)
        let levels: [Float] = [0.9, 0.8, 0.6, 0.5, 0.3, 1]
        for _ in 0..<240 { heights = TrayRules.barHeights(from: heights, levels: levels, maxHeight: 10) }
        for (index, (height, level)) in zip(heights, levels).enumerated() {
            let arch = pow(TrayRules.barArch(index: index, count: 6), 1 - CGFloat(level))
            XCTAssertEqual(height, max(2, 10 * CGFloat(level) * arch), accuracy: 0.01)
        }
    }

    func testSpectrumArchIsSymmetricAtModerateLevelsAndFlattensWhenLoud() {
        func settle(_ level: Float) -> [CGFloat] {
            var heights = [CGFloat](repeating: 2, count: 6)
            for _ in 0..<240 { heights = TrayRules.barHeights(from: heights, levels: Array(repeating: level, count: 6), maxHeight: 20) }
            return heights
        }
        let moderate = settle(0.6)
        XCTAssertEqual(moderate[0], moderate[5], accuracy: 0.01)
        XCTAssertEqual(moderate[1], moderate[4], accuracy: 0.01)
        XCTAssertLessThan(moderate[0], moderate[1])
        XCTAssertLessThan(moderate[1], moderate[2])
        XCTAssertLessThan(moderate[0] / moderate[2], 0.8)
        let loud = settle(0.95)
        XCTAssertGreaterThan(loud[0] / loud[2], 0.95)
        XCTAssertEqual(TrayRules.barArch(index: 0, count: 6), 0.44, accuracy: 0.01)
    }

    func testSpectrumThirdBarFlickersHardestAndBassSways() {
        let rising = TrayRules.barHeights(from: [CGFloat](repeating: 2, count: 6), levels: [1, 1, 1, 1, 1, 1], maxHeight: 10)
        XCTAssertEqual(rising.firstIndex(of: rising.max()!), 2)
        XCTAssertLessThan(rising[0], rising[1])
        XCTAssertLessThan(rising[1], rising[5])
        XCTAssertGreaterThan(rising[3], rising[5])
        let falling = TrayRules.barHeights(from: [CGFloat](repeating: 10, count: 6), levels: [0, 0, 0, 0, 0, 0], maxHeight: 10)
        XCTAssertEqual(falling.firstIndex(of: falling.min()!), 2)
        XCTAssertGreaterThan(falling[0], falling[5])
        XCTAssertLessThan(falling[0], 10)
    }

    func testSpectrumBarsRestWithoutAudio() {
        let resting = TrayRules.barHeights(from: [10, 2], levels: nil, maxHeight: 10)
        XCTAssertLessThan(resting[0], 10)
        XCTAssertEqual(resting[1], 2)
    }

    func testPillTitle() {
        XCTAssertEqual(TrayRules.pillTitle(nil, localize: english), "Airmedy")
        XCTAssertEqual(TrayRules.pillTitle(Track(title: "A song"), localize: english), "A song • Unknown Artist")
        XCTAssertEqual(TrayRules.pillTitle(Track(title: " A song ", rawArtistNames: " Artist A, Artist B "), localize: english),
                       "A song • Artist A, Artist B")
        XCTAssertEqual(TrayRules.pillTitle(Track(title: " ", rawArtistNames: "Artist A"), localize: english),
                       "Unknown track • Artist A")
    }

    func testPillFillsItsBitmap() throws {
        let statusBar = NSStatusBar.system
        let item = statusBar.statusItem(withLength: TrayPillRenderer.width)
        defer { statusBar.removeStatusItem(item) }
        let button = try XCTUnwrap(item.button)
        let renderer = TrayPillRenderer(button: button)
        defer { renderer.stop() }

        let bitmap = try XCTUnwrap(button.image?.representations.first as? NSBitmapImageRep)
        let rightHalf = try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide * 3 / 4, y: bitmap.pixelsHigh / 2))
        XCTAssertGreaterThan(rightHalf.alphaComponent, 0.5)
    }

    func testTrayStringsAreTranslatedInEveryLocale() {
        let keys = ["tray.no_track", "tray.unknown_track", "tray.unknown_artist", "tray.show_airmedy", "tray.quit", "tray.seek"]
        for language in AppLanguage.allCases {
            for key in keys {
                let value = language.localized(key)
                XCTAssertFalse(value.trimmingCharacters(in: .whitespaces).isEmpty || value == key, "\(language) \(key)")
                if language != .en, key == "tray.unknown_track" || key == "tray.unknown_artist" {
                    XCTAssertNotEqual(value, AppLanguage.en.localized(key), "\(language) \(key)")
                }
            }
        }
    }

    func testRepeatCycle() {
        var mode = RepeatMode.off
        for expected in [RepeatMode.all, .one, .off] {
            mode = mode.next
            XCTAssertEqual(mode, expected)
        }
    }

    func testHideAfterFocusLoss() {
        XCTAssertFalse(TrayRules.hideAfterFocusLoss(focused: false, pointerOverItem: true),
                       "clicking the item must leave the panel open for the click handler to toggle it")
        XCTAssertFalse(TrayRules.hideAfterFocusLoss(focused: true, pointerOverItem: false),
                       "a delayed focus-loss event must not hide a focused panel")
        XCTAssertTrue(TrayRules.hideAfterFocusLoss(focused: false, pointerOverItem: false))
    }

    func testPanelOriginCentersBelowItemAndClampsToVisibleFrame() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let visible = CGRect(x: 0, y: 0, width: 1440, height: 876)
        let size = CGSize(width: 310, height: 170)
        let centered = TrayRules.panelOrigin(item: CGRect(x: 700, y: 876, width: 40, height: 24), itemScreen: screen,
                                             clickedScreen: screen, clickedVisible: visible, fallbackMenuBarHeight: 24, size: size)
        XCTAssertEqual(centered, CGPoint(x: 565, y: 900 - 24 - 4 - 170))
        let trailing = TrayRules.panelOrigin(item: CGRect(x: 1410, y: 876, width: 30, height: 24), itemScreen: screen,
                                             clickedScreen: screen, clickedVisible: visible, fallbackMenuBarHeight: 24, size: size)
        XCTAssertEqual(trailing.x, 1440 - 310)
        // Auto-hidden menu bar: no reserved height, so the item's window height is used.
        let hidden = TrayRules.panelOrigin(item: CGRect(x: 700, y: 876, width: 40, height: 24), itemScreen: screen,
                                           clickedScreen: screen, clickedVisible: screen, fallbackMenuBarHeight: 30, size: size)
        XCTAssertEqual(hidden.y, 900 - 30 - 4 - 170)
    }

    func testPanelOriginMirrorsItemOntoClickedDisplay() {
        let main = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let secondary = CGRect(x: 1440, y: 100, width: 1920, height: 1080)
        let origin = TrayRules.panelOrigin(item: CGRect(x: 1200, y: 876, width: 40, height: 24), itemScreen: main,
                                           clickedScreen: secondary,
                                           clickedVisible: CGRect(x: 1440, y: 100, width: 1920, height: 1055),
                                           fallbackMenuBarHeight: 24, size: CGSize(width: 310, height: 170))
        // The item sits 220 pt from the main display's trailing edge; mirror that distance.
        XCTAssertEqual(origin, CGPoint(x: 3360 - 220 - 155, y: 1180 - 25 - 4 - 170))
    }

    func testPreferencesDefaultsValidationAndPersistence() {
        let suite = "Airmedy.TrayTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("unknown", forKey: TrayPreferences.modeKey)
        defaults.set("unknown", forKey: TrayPreferences.themeKey)
        defaults.set(3, forKey: TrayPreferences.panelThemeKey)
        let preferences = TrayPreferences(preferences: defaults)
        XCTAssertTrue(preferences.showIcon)
        XCTAssertEqual(preferences.mode, .menu)
        XCTAssertEqual(preferences.theme, .system)
        XCTAssertEqual(preferences.panelTheme, .system)

        preferences.showIcon = false
        preferences.mode = .pill
        preferences.theme = .black
        preferences.panelTheme = .light
        let restored = TrayPreferences(preferences: defaults)
        XCTAssertFalse(restored.showIcon)
        XCTAssertEqual(restored.mode, .pill)
        XCTAssertEqual(restored.theme, .black)
        XCTAssertEqual(restored.panelTheme, .light)
    }

    func testPlayPauseSymbolTransition() {
        let start = ScalingPlayPauseIcon.appearance(progress: 0)
        XCTAssertEqual(start.play.scale, 1)
        XCTAssertEqual(start.play.opacity, 1)
        XCTAssertEqual(start.pause.scale, 0.52)
        XCTAssertEqual(start.pause.opacity, 0)

        let quarter = ScalingPlayPauseIcon.appearance(progress: 0.25)
        XCTAssertEqual(quarter.play.opacity, 1)
        XCTAssertEqual(quarter.pause.opacity, 0.5)

        let end = ScalingPlayPauseIcon.appearance(progress: 1)
        XCTAssertEqual(end.play.scale, 0.52, accuracy: 0.0001)
        XCTAssertEqual(end.play.opacity, 0)
        XCTAssertEqual(end.pause.scale, 1)
        XCTAssertEqual(end.pause.opacity, 1)
        let overshoot = ScalingPlayPauseIcon.appearance(progress: 2)
        XCTAssertEqual(overshoot.play, end.play)
        XCTAssertEqual(overshoot.pause, end.pause)
    }

    func testTimeFormatting() {
        XCTAssertEqual(TrayRules.time(0), "0:00")
        XCTAssertEqual(TrayRules.time(61.9), "1:01")
        XCTAssertEqual(TrayRules.time(.nan), "0:00")
        XCTAssertEqual(TrayRules.time(-1), "0:00")
    }
}
