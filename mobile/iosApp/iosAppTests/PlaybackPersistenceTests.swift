import SharedLogic
import XCTest
@testable import Airmedy

@MainActor
final class PlaybackPreferencesTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() {
        suiteName = "PlaybackPreferencesTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
    }

    func testDefaultsMatchAndroid() {
        let preferences = PlaybackPreferences(defaults: defaults)
        XCTAssertEqual(preferences.crossfadeSeconds, 0)
        XCTAssertEqual(preferences.crossfadeDuration, 4)
        XCTAssertTrue(preferences.blendArtworkDuringCrossfade)
        XCTAssertEqual(preferences.equalizerPresetKey, "flat")
        XCTAssertEqual(preferences.normalizationTargetLufs, -14)
        XCTAssertTrue(preferences.normalizationPreventClip)
    }

    func testCrossfadeToggleRemembersTheLastDuration() {
        let preferences = PlaybackPreferences(defaults: defaults)
        preferences.crossfadeEnabled = true
        preferences.crossfadeDuration = 9
        XCTAssertEqual(preferences.settings.crossfadeSeconds, 9)
        preferences.crossfadeEnabled = false
        XCTAssertEqual(preferences.settings.crossfadeSeconds, 0)
        preferences.crossfadeEnabled = true
        XCTAssertEqual(preferences.settings.crossfadeSeconds, 9)
        XCTAssertEqual(PlaybackPreferences(defaults: defaults).crossfadeSeconds, 9)
    }

    func testFullscreenBackgroundRemembersLivingStyleWhileSolidIsSelected() {
        let preferences = PlaybackPreferences(defaults: defaults)
        XCTAssertTrue(preferences.livingArtworkBackground)
        XCTAssertEqual(preferences.livingArtworkStyle, .mesh)

        preferences.livingArtworkStyle = .blurred
        preferences.livingArtworkBackground = false

        let reloaded = PlaybackPreferences(defaults: defaults)
        XCTAssertFalse(reloaded.livingArtworkBackground)
        reloaded.livingArtworkBackground = true
        XCTAssertEqual(PlaybackPreferences(defaults: defaults).livingArtworkStyle, .blurred)
    }

    func testEqualizerEditsBelongToTheirPresetAndPersist() {
        let preferences = PlaybackPreferences(defaults: defaults)
        preferences.equalizerPresetKey = "rock"
        preferences.setEqualizerBand(0, gain: 3.3)
        XCTAssertEqual(preferences.equalizerGains[0], 3.5)
        preferences.equalizerPresetKey = "pop"
        XCTAssertEqual(preferences.equalizerGains, EqualizerCatalog.preset("pop").gains)

        let reloaded = PlaybackPreferences(defaults: defaults)
        reloaded.equalizerPresetKey = "rock"
        XCTAssertEqual(reloaded.equalizerGains[0], 3.5)
        reloaded.resetEqualizerPreset()
        XCTAssertEqual(reloaded.equalizerGains, EqualizerCatalog.preset("rock").gains)
    }

    func testChangesNotifyThePlayer() {
        let preferences = PlaybackPreferences(defaults: defaults)
        var received: [PlaybackSettings] = []
        preferences.onChange = { received.append($0) }
        preferences.normalizationEnabled = true
        XCTAssertEqual(received.last?.normalizationEnabled, true)
        preferences.disableNormalization()
        XCTAssertEqual(received.last?.normalizationEnabled, false)
    }
}

final class PlaybackSessionStoreTests: XCTestCase {
    func testRoundTripsTheQueueAndPosition() throws {
        let suite = "PlaybackSessionStoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = PlaybackSessionStore(defaults: defaults)
        let snapshot = PlaybackQueueSnapshot(originalTrackIds: ["a", "b", "c"], activeTrackIds: ["c", "a", "b"],
                                             currentIndex: 1, shuffle: true, repeatMode: .all)
        store.save(PlaybackSessionStore.Session(snapshot: snapshot, positionMs: 42_000))

        let restored = try XCTUnwrap(store.load())
        XCTAssertEqual(restored.snapshot, snapshot)
        XCTAssertEqual(restored.positionMs, 42_000)
    }

    func testCorruptSessionIsDiscarded() throws {
        let suite = "PlaybackSessionStoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(Data("not json".utf8), forKey: PlaybackSessionStore.key)
        let store = PlaybackSessionStore(defaults: defaults)
        XCTAssertNil(store.load())
        XCTAssertNil(defaults.data(forKey: PlaybackSessionStore.key))
    }
}
