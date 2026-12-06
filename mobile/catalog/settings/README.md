# Settings

Settings is the mobile entry point for appearance, desktop sync, playback, integrations, and app information. The Settings stack belongs to the app shell on each platform. Preference adapters and feature models own the values and effects behind each control. [App shell](../app-shell/README.md)

## Platform status

| Settings path | Shared contract | Android | iOS |
| --- | --- | --- | --- |
| Appearance | System, Light, Dark, and OLED use the same stored mode values. | Theme and Reduce Transparency. [AppearanceContent](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/screens/AppearanceContent.kt) | Theme picker. [AppearanceSettingsView](../../iosApp/iosApp/Features/Settings/AppearanceSettingsView.swift) |
| Sync | Shared pairing and sync rules. The desktop catalog owns the wire contract. | Pairing scanner opens as a Settings page. Sync displays connection and transfer state. [SyncContent](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/screens/SyncContent.kt) | Pairing scanner opens in a sheet. Sync displays connection and transfer state. [SyncSettingsView](../../iosApp/iosApp/Features/Settings/SyncSettingsView.swift) · [Desktop pairing and sync](../../../catalog/mobile-sync/README.md) |
| Playback | Song Transition, Volume Normalization, and Equalizer open child pages. Fullscreen background, quality badge, lyrics glow, and keep-screen-on controls live on the Playback page. | Compose controls feed playback preferences. [PlaybackSettingsContent](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/screens/PlaybackSettingsContent.kt) · [PlaybackService](../../androidApp/src/main/kotlin/me/misa198/airmedy/player/PlaybackService.kt) | SwiftUI controls bind to playback preferences. [PlaybackSettingsView](../../iosApp/iosApp/Features/Settings/PlaybackSettingsView.swift) · [PlaybackModel](../../iosApp/iosApp/Playback/PlaybackModel.swift) |
| Integration → [Last.fm](../lastfm/README.md) | Each platform service owns account authorization and session state. | [LastFmService](../../androidApp/src/main/kotlin/me/misa198/airmedy/lastfm/LastFmService.kt) | [IntegrationSettingsView and LastFmSettingsView](../../iosApp/iosApp/Features/Settings/IntegrationSettingsView.swift) |
| Integration → Lyrics | The preferred source and the plugin provider and format priorities are separate choices. Both platforms use the shared plugin service. | [IntegrationContent](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/screens/IntegrationContent.kt) | [LyricsSettingsView](../../iosApp/iosApp/Features/Settings/LyricsSettingsView.swift) · [Shared lyrics plugin service](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/lyrics/LyricsPluginService.kt) |
| About | Installed version, GitHub, Sponsor, License, and Third-Party Licenses. | [AboutContent](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/screens/AboutContent.kt) | [AboutSettingsView](../../iosApp/iosApp/Features/Settings/AboutSettingsView.swift) |

## Ownership and data flow

Both roots show Appearance, Sync, Playback, Integration, and About in that order. Opening Integration and then Lyrics pushes two pages. One Back action returns to Integration. Android routes through `AppIntent.OpenPage` and `MainViewModel`. iOS uses typed `SettingsRoute` destinations on the Settings tab's navigation stack. [Android SettingsContent](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/screens/SettingsContent.kt) · [Android destination content](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/navigation/AppDestinationContent.kt) · [iOS SettingsView](../../iosApp/iosApp/Features/Settings/SettingsView.swift) · [iOS SettingsRoute](../../iosApp/iosApp/Features/Settings/SettingsRoute.swift)

On iOS, tap Info in the Lyrics navigation bar to open a system alert explaining Desktop Sync, Auto Fetch, and that automatically fetched lyrics stay on the mobile device. The alert uses the same copy as Android's Lyrics Info sheet. Tap OK to return to Lyrics. [iOS Lyrics Settings](../../iosApp/iosApp/Features/Settings/LyricsSettingsView.swift) · [Android app shell](../../androidApp/src/main/kotlin/me/misa198/airmedy/App.kt)

