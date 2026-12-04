# iOS Insight

The Insight tab presents library metrics and listening history using the iOS
library mirror. [InsightView](../../iosApp/iosApp/Features/Insight/InsightView.swift)
owns independent 7-day, 30-day, and all-time selections for Library and History.
[SyncModel](../../iosApp/iosApp/Sync/SyncModel.swift) supplies the paired desktop
and local pairing identities. [IOSLibrarySyncStore](../../iosApp/iosApp/Sync/Library/LibraryInsight.swift)
reads the active catalog and daily listening aggregates off the main actor.

## Library

The totals and quality breakdown cover the active synced catalog. Playlist count
uses the visible playlist projection and excludes Favorites. The range changes
the cumulative growth chart. Recent ranges show daily totals and include all
tracks added before the first visible day. All time groups additions by year.
For example, one track added in December and another added on January 10 show
a count of one through January 9 and two on January 10 in the 7-day chart
ending January 10. A 24-bit FLAC counts as hi-res and an M4A without codec
metadata counts as unknown.

## History

History can include all devices, this device, the paired desktop, or other
synced devices when present. The filter applies to time, plays, streak,
playback outcomes, and rankings. Recent activity uses local day buckets and
compares total listening time to the preceding window of the same length
when that window has listening time. All time groups activity by month.
The streak counts consecutive listening days through today or yesterday.
Average session duration divides the attempt listening time by the combined
number of completed, skipped, and stopped attempts.

For example, 90 seconds on January 8 and 30 seconds on January 9 produce
120 seconds and a two-day streak on January 10 when filtering to this device.
If the preceding week had 60 seconds, the History card shows a 100% increase.
A removed track can still contribute listening time, but rankings and genre
breakdowns use tracks in the active catalog. Top tracks sort by qualified
plays, then listening time. The list shows five initially, expands up to 50,
and tapping a track plays from its position in the current ranking. Top
artists open the artist detail in the Insight navigation stack.

[InsightCharts](../../iosApp/iosApp/Features/Insight/InsightCharts.swift) uses Swift
Charts for growth, activity, and donut breakdowns. A timeline selection shows
the nearest bucket. Playback and sync revisions refresh visible history after
writes or reconciliation. Read failures show a retry action when storage is
available.

## Verification

[InsightTests](../../iosApp/iosAppTests/InsightTests.swift) uses an isolated
SQLite store for date boundaries, active catalog selection, device filtering,
period comparison, outcomes, and rankings. In the iOS Simulator, open Insight
with a populated library, change each range independently, select a chart
bucket, open an artist, and play a track from the expanded ranking. Check chart
labels and filter controls with VoiceOver and large text.
