# Airmedy Mobile Feature Catalog

This catalog documents the behavior, ownership, and verification of Airmedy on Android and iOS. Both apps use the Kotlin Multiplatform `sharedLogic` module and own their native UI, platform adapters, and lifecycle. For setup and quick commands, see the [mobile README](../README.md).

## Feature index

| Page | Covers | Shared | Android | iOS |
| --- | --- | --- | --- | --- |
| [Architecture](architecture/README.md) | Module boundaries, composition, and Kotlin–Swift interop | [SharedLogic build](../sharedLogic/build.gradle.kts) | [AirmedyApplication](../androidApp/src/main/kotlin/me/misa198/airmedy/AirmedyApplication.kt) | [iOSApp](../iosApp/iosApp/iOSApp.swift) |
| [Build and release](build-and-release/README.md) | App identity, native dependencies, versioning, CI, and distribution | [Gradle settings](../settings.gradle.kts) | [App build](../androidApp/build.gradle.kts) | [Xcode project](../iosApp/iosApp.xcodeproj/project.pbxproj) |
| [App shell](app-shell/README.md) | Tab stacks, navigation chrome, themes, and reusable controls | — | [App](../androidApp/src/main/kotlin/me/misa198/airmedy/App.kt) | [AppShellView](../iosApp/iosApp/App/AppShellView.swift) |
| [Settings](settings/README.md) | Settings routes, preferences, and About | — | [SettingsContent](../androidApp/src/main/kotlin/me/misa198/airmedy/ui/screens/SettingsContent.kt) | [SettingsView](../iosApp/iosApp/Features/Settings/SettingsView.swift) |
| [Pairing](pairing/README.md) | Trusted identity, discovery, MQTT sessions, and Local Network access | [PairingProtocol](../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/pairing/PairingProtocol.kt) | [SyncViewModel](../androidApp/src/main/kotlin/me/misa198/airmedy/SyncViewModel.kt) | [SyncModel](../iosApp/iosApp/Sync/SyncModel.swift) |
| [Library sync](library-sync/README.md) | Plan validation, asset transfer, and mirror activation | [LibrarySync](../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/sync/LibrarySync.kt) | [LibrarySyncService](../androidApp/src/main/kotlin/me/misa198/airmedy/sync/LibrarySyncService.kt) | [LibrarySyncStore](../iosApp/iosApp/Sync/Library/LibrarySyncStore.swift) |
| [Playlists](playlists/README.md) | Editing, Favorites, local projection, and reconciliation | [PlaylistSync](../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/sync/PlaylistSync.kt) | [PlaylistDetailsViewModel](../androidApp/src/main/kotlin/me/misa198/airmedy/ui/screens/PlaylistDetailsViewModel.kt) | [LibraryPlaylistEditor](../iosApp/iosApp/Features/Library/LibraryPlaylistEditor.swift) |
| [Library](library/README.md) | Home, browse, Search, sorting, entity detail, and Track Info | [LibrarySync models](../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/sync/LibrarySync.kt) | [LibraryContent](../androidApp/src/main/kotlin/me/misa198/airmedy/ui/screens/LibraryContent.kt) | [LibraryView](../iosApp/iosApp/Features/Library/LibraryView.swift) |
| [Playback](playback/README.md) | Queue, audio engines, transitions, EQ, normalization, and restore | [PlaybackQueue](../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/player/PlaybackQueue.kt) | [PlaybackService](../androidApp/src/main/kotlin/me/misa198/airmedy/player/PlaybackService.kt) | [PlaybackService](../iosApp/iosApp/Playback/PlaybackService.swift) |
| [Player UI](player-ui/README.md) | Mini player, fullscreen layouts, gestures, Queue, and Living Artwork | [PlaybackQueue](../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/player/PlaybackQueue.kt) | [FullScreenPlayer](../androidApp/src/main/kotlin/me/misa198/airmedy/ui/navigation/FullScreenPlayer.kt) | [FullScreenPlayerView](../iosApp/iosApp/Playback/Views/FullScreenPlayerView.swift) |
| [Mood Radio](mood-radio/README.md) | Analysis eligibility, seed selection, and queue refill | [MoodRadio](../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/mood/MoodRadio.kt) | [PlaybackController](../androidApp/src/main/kotlin/me/misa198/airmedy/player/PlaybackController.kt) | [PlaybackModel](../iosApp/iosApp/Playback/PlaybackModel.swift) |
| [Listening](listening/README.md) | Listening sessions, playback attempts, retention, and history exchange | [ListeningTracker](../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/player/ListeningTracker.kt), [ListeningSync](../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/sync/ListeningSync.kt) | [SyncDatabase](../androidApp/src/main/kotlin/me/misa198/airmedy/sync/SyncDatabase.kt) | [LibrarySyncStore](../iosApp/iosApp/Sync/Library/LibrarySyncStore.swift) |
| [Insight](insight/README.md) | Library and History metrics, filters, charts, and rankings | [ListeningSync models](../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/sync/ListeningSync.kt) | [InsightViewModel](../androidApp/src/main/kotlin/me/misa198/airmedy/ui/screens/InsightViewModel.kt) | [LibraryInsight](../iosApp/iosApp/Sync/Library/LibraryInsight.swift) |
| [Lyrics](lyrics/README.md) | Sources, Find Lyrics, parsing, timelines, and rendering | [PrepareLyrics](../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/lyrics/PrepareLyrics.kt) | [AndroidLyricsService](../androidApp/src/main/kotlin/me/misa198/airmedy/lyrics/AndroidLyricsService.kt) | [TrackLyricsService](../iosApp/iosApp/Lyrics/TrackLyricsService.swift) |
| [Lyrics plugins](lyrics-plugins/README.md) | Provider installation, ranking, and Lua runtime | [LyricsPluginService](../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/lyrics/LyricsPluginService.kt) | [AndroidLyricsPlugins](../androidApp/src/main/kotlin/me/misa198/airmedy/lyrics/AndroidLyricsPlugins.kt) | [IOSLyricsPluginStore](../iosApp/iosApp/Lyrics/Plugins/IOSLyricsPluginStore.swift) |
| [Last.fm](lastfm/README.md) | Account authorization, Now Playing, and scrobbling | [LastFmScrobbleTracker](../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/lastfm/LastFmScrobbleTracker.kt) | [LastFmService](../androidApp/src/main/kotlin/me/misa198/airmedy/lastfm/LastFmService.kt) | [IOSLastFmService](../iosApp/iosApp/LastFm/IOSLastFmService.swift) |
| [App updates](app-update/README.md) | Startup checks, release channels, and update notices | [CheckForAppUpdate](../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/update/CheckForAppUpdate.kt) | [AppUpdateViewModel](../androidApp/src/main/kotlin/me/misa198/airmedy/update/AppUpdateViewModel.kt) | [AppUpdateModel](../iosApp/iosApp/Update/AppUpdateModel.swift) |

