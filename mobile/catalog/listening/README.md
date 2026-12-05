# Listening

Android and iOS record listening offline. The shared `ListeningTracker` decides when to emit listening writes, each playback service supplies position and timing, and each mobile store keeps raw history and daily totals. A desktop Sync exchanges that history during reconciliation. [Tracker](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/player/ListeningTracker.kt) · [Sync contract](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/sync/ListeningSync.kt)

## Platform status

| Capability | Shared | Android | iOS |
| --- | --- | --- | --- |
| Listening and outcomes | Session timing, play qualification, attempt lifecycle | Playback service and Room | Playback service actor and SQLite |
| History exchange | Snapshot, signing input, and store port | Android reconciliation transport | Swift reconciliation transport using the shared wire codec |

## Ownership and data flow

```mermaid
flowchart LR
    Playback["Playback service"] -->|Position and clocks| Tracker["ListeningTracker"]
    Tracker -->|Listening writes| Playback
    Playback -->|Record locally| Store[("Mobile history store")]
    Store -->|History and play counts| Views["Home and Insight"]
    Store -->|Snapshot| Reconciliation["Reconciliation transport"]
    Reconciliation -->|Verified merged snapshot| Store
```

| Component | Responsibility |
| --- | --- |
| Shared tracker | Emits session, attempt start, attempt finish, and qualified play writes for a library track ID and the local mobile identity. [ListeningTracker](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/player/ListeningTracker.kt) |
| Android | `PlaybackService` queues writes for a Room writer. `AndroidLibrarySyncStore` records the writes and implements the history exchange store. [PlaybackService](../../androidApp/src/main/kotlin/me/misa198/airmedy/player/PlaybackService.kt) · [Room store](../../androidApp/src/main/kotlin/me/misa198/airmedy/sync/SyncDatabase.kt) |
| iOS | The `PlaybackService` actor writes through `PlaybackLibrary`. The SQLite mirror stores history and implements the exchange store. [PlaybackService](../../iosApp/iosApp/Playback/PlaybackService.swift) · [PlaybackLibrary](../../iosApp/iosApp/Playback/LibraryPlayback.swift) · [Sync store](../../iosApp/iosApp/Sync/Library/LibrarySyncStore.swift) |

## Shared contract

A **playback attempt** opens when a track starts playing and survives pause and resume. A **listening session** records a span of playback. The tracker measures active time with the supplied monotonic clock and uses wall time for timestamps and the 60-second checkpoint. A pause flushes the current session and resume starts another under the same attempt. For example, playing for 12 seconds, pausing for seven, then playing for 11 yields two session rows and one attempt with 23 listened seconds. Ordinary session writes require at least 10 whole listened seconds. Skipping after nine seconds still finishes the attempt. [Tracker](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/player/ListeningTracker.kt) · [Timing tests](../../sharedLogic/src/commonTest/kotlin/me/misa198/airmedy/player/ListeningTrackerTest.kt)

Each attempt can qualify once. The track must be at least 30 seconds long and the reported playback position must reach half its duration or four minutes, whichever comes first. For example, a three-minute track qualifies at 90 seconds, a ten-minute track at four minutes, and a 20-second track never qualifies. Resuming or crossing a session checkpoint carries forward the attempt's qualification. [Qualification rule](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/player/ListeningTracker.kt)

The playback service supplies the outcome. A natural end or an automatic gapless or crossfade handoff records `completed`. A manual Next that ends the attempt records `skipped`, and stopping playback records `stopped`. At crossfade handoff, the incoming track starts a new attempt. Each track receives half the overlap in session time. For example, a four-second overlap followed by eight more seconds on the incoming track creates a two-second outgoing session and credits ten seconds to the incoming session. The overlap adjustment applies to sessions, while attempt time follows the handoff. [Android outcomes](../../androidApp/src/main/kotlin/me/misa198/airmedy/player/PlaybackService.kt) · [iOS outcomes](../../iosApp/iosApp/Playback/PlaybackService.swift) · [Overlap test](../../sharedLogic/src/commonTest/kotlin/me/misa198/airmedy/player/ListeningTrackerTest.kt)

## Persistence and lifecycle

