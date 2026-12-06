import AppKit
import SwiftUI
import XCTest
@testable import Airmedy

@MainActor
final class AppearanceTests: XCTestCase {
    func testFullscreenLyricsGlowDefaultsOnAndPersistsBothChoices() {
        let suite = "Airmedy.LyricsGlowTests.\(UUID().uuidString)"
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        let state = AppearanceState(preferences: preferences)
        XCTAssertTrue(state.fullscreenLyricsGlow)
        for enabled in [false, true] {
            state.fullscreenLyricsGlow = enabled
            XCTAssertEqual(AppearanceState(preferences: preferences).fullscreenLyricsGlow, enabled)
        }
    }

    func testArtworkCrossfadeDefaultsOnAndPersistsBothChoices() {
        let suite = "Airmedy.ArtworkCrossfadeTests.\(UUID().uuidString)"
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        let state = AppearanceState(preferences: preferences)
        XCTAssertTrue(state.artworkCrossfade)
        preferences.set(false, forKey: "appearance.fullscreenArtworkCrossfade")
        XCTAssertFalse(AppearanceState(preferences: preferences).artworkCrossfade)
        for enabled in [false, true] {
            state.artworkCrossfade = enabled
            XCTAssertEqual(AppearanceState(preferences: preferences).artworkCrossfade, enabled)
        }
    }

    func testArtworkBlendLastsThreeSecondsForTheIncomingTrack() {
        let start = ContinuousClock.now
        for seconds in [2.0, 8.0] {
            let fade = PlaybackCrossfade(incomingID: "b", duration: seconds, startedAt: start)
            XCTAssertEqual(PlaybackArtworkBlend.duration(for: fade, currentID: "b", at: start + .seconds(1)), 3)
            XCTAssertNil(PlaybackArtworkBlend.duration(for: fade, currentID: "c", at: start))
            XCTAssertNil(PlaybackArtworkBlend.duration(for: fade, currentID: "b", at: start + .seconds(seconds) - .milliseconds(10)))
            XCTAssertNil(PlaybackArtworkBlend.duration(for: fade, currentID: "b", at: start + .seconds(seconds)))
        }
        XCTAssertNil(PlaybackArtworkBlend.duration(for: nil, currentID: "b", at: start))
    }

    func testAppUsesNativeOverlayScrollbars() {
        XCTAssertEqual(NSScroller.preferredScrollerStyle, .overlay)
        XCTAssertEqual(NSScrollView().scrollerStyle, .overlay)
    }

    func testRestorationValidationAndPersistence() {
        let suite = "Airmedy.AppearanceTests.\(UUID().uuidString)"
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        preferences.set("unknown", forKey: AppearanceState.languageKey)
        preferences.set("unknown", forKey: AppearanceState.themeKey)
        preferences.set("#F00", forKey: AppearanceState.primaryKey)
        let state = AppearanceState(preferences: preferences)
        XCTAssertEqual(state.language, .en)
        XCTAssertEqual(state.theme, .system)
        XCTAssertEqual(state.primary.hex, "#E11D48")

        for language in AppLanguage.allCases {
            state.language = language
            XCTAssertEqual(AppearanceState(preferences: preferences).language, language)
        }
        for theme in AppTheme.allCases {
            state.theme = theme
            XCTAssertEqual(AppearanceState(preferences: preferences).theme, theme)
        }
        state.setPrimary(" #ea580c ")
        for invalid in ["#F00", "#12345678", "red", "#GG0000", "#１２３４５６"] {
            state.setPrimary(invalid)
            XCTAssertEqual(state.primary.hex, "#EA580C")
        }
        XCTAssertEqual(AppearanceState(preferences: preferences).primary.hex, "#EA580C")
    }

    func testFullscreenArtworkDefaultsToSquareAndMigratesLegacySelection() {
        let suite = "Airmedy.FullscreenArtworkTests.\(UUID().uuidString)"
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        let key = AppearanceState.fullscreenArtworkKey
        let legacyKey = "appearance.fullscreenVinyl"
        XCTAssertEqual(AppearanceState(preferences: preferences).fullscreenArtwork, .square)
        preferences.set("unknown", forKey: key)
        XCTAssertEqual(AppearanceState(preferences: preferences).fullscreenArtwork, .square)

        for (showsVinyl, mode) in [(false, FullscreenArtworkMode.square), (true, .vinyl)] {
            preferences.removeObject(forKey: key)
            preferences.set(showsVinyl, forKey: legacyKey)
            let state = AppearanceState(preferences: preferences)
            XCTAssertEqual(state.fullscreenArtwork, mode)
            XCTAssertEqual(preferences.string(forKey: key), mode.rawValue)

            let otherMode: FullscreenArtworkMode = showsVinyl ? .square : .vinyl
            state.fullscreenArtwork = otherMode
            XCTAssertEqual(preferences.string(forKey: key), otherMode.rawValue)
            XCTAssertEqual(AppearanceState(preferences: preferences).fullscreenArtwork, otherMode)
        }
    }

