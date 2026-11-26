# Analytics

Home → Analytics shows library size, growth and audio quality alongside listening
activity, playback outcomes and rankings. `HomeAnalyticsView` owns the filters
and the last successful result for each section. The app-scoped
`AnalyticsService` supplies the current time and calls `AnalyticsRepository`.
`SQLiteStore` owns the queries and durable listening history.
[HomeView](../../Airmedy/Presentation/Library/HomeView.swift) ·
[HomeAnalyticsView](../../Airmedy/Presentation/Library/HomeAnalyticsView.swift) ·
[AppBootstrap](../../Airmedy/App/AppBootstrap.swift) ·
[AnalyticsService](../../Airmedy/Application/Analytics/AnalyticsService.swift) ·
[AnalyticsRepository](../../Airmedy/Domain/Listening/Analytics.swift)

## Data sources and ownership

```mermaid
flowchart LR
    P["PlaybackService"] --> R["ListeningRecorder"]
    R -->|Sessions and attempts| S["SQLiteStore"]
    M["Mobile listening reconciliation"] -->|Device aggregates| S
    S --> D[("Library catalog and daily listening aggregates")]
    H["HomeAnalyticsView"] -->|Range and listening source| A["AnalyticsService"]
    A -->|AnalyticsRepository| S
    S -->|Insights| A
    A -->|Section result| H
```