## Platform parity

| Capability | Android | iOS |
| --- | --- | --- |
| [Navigation and appearance](app-shell/README.md) | Compose tab stacks and floating glass navigation. Includes app-level Reduce Transparency. | SwiftUI tab stacks and a native tab bar accessory. Both apps offer System, Light, Dark, and OLED. |
| [Pairing](pairing/README.md) | QR scanner, clipboard, or pairing link. Local Network runtime permission on Android 17 and later. | QR scanner, photo picker, clipboard, or pairing link. System Local Network consent. |
| [Library sync](library-sync/README.md) | Room mirror. A foreground service can continue a transfer with the screen off. | SQLite mirror. A transfer can use system-limited background time. |
| [Library and Search](library/README.md) | Home, browse, sorting, entity details, and Room-backed Search. | The same surfaces, with Swift ranking over local projections. |
| [Playlists](playlists/README.md) | Manual playlist editing, membership reordering, covers, Favorites, and reconciliation. | Editing, covers, Favorites, and reconciliation. Manual playlist detail displays the saved membership order. |
| [Playback](playback/README.md) | FFmpeg and AAudio. MediaSession and notification controls. | SFBAudioEngine and AVAudioEngine. Now Playing and remote commands. Both apps support gapless playback, crossfade, EQ, and normalization. |
| [Fullscreen layout and output](player-ui/README.md) | Phone, Square, and Wide layouts. Android Output Switcher in Phone and Wide. | Stacked or side-by-side controls with an AirPlay route picker. |
| [Mood Radio](mood-radio/README.md) | Seed and refill from eligible tracks in the active Room mirror. | Uses the same selection logic and requires cached audio for eligible tracks. |
| [Listening and Insight](listening/README.md) | Room-backed history and history exchange. Vico charts in Insight. | SQLite-backed history and history exchange. Swift Charts in [Insight](insight/README.md). |
| [Lyrics and providers](lyrics/README.md) | Synced and provider lyrics, shared timeline rendered by Compose, and a Room provider cache. | The same sources and [provider rules](lyrics-plugins/README.md), with a SwiftUI timeline and a SQLite provider cache. |
| [Last.fm](lastfm/README.md) | Account linking, Now Playing, scrobbles, and love or unlove from the player’s Favorites toggle. | Account linking, Now Playing, scrobbles, and love or unlove from individual Favorites toggles. |
| [Update notices](app-update/README.md) | Production builds check the Android release channel. The dialog supports Markdown and images. | Release builds check the iOS release channel. The sheet renders Markdown text. |