    func testFullscreenBackgroundPersistsAndRejectsUnknownValues() {
        let suite = "Airmedy.FullscreenTests.\(UUID().uuidString)"
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        XCTAssertEqual(AppearanceState(preferences: preferences).fullscreenBackground, .living)
        preferences.set("unknown", forKey: AppearanceState.fullscreenBackgroundKey)
        let state = AppearanceState(preferences: preferences)
        XCTAssertEqual(state.fullscreenBackground, .living)
        for mode in ArtworkBackgroundMode.allCases {
            state.fullscreenBackground = mode
            XCTAssertEqual(AppearanceState(preferences: preferences).fullscreenBackground, mode)
        }
    }

    func testLyricsBackgroundPersistsIndependentlyOfFullscreen() {
        let suite = "Airmedy.LyricsBackgroundTests.\(UUID().uuidString)"
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        XCTAssertEqual(AppearanceState(preferences: preferences).lyricsBackground, .living)
        preferences.set("unknown", forKey: AppearanceState.lyricsBackgroundKey)
        let state = AppearanceState(preferences: preferences)
        XCTAssertEqual(state.lyricsBackground, .living)
        state.fullscreenBackground = .solid
        for mode in ArtworkBackgroundMode.allCases {
            state.lyricsBackground = mode
            let restored = AppearanceState(preferences: preferences)
            XCTAssertEqual(restored.lyricsBackground, mode)
            XCTAssertEqual(restored.fullscreenBackground, .solid)
        }
    }

    func testLivingArtworkStyleDefaultsToMeshAndPersists() {
        let suite = "Airmedy.LivingArtworkStyleTests.\(UUID().uuidString)"
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        XCTAssertEqual(AppearanceState(preferences: preferences).livingArtworkStyle, .mesh)
        preferences.set("unknown", forKey: AppearanceState.livingArtworkStyleKey)
        let state = AppearanceState(preferences: preferences)
        XCTAssertEqual(state.livingArtworkStyle, .mesh)
        for style in LivingArtworkStyle.allCases {
            state.livingArtworkStyle = style
            let restored = AppearanceState(preferences: preferences)
            XCTAssertEqual(restored.livingArtworkStyle, style)
            XCTAssertEqual(restored.fullscreenBackground, .living)
        }
    }

    func testSourcePrimaryForegroundRegressionCases() {
        for hex in ["#EA580C", "#E11D48"] {
            XCTAssertEqual(ThemeColor(hex)!.foreground, Color.white)
        }
        for hex in ["#FEF3C7", "#FFFFFF"] {
            XCTAssertEqual(ThemeColor(hex)!.foreground, ThemeColor("#18181B")!.color)
        }
    }

    func testSystemResolvesToLightOrDarkWhileBlackStaysDistinct() {
        XCTAssertEqual(AppTheme.system.resolved(for: .light), .light)
        XCTAssertEqual(AppTheme.system.resolved(for: .dark), .dark)
        XCTAssertNil(AppTheme.system.colorScheme)
        XCTAssertEqual(AppTheme.black.resolved(for: .light), .black)
        XCTAssertEqual(AppTheme.black.colorScheme, .dark)
        XCTAssertNotEqual(ThemePalette(theme: .black).background, ThemePalette(theme: .dark).background)
    }

    func testWindowPublishesSystemSchemeAfterBlackAndTracksAppearanceChanges() {
        let suite = "Airmedy.AppearanceTests.\(UUID().uuidString)"
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        let originalAppearance = NSApp.appearance
        defer { NSApp.appearance = originalAppearance }
        NSApp.appearance = NSAppearance(named: .aqua)
        let state = AppearanceState(preferences: preferences)
        state.theme = .black

        var preferredScheme: ColorScheme?
        let host = NSHostingView(rootView: Color.clear
            .modifier(AppAppearance(appearance: state))
            .onPreferenceChange(PreferredColorSchemeKey.self) { preferredScheme = $0 })
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        host.layoutSubtreeIfNeeded()

        func expectScheme(_ scheme: ColorScheme) {
            let updated = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in preferredScheme == scheme }, object: nil)
            wait(for: [updated], timeout: 2)
        }

        expectScheme(.dark)
        state.theme = .system
        expectScheme(.light)
        NSApp.appearance = NSAppearance(named: .darkAqua)
        expectScheme(.dark)
    }
}