Desktop playback commits raw records and their daily totals in the same
transaction. A 60-second qualified session spanning 30 seconds on each side
of midnight adds 30 seconds on each local date and one play on the end date.
An attempt that starts before midnight and finishes afterward contributes its
outcome and elapsed listening time to the start date. Retrying the same raw
record ID leaves the totals unchanged. Startup closes abandoned attempts as
stopped with zero seconds and prunes raw history older than 180 days while
keeping daily totals.
[Player listening history](../player/README.md#listening-history) ·
[SQLiteListening](../../Airmedy/Infrastructure/SQLite/SQLiteListening.swift) ·
[ListeningRecorder](../../Airmedy/Application/Listening/ListeningRecorder.swift)

Daily track rows are keyed by source device, local date and stable track ID.
Daily attempt rows are keyed by source device and local date. Deleting a
track cascades to its raw history and daily track rows. Daily attempt
totals survive because they are device-level records. For example, deleting
the only track listened to on a day removes that day's track seconds and plays
while its finalized outcome can still appear in Home.
[Listening history schema](../../Airmedy/Infrastructure/SQLite/Migrations/SQLiteMigration+V005ListeningHistory.swift) ·
[SQLiteAnalytics](../../Airmedy/Infrastructure/SQLite/SQLiteAnalytics.swift)

**All devices** sums all stored sources. **This device** resolves to the
Mac's pairing identity, with `desktop` as the fallback. Saving the identity
moves earlier desktop history to that ID in the same transaction. A mobile
selection filters by its exact trusted device ID. Mobile reconciliation
merges daily counters by taking the maximum of the stored and incoming values
for each key, so re-importing a phone's 130-second daily track total still
yields 130 seconds. Track rows require the track to exist locally. If a trusted
device disappears from the menu while selected, Home falls back to All devices.
[SQLiteMobileSync](../../Airmedy/Infrastructure/SQLite/SQLiteMobileSync.swift) ·
[Mobile sync](../mobile-sync/README.md) ·
[HomeAnalyticsView](../../Airmedy/Presentation/Library/HomeAnalyticsView.swift)

## From a listening filter to Home

Each section starts at 7D and owns its range independently. Listening also
starts at All devices. 7D and 30D count local Gregorian calendar dates
through today inclusive. For a request on March 12, 2025, 7D runs from
March 6 through March 12, and the comparison period is February 27 through
March 5. All removes the date filter from the period totals and groups
listening activity by the stored local month.
[HomeAnalyticsView](../../Airmedy/Presentation/Library/HomeAnalyticsView.swift) ·
[SQLiteAnalytics](../../Airmedy/Infrastructure/SQLite/SQLiteAnalytics.swift)

```mermaid
sequenceDiagram
    actor User
    participant Home as HomeAnalyticsView
    participant Service as AnalyticsService
    participant Store as SQLiteStore
    autonumber
    User->>Home: Select This device in Listening
    Home->>Service: Request listening insights for 7D and desktop
    Service->>Store: Query with range, source and current time
    Store->>Store: Resolve desktop ID and aggregate daily rows
    alt Current request succeeds
        Store-->>Service: ListeningInsights
        Service-->>Home: Result for 7D and desktop
        Home-->>User: Update listening cards and rankings
    else Current request fails
        Store-->>Service: Read error
        Service-->>Home: Read error
        Home-->>User: Show Retry and keep any previous results
    end
```

Changing a filter or retrying starts a new task for that section. SQLite
supports cancellation during long queries. Home discards cancelled or
superseded results and renders the last successful snapshot with its original
range while a replacement loads. For example, a failed change from 7D to 30D
keeps the 7D charts visible with Retry, and the Library section can still load
independently. With no snapshot, the section shows a loading indicator until
success or failure. A successful query with no listening seconds shows the
empty activity state. Terminal library scan updates refresh both sections.
Playlist changes refresh Library, while pairing status changes refresh
Listening when This device is selected.
[HomeInsightsLoad and refresh observers](../../Airmedy/Presentation/Library/HomeAnalyticsView.swift) ·
[SQLiteConnection](../../Airmedy/Infrastructure/SQLite/SQLiteConnection.swift)

## Worked listening history

The fixture below uses the repository's analytics test data for March 12,
2025. The first table contains daily track aggregates built from listening
sessions. The second contains daily attempt aggregates keyed by the local
date on which the attempts started.
[HomeAnalyticsTests](../../AirmedyTests/HomeAnalyticsTests.swift)

| Local date | Source | Track | Listened seconds | Qualified plays |
| --- | --- | --- | ---: | ---: |
| Feb 25 | Phone | A | 70 | 1 |
| Mar 5 | Mac | A | 220 | 1 |
| Mar 10 | Mac | B | 80 | 1 |
| Mar 11 | Mac | B | 240 | 1 |
| Mar 12 | Mac | A | 120 | 3 |
| Mar 12 | Phone | C | 130 | 3 |

| Start date | Source | Attempts | Completed | Skipped | Stopped | Finalized attempt seconds |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| Mar 12 | Mac | 6 | 1 | 1 | 1 | 240 |
| Mar 12 | Phone | 1 | 1 | 0 | 0 | 90 |

| Home metric on 7D / This device | Calculation for March 6–12 |
| --- | --- |
| Total time and plays | 440 seconds and 5 qualified plays from the three Mac daily track rows in range. |
| Activity | Daily seconds are 0, 0, 0, 0, 80, 240 and 120. Missing days in 7D and 30D contribute zero. |
| Change | The preceding 7D has 220 Mac seconds, so `(440 − 220) / 220` gives +100%. All and a zero-second comparison period omit the change. Home displays it alongside a positive current total. |
| Streak | 3 days through March 12. The streak checks all positive dates for the selected source through today. On March 13 it still starts from yesterday. On March 14 it falls to zero. |
| Playback outcomes | 1 completed, 1 skipped and 1 stopped, using the Mac's daily attempt row. |
| Average Session | 80 seconds per finalized playback attempt, from `240 / 3` with whole-second division. With no finalized attempts Home shows a dash. |
| Top Tracks | A (3 plays, 120 seconds) precedes B (2 plays, 320 seconds). Tracks sort by plays, then seconds, then title and ID. Both track and artist rankings are capped at 50. |

Switching to 7D / All devices adds the phone's March 12 row, making C first
because its 130 seconds break the tie with A's three plays. The attempt
average becomes `330 / 4`, displayed as 82 seconds. With 30D / Phone
(February 11–March 12), the two phone rows total 200 seconds. With All /
All devices, February contributes 70 seconds and March contributes 790.
[SQLiteAnalytics](../../Airmedy/Infrastructure/SQLite/SQLiteAnalytics.swift) ·
[HomeAnalyticsTests](../../AirmedyTests/HomeAnalyticsTests.swift)

Artist and genre totals join the daily track rows to current track tags.
For example, if A currently has two credited artists and two genres, each
receives the full 120 seconds from A in 7D / This device. A's contribution
to total listening time stays 120 seconds. Artists sort by seconds, then
name and ID. Genre distribution shows the five largest genre totals, with
positive remaining seconds grouped into Other. The ranking fixture exercises
51 artists and tracks and seven genres, with 91 seconds in Other.
[SQLiteAnalytics](../../Airmedy/Infrastructure/SQLite/SQLiteAnalytics.swift) ·
[HomeAnalyticsTests](../../AirmedyTests/HomeAnalyticsTests.swift)

Home starts Top Tracks with five rows. Show More exposes the full returned
ranking. Double-clicking a track starts playback there using the visible
ranking as the playback list. For example, when seven ranked tracks are
expanded, double-clicking track 2 includes tracks 6 and 7 in the queue in
ranking order.
[HomeAnalyticsView](../../Airmedy/Presentation/Library/HomeAnalyticsView.swift) ·
[TrackTable](../../Airmedy/Presentation/Playback/TrackTable.swift) ·
[HomeAnalyticsUITests](../../AirmedyUITests/HomeAnalyticsUITests.swift)

## Library totals and growth

Library totals use the current catalog across all ranges. Bytes sum
`tracks.file_size`, and the track, album, artist and playlist counts use their
respective tables. The playlist count excludes the Favorites system playlist.
Growth counts tracks still present, using their `created_at` timestamps. The
daily chart starts from the count before the range and adds the tracks created
on each local day through today. All groups by local year, fills intervening
years and runs through the current year. Removing a track also removes its
contribution from earlier growth points.
[SQLiteAnalytics](../../Airmedy/Infrastructure/SQLite/SQLiteAnalytics.swift)

In the library fixture, five 100-byte tracks yield 500 bytes and the
Favorites-only library yields zero playlists. On January 10, 2025, the 7D
chart starts January 4 with three tracks, holds that count through January 9
and rises to five on January 10. All gives 1, 1 and 5 tracks for 2023–2025.
Audio quality counts the entire catalog for every range. That fixture gives
one each of lossy (MP3), lossless (16-bit M4A/ALAC), hi-res (24-bit FLAC),
DSD (DFF) and unknown (M4A with no codec). For recognized lossless formats,
bit depth above 16 or sample rate above 48 kHz gives hi-res.
[AnalyticsQuality](../../Airmedy/Domain/Listening/Analytics.swift) ·
[HomeAnalyticsTests](../../AirmedyTests/HomeAnalyticsTests.swift)

## Verification

- `HomeAnalyticsTests` uses temporary SQLite stores to cover both query paths,
  pairing identity adoption and ranking limits. It also covers section
  failures and stale or cancelled loads. [HomeAnalyticsTests](../../AirmedyTests/HomeAnalyticsTests.swift)
- `ListeningTests` covers midnight rollover, duplicate writes, attempt
  recovery and retention of daily totals. [ListeningTests](../../AirmedyTests/ListeningTests.swift)
- `HomeAnalyticsUITests` covers independent range controls, empty states,
  device selection and playback from the expanded ranking using an isolated
  preferences suite. [HomeAnalyticsUITests](../../AirmedyUITests/HomeAnalyticsUITests.swift)