- **Identity.** `sourceDeviceId` is the mobile ID used for pairing. Recording can start offline when that identity is available. If identity initialization fails, playback remains available. [Android initialization](../../androidApp/src/main/kotlin/me/misa198/airmedy/player/PlaybackService.kt) · [iOS wiring](../../iosApp/iosApp/iOSApp.swift) · [iOS startup](../../iosApp/iosApp/Playback/PlaybackService.swift)
- **Local commits.** Each write and its derived counters commit in one transaction. Session and attempt IDs prevent duplicate inserts, and only an open attempt can be finished. Daily track rows are keyed by source, local date, and track ID. Session seconds are split proportionally at local midnight. A 60-second session with 30 seconds on each side adds 30 to each day. Attempt counts, outcomes, and durations belong to the attempt's start date. A qualified play increments the daily play count on the qualification date and the active mirror's count for that track. [Room transactions](../../androidApp/src/main/kotlin/me/misa198/airmedy/sync/SyncDatabase.kt) · [SQLite transactions](../../iosApp/iosApp/Playback/LibraryPlayback.swift)
- **Startup recovery and retention.** The playback service closes attempts left open by a prior process as `stopped`, using the recovery time and the stored elapsed total. For example, an attempt whose start committed just before process termination closes with its original ID and zero listened seconds. Startup also prunes raw sessions and finished attempts older than 180 days by end time. Daily totals have no age cutoff. For example, a 181-day-old session can disappear while its daily seconds still count toward all-time history. Unpairing clears local raw history and daily totals along with the mirror. [Android recovery](../../androidApp/src/main/kotlin/me/misa198/airmedy/player/PlaybackService.kt) · [Android unpair](../../androidApp/src/main/kotlin/me/misa198/airmedy/MainActivity.kt) · [iOS recovery](../../iosApp/iosApp/Playback/LibraryPlayback.swift) · [iOS unpair](../../iosApp/iosApp/Sync/SyncModel.swift)
- **Write failure.** Android uses a bounded queue that logs dropped writes when full and gives the writer up to two seconds to drain on service teardown. iOS records each write through the service actor and logs storage failures. In either case an attempt whose finish was lost can be recovered if its start committed. [Android writer](../../androidApp/src/main/kotlin/me/misa198/airmedy/player/PlaybackService.kt) · [iOS recorder](../../iosApp/iosApp/Playback/PlaybackService.swift)

## Desktop interop

A Mac-initiated Sync exchanges listening after the playlist mutation batch, including an empty batch, and before the library snapshot. Listening is device-wide across library scopes. The request includes recent sessions, finished attempts, and daily totals. Raw rows must start after epoch zero and end at or after their start, within the 180-day window and by the mobile clock's current time. For example, a session timestamped tomorrow stays in local storage and is omitted from the raw upload. [Android transport](../../androidApp/src/main/kotlin/me/misa198/airmedy/sync/AndroidPlaylistReconciliation.kt) · [iOS transport](../../iosApp/iosApp/Sync/Library/SyncHTTP.swift) · [Library sync](../library-sync/README.md)

The mobile snapshot can contain origins previously imported from the Mac. The Mac imports only records whose source matches the authenticated mobile ID and returns a signed union across known devices. If phone A sends a copy of phone B's totals, the Mac ignores those rows for import. The mobile transport checks the response version, reconciliation ID, and paired Mac's signature before merging. A failed check leaves the local history unmerged and fails reconciliation before the library transfer. The Mac can already have committed the upload at that point. [Desktop sync contract](../../../catalog/mobile-sync/README.md#from-sync-to-an-active-android-library) · [Desktop import](../../../Airmedy/Application/MobileSync/MobileLibrarySyncService.swift)

The local merge inserts raw records by ID and takes the maximum of each daily counter per key in one transaction. For example, an incoming play count of five raises a stored count of three to five for that device, date, and track. Replaying the response leaves the count at five, and another device's count has its own key. Raw imports do not increment daily counters because the response carries those totals separately. [Room merge](../../androidApp/src/main/kotlin/me/misa198/airmedy/sync/SyncDatabase.kt) · [SQLite merge](../../iosApp/iosApp/Sync/Library/LibrarySyncStore.swift)

## Verification

Use the focused checks from the repository root for changes to the corresponding behavior. [Mobile build setup](../build-and-release/README.md)

```sh
rtk proxy ./mobile/gradlew -p mobile :sharedLogic:testAndroidHostTest \
  --tests 'me.misa198.airmedy.player.ListeningTrackerTest' \
  --tests 'me.misa198.airmedy.sync.ListeningSyncTest'
rtk proxy ./mobile/gradlew -p mobile :androidApp:testDevDebugUnitTest \
  --tests 'me.misa198.airmedy.sync.ListeningPersistenceTest'
rtk proxy xcodebuild test -project mobile/iosApp/iosApp.xcodeproj -scheme Airmedy \
  -destination 'id=<simulator-udid>' \
  -only-testing:iosAppTests/LibraryPlaybackTests/testListeningWritesAreIdempotentAndAggregated \
  -only-testing:iosAppTests/LibraryPlaybackTests/testRecoveryStopsOpenAttemptsAndDropsOldHistory \
  -only-testing:iosAppTests/LibraryPlaybackTests/testSplitsListeningAcrossMidnight
```

- Shared tests cover session timing, qualification, checkpoints, crossfade accounting, and canonical signing input. [Tracker tests](../../sharedLogic/src/commonTest/kotlin/me/misa198/airmedy/player/ListeningTrackerTest.kt) · [Signing test](../../sharedLogic/src/commonTest/kotlin/me/misa198/airmedy/sync/ListeningSyncTest.kt)
- Android tests cover midnight allocation and writer ordering. iOS tests cover idempotent local writes, recovery, raw upload filtering, and midnight allocation. [Midnight test](../../androidApp/src/test/kotlin/me/misa198/airmedy/sync/ListeningPersistenceTest.kt) · [Writer tests](../../androidApp/src/test/kotlin/me/misa198/airmedy/player/AndroidPlaybackRuntimeTest.kt) · [SQLite tests](../../iosApp/iosAppTests/LibraryPlaybackTests.swift)
- For changes to the exchange, use a paired Mac and a supported mobile client with a test library. Record a qualified play, sync twice, and check that device-filtered totals agree and the second Sync adds no plays. Confirm that recording remains available offline and appears on the next successful Sync.
