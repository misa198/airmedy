# Lyrics

The mobile player shows a lyric from the active library snapshot or from a provider lookup saved on the device. Shared Kotlin code prepares the selected lyric and computes its timeline. Android and iOS own source selection, storage, and fullscreen rendering. [Shared preparation](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/lyrics/PrepareLyrics.kt) · [Android player wiring](../../androidApp/src/main/kotlin/me/misa198/airmedy/MainActivity.kt) · [iOS player model](../../iosApp/iosApp/Lyrics/PlayerLyricsModel.swift)

## Platform status

| Capability | Shared | Android | iOS |
| --- | --- | --- | --- |
| Source selection | Lyric model and provider lookup | Compose observes desktop and provider rows | App-scoped model reloads on track and library changes |
| Find Lyrics | Plugin search and lyric validation | Compose search and preview | SwiftUI search and preview |
| Timed playback | Format detection, line groups, focus, and auxiliary tracks | Compose renders the shared timeline | SwiftUI renders a Swift snapshot of the shared timeline |
| Provider cache | Track ID and lyric fields | Room | SQLite |

## Ownership and data flow

| Component | Responsibility |
| --- | --- |
| Shared `LyricsPluginService` | Queries enabled providers and ranks returned variants. Format and provider priority affect future lookups. [Plugin service](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/lyrics/LyricsPluginService.kt) |
| Shared `PrepareLyrics`, `LyricsTimeline`, `LyricsAuxiliaryTracks` | Prepare plain or timed content, resolve the playing and focused groups from playback time, and expose translation and romanization choices. [Preparation](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/lyrics/PrepareLyrics.kt) · [Timeline](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/lyrics/LyricsTimeline.kt) · [Auxiliary tracks](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/lyrics/LyricsAuxiliaryTracks.kt) |
| Android `MainActivity` and `AndroidLyricsService` | Observe the active track's Room data, choose which lyric to show, and run provider lookup. Fullscreen prepares the selected lyric off the UI thread. [Activity](../../androidApp/src/main/kotlin/me/misa198/airmedy/MainActivity.kt) · [Service](../../androidApp/src/main/kotlin/me/misa198/airmedy/lyrics/AndroidLyricsService.kt) · [Lyrics panel](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/navigation/FullScreenPlayerLyricsPanel.kt) |
| iOS `PlayerLyricsModel` and `TrackLyricsService` | Read the active mirror through `LyricsLibrary`, manage lookup, and publish the selected lyric. `PreparedLyrics` maps prepared Kotlin content into Swift values for rendering. [App wiring](../../iosApp/iosApp/iOSApp.swift) · [Service and port](../../iosApp/iosApp/Lyrics/TrackLyricsService.swift) · [Swift projection](../../iosApp/iosApp/Lyrics/PreparedLyrics.swift) |

## Shared contract

### Format preparation

An explicit format selects its parser. Untagged content checks for a TTML root, then Lyricify headers and numeric timing signatures, then tries the LRC family. LRC and SPL share a parser. TTML has its own parser. YRC, QRC, Lyricify Lines (LYL), Lyricify Syllable (LYS), and Lyricify Quick Export (LQE) use the additional parser. Plain text displays without timing. Untagged non-TTML content with no usable timed span falls back to plain text. Blank content, content over 1 MiB in UTF-8, malformed TTML, and timed formats without a usable span are invalid. For example, untagged `First phrase` displays as text, while the same content tagged LRC is invalid. An untagged TTML document with a timed `<p>` can play even without an Apple lyric key. [Preparation](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/lyrics/PrepareLyrics.kt) · [Extended format detection](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/lyrics/AdditionalLyricsParser.kt) · [Parser and preparation examples](../../sharedLogic/src/commonTest/kotlin/me/misa198/airmedy/lyrics/LyricsTimelineTest.kt)

The prepared timeline enables a left-to-right karaoke fill for word-timed TTML, SPL and untagged LRC-family lyrics with word timing, and timed YRC, QRC, LYS, and LQE. Explicit LRC and LYL highlight by line. For example, `[00:01.00]Hi [00:01.50]there[00:02.00]` prepares a word-timed SPL row from 1 to 2 s. Saving those bytes with an explicit LRC format switches the row to line highlighting. [Preparation](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/lyrics/PrepareLyrics.kt) · [Format fixtures](../../sharedLogic/src/commonTest/kotlin/me/misa198/airmedy/lyrics/AdditionalLyricsParserTest.kt)

