# Library sync

Library sync copies the Mac's selected library scope to Android or iOS for offline browsing and playback. The shared `LibrarySyncCoordinator` owns transfer order. Each mobile app owns the session lifetime, local mirror, and refresh of its library and player. [Shared coordinator](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/sync/LibrarySync.kt) · [Desktop pairing and library sync](../../../catalog/mobile-sync/README.md)

## Platform status

| Capability | Shared | Android | iOS |
| --- | --- | --- | --- |
| Pull and activate a library | Signed plan validation, capacity check, asset receipts, and activation order | Room mirror with signed HTTP pulls | SQLite mirror with signed HTTP pulls |
| Continue while the screen is off | Platform owns execution lifetime | `dataSync` foreground service with a partial wake lock | `BGContinuedProcessingTask` for a transfer started in the foreground; otherwise system-limited UIKit background time |
| Report progress | Receipted asset IDs and completion | Sync Settings and service notification | Sync Settings and the system continued-task progress |

## Ownership and data flow

| Owner | Responsibility |
| --- | --- |
| Shared `LibrarySyncCoordinator` and `SyncCompatibility` | Validate the plan and manifest, size and order asset work, sign receipts, and advertise the client's protocol and lyric support. [Transfer coordinator](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/sync/LibrarySync.kt) · [Compatibility](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/sync/SyncCompatibility.kt) |
| Android `MainActivity`, `SyncViewModel`, and `LibrarySyncService` | Receive the Mac's requests on the paired session, hand off the transfer to the foreground service, and expose progress. [Activity](../../androidApp/src/main/kotlin/me/misa198/airmedy/MainActivity.kt) · [Model](../../androidApp/src/main/kotlin/me/misa198/airmedy/SyncViewModel.kt) · [Service](../../androidApp/src/main/kotlin/me/misa198/airmedy/sync/LibrarySyncService.kt) |
| Android `AndroidLibrarySyncPuller` and `AndroidLibrarySyncStore` | Sign HTTP pulls, verify downloaded files, and implement the Room mirror. [HTTP adapter](../../androidApp/src/main/kotlin/me/misa198/airmedy/sync/AndroidLibrarySyncPuller.kt) · [Store](../../androidApp/src/main/kotlin/me/misa198/airmedy/sync/SyncDatabase.kt) |
| iOS `SyncModel` and `SyncSession` | Run reconciliation and transfer tasks, manage the background hold, and expose progress and library revision. [Model](../../iosApp/iosApp/Sync/SyncModel.swift) · [Session](../../iosApp/iosApp/Sync/Session/SyncSession.swift) |
| iOS `IOSLibrarySyncPuller` and `IOSLibrarySyncStore` | Sign HTTP pulls, verify downloaded files, and implement the SQLite mirror. [HTTP adapter](../../iosApp/iosApp/Sync/Library/SyncHTTP.swift) · [Store](../../iosApp/iosApp/Sync/Library/LibrarySyncStore.swift) |

## Shared contract

### Accept a plan and activate the mirror

