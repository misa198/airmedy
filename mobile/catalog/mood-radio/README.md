# Mood Radio

Mood Radio builds a playback queue around a seed track from the active synced library. The platform playback service owns the seed and replenishes the queue using the shared Kotlin selector. [Shared selector](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/mood/MoodRadio.kt) · [Playback](../playback/README.md)

## Platform status

| Shared | Android | iOS |
| --- | --- | --- |
| Candidate ranking, diversity, batch size, and refill threshold | Compose track menus and a Queue indicator. Eligibility comes from the active Room mirror. | SwiftUI track menus and a Queue indicator. Eligibility comes from the active SQLite mirror and requires cached audio. |

## Ownership and data flow

```mermaid
flowchart LR
    AM["Compose track menu"] --> AC["PlaybackController"] --> AS["Android PlaybackService"]
    IM["SwiftUI track menu"] --> IP["PlaybackModel"] --> IS["iOS PlaybackService"]
    AR["Room sync mirror"] --> AS
    IR["SQLite sync mirror"] --> IS
    AS --> MR["Shared Mood Radio selector"]
    IS --> BR["IosMoodRadio"] --> MR
    AS --> PQ["Shared PlaybackQueue"]
    IS --> PQ
```

| Owner | Responsibility |
| --- | --- |
| Shared | `selectMoodRadio` takes a seed ID, analysis values, and excluded track IDs, then returns a batch. `PlaybackQueue` applies the replacement or append. [MoodRadio](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/mood/MoodRadio.kt) · [PlaybackQueue](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/player/PlaybackQueue.kt) |
| Android | `PlaybackController` sends the seed ID to the foreground playback service. The service reads the sync store and publishes the queue and radio activity as flows. [PlaybackController](../../androidApp/src/main/kotlin/me/misa198/airmedy/player/PlaybackController.kt) · [PlaybackService](../../androidApp/src/main/kotlin/me/misa198/airmedy/player/PlaybackService.kt) |
| iOS | `PlaybackModel` sends the seed ID to the service actor. The actor reads the library playback port, invokes Kotlin through `IosMoodRadio`, and publishes eligibility and activity in its playback snapshot. [PlaybackModel](../../iosApp/iosApp/Playback/PlaybackModel.swift) · [PlaybackService](../../iosApp/iosApp/Playback/PlaybackService.swift) · [Kotlin bridge](../../sharedLogic/src/iosMain/kotlin/me/misa198/airmedy/interop/IosInterop.kt) |

## Shared contract

The seed and each candidate need energy, danceability, brightness, and tempo. The selector excludes the seed and any supplied track IDs before keeping the nearest 80 candidates. Distance is Euclidean across the four features, with the tempo difference divided by 200 BPM. For tracks whose other features match, a 20 BPM difference contributes a distance of 0.1. [MoodRadio](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/mood/MoodRadio.kt)

Each batch contains up to 15 tracks. For the first three picks, selection considers up to the nearest 20 remaining candidates. Later picks consider the rest of the ranked pool. Random choice favors closer candidates and first looks for a new album and a primary artist outside the last three recorded artist IDs in the batch. If that yields no options, it allows a repeated album, then a repeated artist. For example, a batch can fill from a single album when that album supplies all eligible neighbors. [MoodRadio](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/mood/MoodRadio.kt)

## Behavior

**Start Mood Radio** appears in eligible track menus on Home, in Library and Search, in the fullscreen player menu, and on queue rows. The Queue header shows radio activity while the service has an active seed. The action depends on seed eligibility. Starting with zero eligible neighbors leaves the current playback session alone. [Android track menu](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/components/TrackContextMenu.kt) · [Android Queue header](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/navigation/FullScreenPlayerQueuePanel.kt) · [iOS track menu](../../iosApp/iosApp/Features/Library/LibraryDetailTrackActions.swift) · [iOS Queue header](../../iosApp/iosApp/Playback/Views/FullScreenPlayerView.swift)

Starting from the current track replaces the queue around it and preserves its loaded position and playing or paused state. Starting from another track replaces the queue and plays that seed first. A refill uses the original seed when fewer than three tracks remain ahead. It excludes the entire active queue, including played entries, then appends new IDs in selection order. The service remembers the current ID and queue length of the last attempt to avoid retrying the same empty refill repeatedly. [Android playback service](../../androidApp/src/main/kotlin/me/misa198/airmedy/player/PlaybackService.kt) · [iOS playback service](../../iosApp/iosApp/Playback/PlaybackService.swift)