### Timeline and auxiliary tracks

Each row represents a line group or an instrumental interlude. In TTML, an immediately following background vocal joins a single lead line in the same group. In other formats it joins when it shares the lead start or begins before the lead ends. A short gap can hold the previous highlight. A gap of at least 7 s, measured from the latest end of the preceding groups, gets an interlude row. For example, if overlapping groups end at 11 s and 13 s and the next group starts at 20 s, the interlude spans 13–20 s and lights one more dot at 17, 18, and 19 s. [Timeline](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/lyrics/LyricsTimeline.kt) · [Timing fixtures](../../sharedLogic/src/commonTest/kotlin/me/misa198/airmedy/lyrics/LyricsTimelineTest.kt)

Translations and romanizations come from the lyric content. TTML can carry them in the head or inline, LRC can attach follow-up translations, and LQE can match auxiliary sections by line start. The shared model groups options by language code or by numbered untagged slot. The player can show one translation and one romanization at a time. For example, a selected Vietnamese translation appears only under lines that carry that translation. Word-aligned romanization appears under its corresponding words when the row has word timing. [TTML parser](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/lyrics/TtmlLyricsParser.kt) · [LRC parser](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/lyrics/LrcLyricsParser.kt) · [LQE fixtures](../../sharedLogic/src/commonTest/kotlin/me/misa198/airmedy/lyrics/AdditionalLyricsParserTest.kt) · [Auxiliary track IDs](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/lyrics/LyricsAuxiliaryTracks.kt)

## Behavior

### Source selection and automatic lookup

Desktop Sync is the default and prefers the desktop document, with the saved provider lyric as fallback. Auto Fetch prefers the saved provider lyric, with the desktop document as fallback. A successful Find Lyrics choice takes priority for the current track until it changes. When there is no provider lyric or manual choice, automatic lookup runs if Auto Fetch is selected or the desktop content is absent or blank. The source order uses the presence of a stored lyric. If the selected lyric fails preparation, the panel shows Invalid Lyrics. [Android preference and lookup](../../androidApp/src/main/kotlin/me/misa198/airmedy/lyrics/LyricsPreferences.kt) · [Android activity](../../androidApp/src/main/kotlin/me/misa198/airmedy/MainActivity.kt) · [iOS source selection](../../iosApp/iosApp/Lyrics/PlayerLyricsModel.swift)

For example, a track with a desktop lyric and no saved provider lyric displays the desktop lyric immediately under Desktop Sync. Switching to Auto Fetch shows the loading state while the app asks for a playable provider variant. If lookup succeeds, the cached provider lyric takes priority. If lookup returns nothing or fails, loading ends and the desktop lyric is available again. Lookup is attempted once while the same track remains eligible. A track change or the end of eligibility cancels that lookup and allows a later eligible attempt. [Android activity](../../androidApp/src/main/kotlin/me/misa198/airmedy/MainActivity.kt) · [Android lookup](../../androidApp/src/main/kotlin/me/misa198/airmedy/lyrics/AndroidLyricsService.kt) · [iOS player model](../../iosApp/iosApp/Lyrics/PlayerLyricsModel.swift)

```mermaid
sequenceDiagram
    autonumber
    actor Listener
    participant Player as Player lyrics state
    participant Mirror as Active library mirror
    participant Lookup as Platform lyrics service
    participant Plugins as LyricsPluginService

    Listener->>Player: Play a track with Auto Fetch selected
    Player->>Mirror: Read lyrics for track ID
    Mirror-->>Player: Desktop lyric, empty provider cache
    Player->>Lookup: Look up track and show loading
    Lookup->>Plugins: Fetch with library metadata
    alt Playable provider variant returned
        Plugins-->>Lookup: Lyric with format and credit
        Lookup->>Mirror: Insert if track is active and cache is empty
        Mirror-->>Player: Saved provider lyric via read or observation
        Player-->>Listener: Show provider lyric
    else Lookup fails or returns no playable variant
        Plugins-->>Lookup: Failure or empty result
        Lookup-->>Player: Lookup ends
        Player-->>Listener: Show desktop lyric
    end
```

### Find Lyrics