Sync starts on the Mac while the paired mobile client is online. A reconciliation request comes first, even with no pending playlist edits. Accepted edits can be included in the upcoming snapshot, and listening history is exchanged during reconciliation. These changes can reach storage independently of the new library. The client then waits for the plan. A verified preparation abort, reconciliation failure, session loss, or the 10-minute limit ends the wait. A plan arrival hands the work over to the transfer. [Android entry point](../../androidApp/src/main/kotlin/me/misa198/airmedy/MainActivity.kt) · [iOS entry point](../../iosApp/iosApp/Sync/SyncModel.swift) · [Desktop preparation](../../../catalog/mobile-sync/README.md#from-sync-to-an-active-android-library) · [Listening exchange](../listening/README.md#desktop-interop)

```mermaid
sequenceDiagram
    autonumber
    actor U as Mac user
    participant D as Desktop sync service
    participant S as Mobile sync host
    participant C as LibrarySyncCoordinator
    participant R as Mobile mirror
    U->>D: Sync selected scope
    D->>S: MQTT reconciliation request
    S-->>D: Signed reconciliation result
    D->>S: MQTT signed plan
    S->>C: Handle plan for paired desktop
    C->>C: Verify request identity, freshness, and signature
    C->>D: Signed HTTP manifest pull
    D-->>C: Manifest bytes
    C->>C: Verify digest and manifest identity
    C->>R: Read cached content
    C->>C: Compare missing bytes with available capacity
    alt Insufficient storage
        C->>R: Discard staging for this plan
        C-->>D: Signed storage shortfall receipt
    else Enough storage
        C->>R: Stage manifest and link cached files
        par Up to six pulls, largest content first
            opt Bytes missing locally
                C->>D: Signed HTTP asset pull
                D-->>C: File and digest header
                C->>R: Stage verified file
            end
        and Receipt publisher
            C-->>D: Signed receipt for each staged asset ID
        end
        C->>R: Activate snapshot, then clean up old data
        C-->>D: Signed completion receipt
        C-->>S: Completed
    end
```

The coordinator checks the request version and type, paired desktop and mobile IDs, timestamp, and signature before fetching the manifest. It checks the manifest byte digest against the signed request, then checks the manifest version, plan ID, revision format, and asset entries. A manifest for another plan fails before staging, even if the downloaded bytes match the signed digest. The HTTP adapters verify the asset digest header, bytes, and size before recording the download. [Shared validation](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/sync/LibrarySync.kt) · [Wire authorization and acknowledgements](../../../catalog/mobile-sync/README.md#wire-authorization-and-acknowledgements)

Capacity and reuse are keyed by `(sha256, size)`. For example, two asset IDs sharing the same missing 8 MiB file require 8 MiB and one pull. The completed batch still produces two asset receipts. With exactly 8 MiB available, the transfer can proceed. With less space, the client sends the required and available byte counts before preparing the mirror. Both clients pull up to six distinct contents at once. A free worker takes the next content without waiting for slower pulls, and the largest content starts first. For example, a 60 MiB track does not hold back the artwork pulled alongside it. A separate publisher sends asset receipts in staging order, so a pending MQTT acknowledgement does not pause pulls. A failed pull cancels the remaining work. Receipts already sent for staged assets stand, and the plan is neither activated nor completed. An asset receipt advances progress while the old snapshot can still be active. The completion receipt follows activation and cleanup, including for a plan with zero assets. [Coordinator](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/sync/LibrarySync.kt) · [Capacity and receipt examples](../../sharedLogic/src/commonTest/kotlin/me/misa198/airmedy/sync/LibrarySyncProtocolTest.kt)

### Map snapshot documents

| Document | Mobile behavior and example |
| --- | --- |
| Track and album dates | Preserve `release_date` and `original_date` in the raw documents at their supplied precision (`YYYY`, `YYYY-MM`, or `YYYY-MM-DD`). The wire document carries no `year`. A release date of `2024-03` stays month-precision and supplies the displayed release year `2024`. Date fallback for display or sort leaves the raw document intact. [Desktop date fields](../../../catalog/mobile-sync/README.md#scope-and-snapshot-identity) · [Android mapping](../../androidApp/src/main/kotlin/me/misa198/airmedy/sync/SyncDatabase.kt) · [iOS mapping](../../iosApp/iosApp/Sync/Library/LibrarySyncStore.swift) |
| Lyrics | The document carries `track_id`, `content`, `source`, `format`, and `meta`. Both clients preserve recognized formats and `meta.credit`. Empty or unknown formats stay untagged for detection. Both send `lyrics=extended` in the shared MQTT hello, so a compatible Mac can send a selected YRC lyric as `YRC`. The hello also advertises the sync protocol range and minimum peer build. [Compatibility](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/sync/SyncCompatibility.kt) · [Android mapping](../../androidApp/src/main/kotlin/me/misa198/airmedy/sync/SyncDatabase.kt) · [iOS mapping](../../iosApp/iosApp/Lyrics/TrackLyricsService.swift) |
| Analysis | `library_analysis_enabled` in the active snapshot gates Mood Radio. If the Mac disables analysis, activating its next snapshot with the flag set to `false` ends Mood Radio on mobile. An absent flag defaults to `false`. [Shared manifest](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/sync/LibrarySync.kt) · [Android playback](../../androidApp/src/main/kotlin/me/misa198/airmedy/player/PlaybackService.kt) · [iOS playback](../../iosApp/iosApp/Playback/PlaybackService.swift) |

## Behavior

Home and Library read the active mirror. For example, if the next scope contains only one album, the previous library remains browsable during the download. After activation, the library shows the new selection. If the current playback track falls outside the new scope, the client stops playback and clears the queue. If it survives, other removed tracks leave the queue and the preload refreshes. A failed completion receipt can leave the new snapshot active locally while the Mac still shows an unfinished plan. [Android store](../../androidApp/src/main/kotlin/me/misa198/airmedy/sync/SyncDatabase.kt) · [Android completion handling](../../androidApp/src/main/kotlin/me/misa198/airmedy/sync/LibrarySyncService.kt) · [iOS app refresh](../../iosApp/iosApp/iOSApp.swift) · [iOS queue handling](../../iosApp/iosApp/Playback/PlaybackService.swift)

## Android

Reconciliation starts the `dataSync` foreground service while the app is visible. A partial wake lock keeps the CPU and MQTT session active during the wait for up to 10 minutes. A transfer also holds a high-performance Wi-Fi lock, so Wi-Fi power save does not throttle pulls with the screen off. Both locks are released when the service work ends. The waiting service can take the plan without another Android foreground-service start. If Android refuses the waiting service start, keep the app visible with the screen on while the Mac prepares. [Service entry and waiting](../../androidApp/src/main/kotlin/me/misa198/airmedy/sync/LibrarySyncService.kt)

The service borrows the app's MQTT session during transfer and releases it back to the app afterward. A session created by the service is disconnected at the end. The notification shows waiting and download progress. Service shutdown or an OS timeout cancels active work. Losing Local Network permission stops sync while preserving pairing and the active offline library. Room observers refresh Library and Home when the active data changes. The playback service observes the same mirror, so activation or Unpair reconciles the queue and Now Playing even when the app is in the background. [Foreground service](../../androidApp/src/main/kotlin/me/misa198/airmedy/sync/LibrarySyncService.kt) · [Permission handling](../../androidApp/src/main/kotlin/me/misa198/airmedy/MainActivity.kt) · [Room observers](../../androidApp/src/main/kotlin/me/misa198/airmedy/sync/SyncDatabase.kt)

## iOS

`SyncModel` runs the transfer on the app-owned session. Reconciliation, a pending plan, and a running transfer hold the session past its normal idle disconnect. The app requests UIKit background execution time for that work, subject to iOS suspension and expiration. The 10-minute plan timer bounds the client's wait when it can run. When a new plan arrives, the model cancels its previous transfer task. Sync Settings shows progress and the last successful sync, and disables Unpair during transfer. [Model lifecycle](../../iosApp/iosApp/Sync/SyncModel.swift) · [Sync Settings](../../iosApp/iosApp/Features/Settings/SyncSettingsView.swift)

A transfer that starts while the app is not in the background also submits a `BGContinuedProcessingTask`, so it keeps running after the screen locks or the user switches apps. Each transfer uses a unique identifier under the `<bundle ID>.librarysync.*` wildcard in `BGTaskSchedulerPermittedIdentifiers`, with the `processing` background mode. The request uses the `fail` strategy, so iOS runs it immediately or refuses it. A refused request, or a transfer that starts in the background, keeps only UIKit background time. Asset progress updates the system progress UI, and the subtitle and progress description show the whole percentage of assets completed. When the transfer finishes, the task completes with its outcome. If iOS expires the task or the user cancels it from the system UI, the model cancels the transfer, which then fails as stopped in the background. The next plan reuses cached content. Force-quitting the app stops the transfer. A per-transfer token keeps a superseded transfer from ending or updating its successor's task. [Continuation](../../iosApp/iosApp/Sync/LibrarySyncContinuation.swift) · [Info.plist](../../iosApp/iosApp/Info.plist)

The transfer advances `libraryRevision` when it leaves the coordinator. Home and Library reload from the active mirror and the app refreshes playback, lyrics, and Now Playing favorite state. If the current track survives but another queued track was removed, the player filters unavailable entries and refreshes preload. [Home](../../iosApp/iosApp/Features/Home/HomeView.swift) · [Library](../../iosApp/iosApp/Features/Library/LibraryView.swift) · [App refresh](../../iosApp/iosApp/iOSApp.swift) · [Queue reconciliation](../../iosApp/iosApp/Playback/PlaybackService.swift)

## Persistence and lifecycle

| Platform | Mirror and capacity |
| --- | --- |
| Android | Room `library-sync.db` at schema 13, with migrations from 2 through 13 and destructive fallback when no migration path exists. Capacity comes from allocatable bytes on the app files volume. [Schema](../../androidApp/src/main/kotlin/me/misa198/airmedy/sync/SyncDatabase.kt) · [Capacity](../../androidApp/src/main/kotlin/me/misa198/airmedy/sync/LibrarySyncService.kt) |
| iOS | `Application Support/Airmedy/library-sync.sqlite`, migrated transactionally to SQLite `user_version` 6. The `sync_*` tables hold plans, assets, tracks, playlists, and documents. Capacity comes from the app volume's available space for important usage. [Schema and capacity](../../iosApp/iosApp/Sync/Library/LibrarySyncStore.swift) |

Both clients write audio and artwork to `library-sync/assets/<sha256>` within app-owned storage, with no filename extension. Staging is keyed by plan ID. The active-plan switch is transactional and requires all asset paths to be committed. Both stores preserve higher local play counts for tracks that survive the replacement. Cleanup follows the switch and removes stale plan rows, files no longer referenced by the active plan, and provider lyric cache entries for removed tracks. Unpair clears the mobile mirror. [Android persistence](../../androidApp/src/main/kotlin/me/misa198/airmedy/sync/SyncDatabase.kt) · [iOS persistence](../../iosApp/iosApp/Sync/Library/LibrarySyncStore.swift)

If an interruption or failed pull stops the transfer before activation, the previous snapshot stays available. Both HTTP adapters treat a 404 during a pull as a superseded plan. Retrying from the Mac produces a fresh plan. For example, if the first of two files was verified and committed before the interruption, the next plan can reuse that file when its digest, size, and recorded path still match. A missing cache file is downloaded again. After a storage shortfall, free space or select a smaller scope and start a fresh Sync. [Android HTTP adapter](../../androidApp/src/main/kotlin/me/misa198/airmedy/sync/AndroidLibrarySyncPuller.kt) · [iOS HTTP adapter](../../iosApp/iosApp/Sync/Library/SyncHTTP.swift) · [Mac cancellation and retry](../../../catalog/mobile-sync/README.md#cancellation-storage-and-retry)

## Desktop interop

See the desktop catalog for scope selection, MQTT topics and signatures, HTTP authorization, receipt fields, and how Mac progress reaches its terminal state. The connection prerequisites and per-platform session behavior are in the mobile pairing catalog. [Desktop wire contract](../../../catalog/mobile-sync/README.md#wire-authorization-and-acknowledgements) · [Mobile pairing](../pairing/README.md)

## Verification

- Shared tests cover signed requests and abort notices, activation before the final receipt, deduplicated capacity, and exact fit. They also cover largest-first pulls that do not wait for slower ones, pulls that continue while receipts are pending, and a failed pull that stops before activation. [LibrarySyncProtocolTest](../../sharedLogic/src/commonTest/kotlin/me/misa198/airmedy/sync/LibrarySyncProtocolTest.kt) · [SyncCompatibilityTest](../../sharedLogic/src/commonTest/kotlin/me/misa198/airmedy/sync/SyncCompatibilityTest.kt)
- Android host tests cover the waiting service handoff, notification progress, MQTT ownership, storage volume, and cache path reuse. Shared queue tests cover the removed-track rule. [LibrarySyncServiceTest](../../androidApp/src/test/kotlin/me/misa198/airmedy/sync/LibrarySyncServiceTest.kt) · [SyncAssetCacheTest](../../androidApp/src/test/kotlin/me/misa198/airmedy/sync/SyncAssetCacheTest.kt)
- iOS tests cover continued-processing submission, late launch, expiration, and superseded transfers. [LibrarySyncContinuationTests](../../iosApp/iosAppTests/LibrarySyncContinuationTests.swift)
- iOS tests exercise active-snapshot playback and Mood Radio, mirror migration, playlist projection at activation, and lyrics for active tracks. [LibraryPlaybackTests](../../iosApp/iosAppTests/LibraryPlaybackTests.swift) · [LyricsPlaybackTests](../../iosApp/iosAppTests/LyricsPlaybackTests.swift)
- For a runtime sync change, verify with a supported Mac and each affected mobile client on the LAN. Narrow the scope while a track is playing, interrupt a transfer before activation, retry with cached content, and check both local offline playback and the Mac's terminal status. Exercise a storage shortfall and background execution on the affected platform. [Verification guide](../../../.agents/skills/airmedy-verify/references/VERIFICATION.md)
