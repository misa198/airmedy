# Insight

Insight shows the active library's size, growth, and audio quality alongside listening history from this device and devices included in a desktop Sync. Android and iOS calculate the reports locally from the library mirror and daily listening aggregates. [Listening](../listening/README.md) · [Library sync](../library-sync/README.md)

## Platform status

| Capability | Shared | Android | iOS |
| --- | --- | --- | --- |
| Library and History | Active mirror and daily listening data contracts | `InsightViewModel` computes from Room flows | `IOSLibrarySyncStore` queries and aggregates SQLite rows |
| Charts | Matching date buckets and metrics | Vico timelines with value markers | Swift Charts with nearest-bucket timeline selection |

## Ownership and data flow

```mermaid
flowchart LR
    A["Active library and playlist projection"] --> B["Platform Insight calculations"]
    C["Daily track and attempt totals"] --> B
    D["Ranges and paired device identities"] --> B
    B --> E["Library and History cards"]
    E -->|Tap ranked track| F["Playback"]
    E -->|Tap ranked artist| G["Artist detail in Insight"]
```

| Component | Responsibility |
| --- | --- |
| Android | `MainActivity` collects `InsightViewModel.uiState` at the Insight root. The model combines active catalog, playlist projection, listening and pairing flows with the selected ranges and source. `InsightContent` renders the result. [Activity](../../androidApp/src/main/kotlin/me/misa198/airmedy/MainActivity.kt) · [ViewModel](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/screens/InsightViewModel.kt) · [Content](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/screens/InsightContent.kt) |
| iOS | `InsightView` owns the selections and starts separate Library and History loads. `SyncModel` supplies pairing identities for History. `IOSLibrarySyncStore` reads the mirror off the main actor. [View](../../iosApp/iosApp/Features/Insight/InsightView.swift) · [SyncModel](../../iosApp/iosApp/Sync/SyncModel.swift) · [Store](../../iosApp/iosApp/Sync/Library/LibraryInsight.swift) |

## Library

Library and History default to seven days. Each section independently offers seven days, 30 days, and all time. Changing Library to all time changes its chart to yearly buckets and leaves History on its selected range. [Android selections](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/screens/InsightViewModel.kt) · [iOS selections](../../iosApp/iosApp/Features/Insight/InsightView.swift)

- **Totals and quality.** Track, album, artist, playlist, and file-size totals cover the active library regardless of range. Count playlists from the visible projection and exclude Favorites. For example, Favorites and one visible manual playlist count as one. Quality buckets are lossy, lossless, hi-res, DSD, and unknown. A 24-bit FLAC counts as hi-res and an M4A without codec metadata counts as unknown. [Android calculation](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/screens/InsightViewModel.kt) · [Android quality rules](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/components/TrackInfoContent.kt) · [iOS fixture](../../iosApp/iosAppTests/InsightTests.swift)
- **Growth.** Count active tracks cumulatively by their creation date in local time. Recent ranges show a point for each day through today and carry in the count from before the first visible day. All time groups additions by year. For example, a track added in December and another on January 10 give `[1, 1, 1, 1, 1, 1, 2]` for the seven days ending January 10. A track with an unreadable creation date still counts in the Library totals. [Android calculation](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/screens/InsightViewModel.kt) · [iOS query and aggregation](../../iosApp/iosApp/Sync/Library/LibraryInsight.swift)

## History