Open Find Lyrics from the fullscreen track menu. The search starts with the title and first credited artist. A blank title disables search. Both terms are trimmed, and an edit to either drops the original ISRC while retaining the track's album and duration for the query. For example, changing `Song` to `Song (Live)` lets the provider match the entered terms without the studio recording's ISRC. Ranked candidates show the provider and format and open a rendered or numbered source preview. Select is enabled when preparation succeeds. Saving replaces the provider row for the sheet's track ID and applies immediately if that track is still loaded. If the track has left the active library, saving fails and the sheet shows the error. [Android service](../../androidApp/src/main/kotlin/me/misa198/airmedy/lyrics/AndroidLyricsService.kt) · [Android preview](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/components/FindLyricsPreviewContent.kt) · [iOS service](../../iosApp/iosApp/Lyrics/TrackLyricsService.swift) · [iOS search and preview](../../iosApp/iosApp/Playback/Views/Lyrics/FindLyricsView.swift)

### Fullscreen playback

The panel can show loading, lyrics unavailable, invalid lyrics, plain text, or synced rows. In follow mode the focused row stays near the top and neighboring rows fade and blur with distance. Line-timed active rows scale to 1.06, duet lines align to the trailing edge, and background vocals use smaller text. A scroll gesture browses at full emphasis, and following resumes after three idle seconds. Nearby follow transitions use staggered critically damped springs when motion is enabled. For example, with playback paused, tapping a timed row seeks to the first line's start. The Playback settings' Lyrics Glow defaults to on and adds a glow to the sung region when supported. Credit appears after the lyric, and only HTTP and HTTPS links are tappable. [Android panel](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/navigation/FullScreenPlayerLyricsPanel.kt) · [Android row rendering](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/navigation/FullScreenPlayerLyricLine.kt) · [Android credit](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/components/LyricsCreditText.kt) · [iOS timed view](../../iosApp/iosApp/Playback/Views/Lyrics/TimedLyricsView.swift) · [iOS row and credit rendering](../../iosApp/iosApp/Playback/Views/Lyrics/LyricLineViews.swift)

The language button appears when auxiliary tracks are available. Selecting the checked option clears it. Selections live with the fullscreen presentation and carry across tracks while that presentation stays open. For example, when the next track offers the same chosen language, its matching lines display that translation. Fullscreen control auto-hide and the optional screen-awake hold follow the [player UI contract](../player-ui/README.md). [Android fullscreen](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/navigation/FullScreenPlayer.kt) · [Android language menu](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/navigation/FullScreenPlayerLyricsPanel.kt) · [iOS language menu](../../iosApp/iosApp/Playback/Views/Lyrics/PlayerLyricsPanel.swift) · [iOS fullscreen](../../iosApp/iosApp/Playback/Views/FullScreenPlayerView.swift)

## Android

The focused row sits 40 dp from the top in the regular lyrics layout and 24 dp in Square, capped at half the available height. The nominal fades are 32 dp and 16 dp at the top respectively, and 96 dp at the bottom, capped to fit. For example, the Square layout keeps the focused row below the shorter top fade. Room flows drive source changes, and the lookup is tied to the current track and eligibility in Compose. [Lyrics panel](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/navigation/FullScreenPlayerLyricsPanel.kt) · [Activity](../../androidApp/src/main/kotlin/me/misa198/airmedy/MainActivity.kt)

## iOS

The player model shows loading while it reads stored lyrics for a new track as well as during automatic lookup. Library revisions reload the stored lyric, and a source preference change re-evaluates lookup. The timed panel remains eligible for frame updates during temporary foreground inactivity, such as when Control Center covers the player, and suspends them in the background. Reduce Motion jumps to the focused row without the follow spring. [App wiring](../../iosApp/iosApp/iOSApp.swift) · [PlayerLyricsModel](../../iosApp/iosApp/Lyrics/PlayerLyricsModel.swift) · [Fullscreen visibility](../../iosApp/iosApp/Playback/Views/FullScreenPlayerView.swift) · [Timed view](../../iosApp/iosApp/Playback/Views/Lyrics/TimedLyricsView.swift)

## Persistence and lifecycle

Both mirrors store one provider lyric per track ID with content, source, explicit format when known, and credit. In the same transaction as the write, the store checks the track is active. An automatic save inserts only if absent. A manual save replaces the row. For example, if Find Lyrics saves while an automatic fetch is in flight, the provider result cannot overwrite that choice. Snapshot activation deletes provider rows for removed tracks. A mirror reset clears the cache. Previously saved rows for tracks still in the mirror remain available offline when provider settings change. [Android mirror](../../androidApp/src/main/kotlin/me/misa198/airmedy/sync/SyncDatabase.kt) · [iOS write path](../../iosApp/iosApp/Lyrics/TrackLyricsService.swift) · [iOS snapshot and reset](../../iosApp/iosApp/Sync/Library/LibrarySyncStore.swift)