Android Settings uses the shared Compose `IconTile` for decorative symbols and artwork. For example, Sync uses a 28 dp tile in the Settings list and a 64 dp tile in its hero cards. The row label remains the accessible name. [IconTile](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/components/IconTile.kt) · [Sync Settings](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/screens/SyncContent.kt)

### Applying a preference

Selecting OLED updates the shell immediately and restores OLED on the next launch. Android dispatches `SetThemeMode`, writes through `ThemePreferences`, and renders the resulting DataStore flow in the shell state. iOS binds the picker to the app-owned observable `ThemePreferences` and applies its mode at the app root. Both fall back to System when the saved value is missing or unknown. Android's Reduce Transparency defaults to off and switches the glass treatment to opaque surfaces when enabled. [Android MainViewModel](../../androidApp/src/main/kotlin/me/misa198/airmedy/MainViewModel.kt) · [Android ThemePreferences](../../androidApp/src/main/kotlin/me/misa198/airmedy/settings/ThemePreferences.kt) · [iOS theme preferences](../../iosApp/iosApp/Theme/ThemePreferences.swift) · [iOS app root](../../iosApp/iosApp/iOSApp.swift) · [App shell appearance](../app-shell/README.md)

```mermaid
flowchart LR
    Android["Android theme picker"] --> MainViewModel
    MainViewModel --> AndroidPreferences["ThemePreferences / DataStore"]
    AndroidPreferences -->|Preference flow| MainViewModel
    MainViewModel -->|AppUiState| App["Compose app shell"]
    IOS["iOS theme picker"] --> IOSPreferences["ThemePreferences / UserDefaults"]
    IOSPreferences -->|Observed themeMode| iOSApp["SwiftUI app root"]
```

### Android foreground service lifecycle

A preference edit must leave foreground service startup to the playback or sync operation that needs it. For example, changing Crossfade with an empty queue writes DataStore through `PlaybackController.setCrossfadeSeconds` without opening a media notification. An idle service has no active track notification to promote within Android's foreground-service deadline. If playback is already running, `PlaybackService` observes the settings and refreshes the preload when no fade is in progress. A fade already underway keeps its timing. [PlaybackController](../../androidApp/src/main/kotlin/me/misa198/airmedy/player/PlaybackController.kt) · [PlaybackService](../../androidApp/src/main/kotlin/me/misa198/airmedy/player/PlaybackService.kt)

## Persistence

| Preference | Android DataStore | iOS UserDefaults |
| --- | --- | --- |
| Appearance | `appearance` holds `theme_mode` and `reduce_transparency`. [ThemePreferences](../../androidApp/src/main/kotlin/me/misa198/airmedy/settings/ThemePreferences.kt) | `theme_mode` stores the same `system`, `light`, `dark`, and `oled` values. [ThemePreferences](../../iosApp/iosApp/Theme/ThemePreferences.swift) |
| Playback and fullscreen | `playback_preferences` is shared by the playback, normalization, and equalizer adapters. Lyrics glow is stored with lyrics preferences. [PlaybackPreferences](../../androidApp/src/main/kotlin/me/misa198/airmedy/player/PlaybackPreferences.kt) · [NormalizationPreferences](../../androidApp/src/main/kotlin/me/misa198/airmedy/player/NormalizationPreferences.kt) · [EqualizerPreferences](../../androidApp/src/main/kotlin/me/misa198/airmedy/player/EqualizerPreferences.kt) | `PlaybackPreferences` owns the `playback.*` keys, including lyrics glow. It forwards audio settings to `PlaybackModel`. [PlaybackPreferences](../../iosApp/iosApp/Playback/PlaybackPreferences.swift) · [PlaybackModel](../../iosApp/iosApp/Playback/PlaybackModel.swift) |
| Lyrics source and plugins | `lyrics` holds `preferred_source`, `lyrics_glow`, and the encoded `lyrics_plugin_preferences`. [LyricsPreferences](../../androidApp/src/main/kotlin/me/misa198/airmedy/lyrics/LyricsPreferences.kt) · [AndroidLyricsPlugins](../../androidApp/src/main/kotlin/me/misa198/airmedy/lyrics/AndroidLyricsPlugins.kt) | `lyrics_preferred_source` stores the source. `lyrics_plugin_preferences` uses the shared codec for provider order, enabled flags, and format priorities. [LyricsPluginSettingsModel](../../iosApp/iosApp/Lyrics/LyricsPluginSettingsModel.swift) · [IOSLyricsPluginStore](../../iosApp/iosApp/Lyrics/Plugins/IOSLyricsPluginStore.swift) |