## macOS catalog boundaries

| macOS catalog | Ownership |
| --- | --- |
| [Mobile sync](../../catalog/mobile-sync/README.md) | Owns pairing and sync wire contracts, desktop authorization and scope, and desktop processing. The mobile pairing, library sync, playlists, and listening pages cover client behavior. |
| [Lyrics plugins](../../catalog/lyrics-plugins/README.md) | Describes the macOS plugin host and provider behavior. The mobile lyrics plugins page covers the shared mobile service and its Android and iOS adapters. |
| [Metadata](../../catalog/metadata/README.md) | Owns macOS metadata editing and file writes. The mobile library and library sync pages cover how desktop metadata is consumed and displayed on mobile. |
| [Player](../../catalog/player/README.md) | Owns macOS transport, queue, and audio behavior. The mobile playback and player UI pages cover local playback of synced assets. |

## Catalog maintenance

- Read the owning page before changing a mobile feature. For navigation, themes, shared controls, screen layout, accessibility, or UI verification, start with App shell and the page for the affected screen.
- Update the owning page in the same change when behavior, business rules, invariants, ownership, setup, persistence, protocols, or lifecycle change. Update the parity table when the change affects platform coverage or behavior. Leave entries as they are for cosmetic edits and refactors that preserve the contract.
- Keep pages in English and organize them by feature. Describe shared rules once, with a concrete example and links to the owning source. Record platform-specific behavior in the corresponding section and link to the macOS contract for interoperable features.
- Keep setup and quick commands in the mobile README and record targeted tests and any required device or interoperability checks on the feature page. Verify local links and whitespace after documentation edits.

## Feature page template

Use the sections that apply to the feature.

```markdown
# <Feature>

Summarize the feature, its owner, and its scope. Link the main source files.

## Platform status

| Capability | Shared | Android | iOS |
| --- | --- | --- | --- |
| <Capability> | <Common rule or model> | <Support and differences> | <Support and differences> |

## Ownership and data flow

Trace the operation from the caller through the service and ports to the
adapters. List the owning components and link their source files.

## Shared contract

Document the common rules with concrete examples.

## Behavior

Describe observable actions, outcomes, and relevant failure cases.

## Android

Describe Android-specific behavior and ownership.

## iOS

Describe iOS-specific behavior and ownership.

## Persistence and lifecycle

Describe storage, migration, cancellation, and cleanup where applicable.

## Desktop interop

Link the owning macOS contract and describe the mobile client's role.

## Invariants

List the guarantees that changes must preserve.

## Verification

List the focused Gradle or Xcode suites and any required manual, device,
or interoperability checks.
```