Android Room schema 13 adds nullable format and credit to the existing provider cache. A migrated schema 12 row still has its source and content, and playback detects its format. iOS SQLite creates `provider_lyrics` during schema upgrades, including upgrades from version 1. Source preference lives in Android's Lyrics DataStore and iOS `UserDefaults`. Playback appearance preferences are described in the [settings catalog](../settings/README.md). [Room migration](../../androidApp/src/main/kotlin/me/misa198/airmedy/sync/SyncDatabase.kt) · [Android preferences](../../androidApp/src/main/kotlin/me/misa198/airmedy/lyrics/LyricsPreferences.kt) · [iOS migration coverage](../../iosApp/iosAppTests/LyricsPlaybackTests.swift) · [iOS source preference](../../iosApp/iosApp/Lyrics/LyricsPluginSettingsModel.swift)

## Desktop interop

The active snapshot supplies the desktop lyric. Both clients preserve recognized formats and credit, and leave unknown or empty format tags for detection. Both advertise extended lyrics support. For example, a compatible Mac can send a selected YRC sidecar as YRC, and mobile preserves its word timing. Mobile provider choices are stored on the device. The [mobile library sync catalog](../library-sync/README.md) covers activation and mapping, and the [macOS sync catalog](../../../catalog/mobile-sync/README.md) owns the wire contract. Keep parser preparation and timing behavior aligned with the [macOS Lyrics contract](../../../catalog/lyrics/README.md). [Shared capability](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/sync/SyncCompatibility.kt) · [Android synced YRC test](../../androidApp/src/test/kotlin/me/misa198/airmedy/sync/DesktopLyricContentTest.kt)

## Invariants

- Choose sources and track the current selection by stable library track ID. For example, a candidate saved for track A after playback advances to B updates A's cache and leaves B's panel alone.
- Preserve stored format and credit through lookup, preview, and playback. For example, explicit LRC stays line-timed even when the same text would use word timing as untagged input.
- Keep automatic insertion and manual replacement inside the active-track transaction. For example, a lookup completing after snapshot activation cannot reintroduce a provider row for a removed track.

## Verification

With the [mobile build prerequisites](../build-and-release/README.md), run the focused suites from the repository root for changes to preparation, source resolution, or rendering. Replace `<simulator-udid>` with an installed iPhone simulator from the scheme's destination list.

```sh
rtk proxy ./mobile/gradlew -p mobile :sharedLogic:testAndroidHostTest \
    --tests 'me.misa198.airmedy.lyrics.*'
rtk proxy ./mobile/gradlew -p mobile :androidApp:testDevDebugUnitTest \
    --tests 'me.misa198.airmedy.lyrics.AndroidLyricsIntegrationTest' \
    --tests 'me.misa198.airmedy.sync.DesktopLyricContentTest' \
    --tests 'me.misa198.airmedy.ui.navigation.FullScreenLyricsPresentationTest'
rtk proxy xcodebuild test -project mobile/iosApp/iosApp.xcodeproj -scheme Airmedy \
    -destination 'id=<simulator-udid>' -only-testing:iosAppTests/LyricsPlaybackTests
```

Shared fixtures cover format detection, invalid input, background vocals, overlap, and auxiliary timing. Android host tests cover search terms, desktop YRC, and presentation timing. Android instrumented coverage exercises Room migration and cache races. iOS tests cover source selection, lookup, persistence and migration, Swift timeline projection, and credit links. For an authorized device check, play a synced word-timed lyric, browse until follow resumes, seek from a row while paused, and verify a saved Find Lyrics choice works offline. Use a compatible Mac to exercise actual extended-format transfer. [Shared timeline tests](../../sharedLogic/src/commonTest/kotlin/me/misa198/airmedy/lyrics/LyricsTimelineTest.kt) · [Android Room tests](../../androidApp/src/androidTest/kotlin/me/misa198/airmedy/sync/ProviderLyricsStoreTest.kt) · [Android presentation tests](../../androidApp/src/test/kotlin/me/misa198/airmedy/ui/navigation/FullScreenLyricsPresentationTest.kt) · [iOS LyricsPlaybackTests](../../iosApp/iosAppTests/LyricsPlaybackTests.swift)