For example, setting Auto Fetch persists the preferred lyrics source across launches while retaining the saved provider and format order. Pairing identities and Last.fm sessions have dedicated stores. Connecting or disconnecting an account goes through the feature service. [Android pairing preferences](../../androidApp/src/main/kotlin/me/misa198/airmedy/pairing/PairingPreferences.kt) · [Android LastFmService](../../androidApp/src/main/kotlin/me/misa198/airmedy/lastfm/LastFmService.kt) · [iOS PairingIdentityStore](../../iosApp/iosApp/Sync/Pairing/PairingIdentityStore.swift) · [iOS LastFmSessionStore](../../iosApp/iosApp/LastFm/LastFmSessionStore.swift)

## About

Android reads the installed version from `BuildConfig.VERSION_NAME`. iOS reads `CFBundleShortVersionString` from the app bundle. GitHub opens the project repository, Sponsor opens the Airmedy sponsorship page, License opens the repository license, and Third-Party Licenses opens the repository's notices. For example, tapping Third-Party Licenses emits an `OpenExternalUrl` intent handled by `MainActivity` on Android and opens the same URL through SwiftUI `Link` on iOS. [Android AboutContent](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/screens/AboutContent.kt) · [Android MainActivity](../../androidApp/src/main/kotlin/me/misa198/airmedy/MainActivity.kt) · [iOS AboutSettingsView](../../iosApp/iosApp/Features/Settings/AboutSettingsView.swift) · [LICENSE](../../../LICENSE) · [NOTICES](../../../NOTICES)

## Verification

- Android host coverage checks theme fallback, Settings navigation, and preference updates flowing through the ViewModel with a test store. [ThemeModeTest](../../androidApp/src/test/kotlin/me/misa198/airmedy/settings/ThemeModeTest.kt) · [MainViewModelTest](../../androidApp/src/test/kotlin/me/misa198/airmedy/MainViewModelTest.kt)
- Android instrumented coverage exercises Settings scrolling, appearance selection, lyrics source and plugin controls, and About URL intents. Use an authorized device or emulator to check that changing Crossfade with no active playback produces no media notification and that the setting takes effect when playback starts. [AppNavigationTest](../../androidApp/src/androidTest/kotlin/me/misa198/airmedy/AppNavigationTest.kt) · [AppearanceContentTest](../../androidApp/src/androidTest/kotlin/me/misa198/airmedy/ui/screens/AppearanceContentTest.kt) · [IntegrationContentTest](../../androidApp/src/androidTest/kotlin/me/misa198/airmedy/ui/screens/IntegrationContentTest.kt)
- iOS tests cover remembering the last crossfade duration, playback preference changes reaching the player, and plugin setting persistence. In the simulator, check the Settings stack, theme restoration after relaunch, About links, and the installed version. [PlaybackPersistenceTests](../../iosApp/iosAppTests/PlaybackPersistenceTests.swift) · [LyricsPluginTests](../../iosApp/iosAppTests/LyricsPluginTests.swift) · [Mobile build and test setup](../build-and-release/README.md)