For example, start from a paused seed at 250 ms with 20 usable neighbors. The queue starts with the seed and 15 neighbors, and the seed stays paused at 250 ms. Advancing to index 13 leaves two tracks ahead and appends the five unused neighbors after the original 16 entries. [LibraryPlaybackTests](../../iosApp/iosAppTests/LibraryPlaybackTests.swift)

## Android

Menu eligibility comes from active analysis documents with all four values parseable as numbers. At selection time the Room store maps those documents onto active library track IDs, album IDs, and first artist IDs. The radio lookup allows tracks whose audio asset is missing. Playback resolves audio through its usual local asset path. The service checks refills on its playback loop and observes the analysis setting for the lifetime of the service. [Room sync store](../../androidApp/src/main/kotlin/me/misa198/airmedy/sync/SyncDatabase.kt) · [Playback service](../../androidApp/src/main/kotlin/me/misa198/airmedy/player/PlaybackService.kt)

## iOS

The SQLite lookup requires a matching local audio file and four finite numeric values. It accepts a numeric string such as `"0.6"` for danceability and rejects a Boolean such as `true` for energy. The actor reloads eligible tracks at startup and on library changes, then checks refills before publishing the queue. If the seed loses eligibility or the analysis query fails on reload, the actor ends radio. [Library playback store](../../iosApp/iosApp/Playback/LibraryPlayback.swift) · [Playback service](../../iosApp/iosApp/Playback/PlaybackService.swift) · [Eligibility tests](../../iosApp/iosAppTests/LibraryPlaybackTests.swift)

## Persistence and lifecycle

The active seed and refill bookkeeping live in the playback service. Ordinary session persistence saves the generated queue and position in Android DataStore or iOS UserDefaults. Restoring a saved radio queue opens it paused with radio inactive. Playing a regular selection, clearing the queue, or manually adding, removing, or reordering tracks ends the station. [Playback session lifecycle](../playback/README.md#persistence-and-lifecycle)

Both services end radio when an activated replacement snapshot disables analysis. If the tracks are still available, the generated queue continues as an ordinary queue. If the new scope removes tracks, the usual playback reconciliation applies. [Snapshot activation](../library-sync/README.md) · [Android playback service](../../androidApp/src/main/kotlin/me/misa198/airmedy/player/PlaybackService.kt) · [iOS playback service](../../iosApp/iosApp/Playback/PlaybackService.swift)

## Desktop interop

The Mac supplies analysis keyed by track ID and the `library_analysis_enabled` flag in the snapshot. An absent flag defaults to disabled. For example, after the Mac turns analysis off, mobile uses the previous value until the next snapshot is activated. Mobile builds its radio queue locally from the active snapshot. [Desktop snapshot contract](../../../catalog/mobile-sync/README.md#scope-and-snapshot-identity) · [Shared manifest](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/sync/LibrarySync.kt)

## Invariants

- Use the active snapshot and library track IDs for eligibility and selection.
- Keep the original seed for every refill and exclude all IDs already in the active queue.
- Let the playback service own radio activity independently of the views and saved queue.

## Verification

Run the focused suites from the repository root when changing selection or the iOS playback integration. Use an available simulator UDID for the iOS command. [Mobile build setup](../build-and-release/README.md)

```sh
rtk proxy ./mobile/gradlew -p mobile :sharedLogic:testAndroidHostTest \
  --tests 'me.misa198.airmedy.mood.MoodRadioTest'
rtk proxy xcodebuild test -project mobile/iosApp/iosApp.xcodeproj -scheme Airmedy \
  -destination 'id=<simulator-udid>' \
  -only-testing:iosAppTests/LibraryPlaybackTests/testMoodRadioUsesOnlyCompleteDownloadedAnalysisFromEnabledSnapshot \
  -only-testing:iosAppTests/LibraryPlaybackTests/testMoodRadioPreservesCurrentTrackRefillsAndEndsWhenAnalysisIsDisabled
```

- The shared suite checks missing metrics, queue exclusion, and the 80-candidate cap. The iOS tests use a temporary mirror and a generated WAV to check eligibility, paused playback, refill, and disabling analysis. [MoodRadioTest](../../sharedLogic/src/commonTest/kotlin/me/misa198/airmedy/mood/MoodRadioTest.kt) · [LibraryPlaybackTests](../../iosApp/iosAppTests/LibraryPlaybackTests.swift)
- For changes to menus or sync activation, check the eligible and ineligible menu states and the Queue indicator on each affected client. Activate a snapshot with analysis disabled while radio is active and confirm that the indicator clears while available tracks stay queued.