- **Device filter.** All Devices is the default. This Device matches the local pairing identity. The paired desktop is offered when paired, and Other Devices appears when either daily history table contains a source outside those identities. Apply the same source to track and attempt totals. An unavailable Desktop or Other selection resolves to All Devices. For example, a tablet's attempts can make Other Devices available even if it has yet to record listening time. [Android source selection](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/screens/InsightViewModel.kt) · [iOS source query](../../iosApp/iosApp/Sync/Library/LibraryInsight.swift)
- **Time, plays, and streak.** Recent activity shows daily buckets with zeroes for missing dates. All time groups recorded activity by month. Recent ranges compare listening time with the preceding window of the same length when that window has positive listening time. The streak counts consecutive positive listening days back from today, or yesterday when today has no listening, and can extend beyond the selected range. For example, 90 seconds on January 8 and 30 seconds on January 9 give 120 seconds and a two-day streak on January 10. With 60 seconds in the preceding week, the comparison is a 100% increase. [Android calculation tests](../../androidApp/src/test/kotlin/me/misa198/airmedy/ui/screens/InsightViewModelTest.kt) · [iOS history tests](../../iosApp/iosAppTests/InsightTests.swift)
- **Outcomes and average.** The outcome breakdown counts completed, skipped, and stopped attempts. Average Session divides attempt listening seconds by the sum of those outcomes, using whole seconds. For example, 90 attempt seconds across one completion and one skip yield a 45-second average. With zero ended attempts, the average is zero. [Android calculation](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/screens/InsightViewModel.kt) · [iOS outcome query](../../iosApp/iosApp/Sync/Library/LibraryInsight.swift)
- **Rankings and genres.** History totals include daily rows for removed tracks. Rankings and genres require a match in the active library. Rank tracks by qualified plays, then listening time, then title. Rank artists and genres by credited listening time. Each credited artist or genre receives the track's time, so breakdowns can overlap. The genre chart keeps five named genres and combines the remaining positive time into Other. For example, a removed track's 25 seconds still appear in activity, while its track, artist, and genre are absent from the current breakdowns. [Android aggregation](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/screens/InsightViewModel.kt) · [iOS aggregation](../../iosApp/iosApp/Sync/Library/LibraryInsight.swift)
- **Ranked items.** Top Tracks shows five rows initially and expands to the available ranking of up to 50. Tapping rank three starts playback at index two in the full ranking, even while the list is collapsed. Tapping a top artist opens the artist detail in the Insight navigation stack. [Android playback](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/screens/InsightViewModel.kt) · [Android artist callback](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/screens/InsightContent.kt) · [iOS playback](../../iosApp/iosApp/Features/Insight/InsightTopTracks.swift) · [iOS artist destination](../../iosApp/iosApp/Features/Insight/InsightView.swift)

## Persistence and refresh

Insight reads existing daily aggregates and the active library. For example, a day can remain visible in all-time History after its raw sessions expire. New history reconciled from another device becomes visible through the local store after Sync. [Listening persistence and exchange](../listening/README.md#persistence-and-lifecycle)

- **Android.** Room flow changes recompute the state on a background dispatcher while subscribed. For example, a committed listening update can refresh the open History section through its daily stats flow. The Library growth timeline fits the chart width and supports a single data point. [ViewModel](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/screens/InsightViewModel.kt) · [Room store](../../androidApp/src/main/kotlin/me/misa198/airmedy/sync/SyncDatabase.kt) · [Charts](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/screens/InsightCharts.kt)
- **iOS.** The view reloads for range changes, day changes, and the revisions each section depends on. For example, a playlist edit refreshes Library, while a listening write refreshes History. Superseded tasks are cancelled before publishing results. A failed section offers Retry when storage is available. Selecting a timeline point shows the nearest bucket. [Load lifecycle](../../iosApp/iosApp/Features/Insight/InsightView.swift) · [Charts](../../iosApp/iosApp/Features/Insight/InsightCharts.swift)

## Verification

Run the focused suite for the affected platform after [mobile build setup](../build-and-release/README.md).

```sh
rtk proxy ./mobile/gradlew -p mobile :androidApp:testDevDebugUnitTest \
  --tests 'me.misa198.airmedy.ui.screens.InsightViewModelTest'
rtk proxy xcodebuild test -project mobile/iosApp/iosApp.xcodeproj -scheme Airmedy \
  -destination 'id=<simulator-udid>' -only-testing:iosAppTests/InsightTests
```

- Android host tests cover period buckets, source filtering, totals, and rankings. Compose coverage exercises selectors, ranked-track expansion, and single-point charts. [Host tests](../../androidApp/src/test/kotlin/me/misa198/airmedy/ui/screens/InsightViewModelTest.kt) · [Compose tests](../../androidApp/src/androidTest/kotlin/me/misa198/airmedy/InsightContentTest.kt)
- iOS tests use a temporary SQLite mirror to cover date boundaries, active catalog selection, device filtering, unavailable sources, outcomes, and rankings. [SQLite tests](../../iosApp/iosAppTests/InsightTests.swift)
- With a populated test mirror, change the two ranges independently, apply a device filter, select a timeline bucket, open a ranked artist, and play a track from the expanded ranking. Check chart descriptions and selectors with TalkBack or VoiceOver and large text.
