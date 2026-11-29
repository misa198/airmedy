# macOS Library

The library catalogs local audio under folders the user authorizes. The
app-scoped `LibraryService` owns scan jobs, scheduling, and progress snapshots.
`SQLiteStore` persists watched folders, settings, tracks and their relationships,
and the search index. Playback and playlists refer to tracks by library ID.
[AppBootstrap](../../Airmedy/App/AppBootstrap.swift) ·
[LibraryService](../../Airmedy/Application/Library/LibraryService.swift) ·
[Database catalog](../database/README.md)

## Open artist, genre, and composer details

Opening details from elsewhere in the app scrolls the left list to the selected
entity once its row is available. If the list search hides that row, the search
is cleared to reveal it. For example, Go to Artist from a track brings its
artist into view. Selecting another row in the left list opens its details at
the current scroll position. [EntityExplorerView](../../Airmedy/Presentation/Library/EntityExplorerView.swift)

## Sort tracks by date

The track table uses the track release date, track original date, and album
release date in that order for Release Date and Year. Year compares only the
year. Original Date uses the track original date, track release date, album
original date, and album release date in that order. For example, a track with
only an album release date of `2000-05` sorts by `2000` under Year and by
`2000-05` under Release Date. Tracks without a usable date appear first when
ascending and last when descending. Inside that group, tracks sort by newest
addition first, then title and track ID. Equal known dates retain the input
order. [TrackTableOptions](../../Airmedy/Presentation/Playback/TrackTableOptions.swift)

## Return to Tracks or Albums

The main window remembers the first visible item and its vertical offset in
Tracks and in each Albums layout. Returning from another screen restores that
item after the rows load, even if its order changed. If the item is gone,
the browser uses its previous index, limited to the last available item. For
example, if the album at position 40 was removed and only 30 remain, the
browser scrolls to the end. An empty result leaves the saved position
available for the next nonempty result.
[ContentView](../../Airmedy/Presentation/Layout/ContentView.swift) ·
[LibraryScrollPosition](../../Airmedy/Presentation/Shared/LibraryScrollPosition.swift)

## Add a folder and import its tracks

In Library settings, Add Folder opens the macOS folder picker. The file adapter
standardizes the selected path, resolves symlinks, and creates a security-scoped
bookmark. The store rejects a duplicate root or a folder already covered by a
registered ancestor. Adding a parent replaces its registered child folders in
the same transaction and keeps their tracks. Registration commits before the
scan starts, so cancelling the scan leaves the folder registered for a later
Sync Library run.
[LibrarySettingsView](../../Airmedy/Presentation/Settings/LibrarySettingsView.swift) ·
[NativeLibraryFiles](../../Airmedy/Infrastructure/Library/NativeLibraryFiles.swift) ·
[SQLiteStore](../../Airmedy/Infrastructure/SQLite/SQLiteStore.swift)

```mermaid
sequenceDiagram
    autonumber
    actor User
    participant Settings as Library settings
    participant Library as LibraryService
    participant Files as NativeLibraryFiles
    participant Store as SQLiteStore
    participant Tags as TagLibMetadataExtractor
    participant Analysis as AnalysisService
    User->>Settings: Confirm folder in the macOS picker
    Settings->>Library: addFolder(url) via LibrarySettingsModel
    Library->>Files: Canonicalize the URL and create a bookmark
    Files-->>Library: Canonical path and bookmark
    Library->>Store: Commit watched folder
    Library-->>Settings: Publish registered folder in snapshot
    Note over Library,Files: The service starts its scan job
    Library->>Files: Resolve bookmark and scan within its access scope
    Files-->>Library: Discovered paths, sizes and modification times
    Library->>Store: Read existing tracks under root
    Store-->>Library: Stored paths and file stamps
    loop Each file that needs extraction
        Library->>Tags: Read tags and embedded artwork
        Tags-->>Library: Metadata
        Library->>Library: Cache artwork and normalize metadata
        Library->>Store: Commit track, relationships and search index
    end
    Library->>Store: Reconcile against all discovered paths
    Note over Library,Store: Refresh the folder snapshot, then clean artwork after the scan
    Library->>Analysis: Notify libraryChanged()
    Library->>Store: Read final library state
    Library-->>Settings: Publish completed snapshot
```

The scan recursively collects regular files with supported audio extensions and
skips symlinks and dot-prefixed file names. Tag extraction uses bounded workers
while the service persists imports one at a time. `LibraryPolicy` builds album
and entity identities and splits the raw artist, album artist, genre, and
composer tags using the configured delimiters. Each track commit includes its
relationships and search documents. Snapshot subscribers receive the current
state on subscription and later updates for progress and completion.
[NativeLibraryFiles](../../Airmedy/Infrastructure/Library/NativeLibraryFiles.swift) ·
[TagLibMetadataExtractor](../../Airmedy/Infrastructure/Library/TagLibMetadataExtractor.swift) ·
[LibraryPolicy](../../Airmedy/Domain/Library/Library.swift) ·
[SQLiteStore](../../Airmedy/Infrastructure/SQLite/SQLiteStore.swift) ·
[LibrarySettingsModel](../../Airmedy/Presentation/Library/LibrarySettingsModel.swift)

## Rescan identity and missing files

- **Path identifies the track.** The native ID is derived from the absolute file
  path. SQLite upserts by unique path and preserves the existing ID and favorite
  flag. A rename or move changes the path, so a successful scan can import the
  new path under a new ID and remove the old one.
  [LibraryPolicy](../../Airmedy/Domain/Library/Library.swift) ·
  [MD5LibraryIdentity](../../Airmedy/Infrastructure/Library/LibraryIdentity.swift) ·
  [SQLiteStore](../../Airmedy/Infrastructure/SQLite/SQLiteStore.swift)
- **The file stamp controls extraction.** An existing path with the same size
  and whole-second modification time skips extraction unless the stored metadata
  version requires a backfill. A full sync with no reported issues records the
  current metadata version. A delimiter change marks the populated library as
  pending resync. Full sync rebuilds relationships from stored raw tags and
  records the applied signature after that pass succeeds.
  [LibraryService](../../Airmedy/Application/Library/LibraryService.swift) ·
  [LibrarySettings](../../Airmedy/Domain/Library/Library.swift)
- **Reconciliation requires a completed traversal.** An unavailable bookmark
  or traversal error preserves that folder's tracks. A file whose tag read or
  import fails still counts as present when its path was discovered. The scan
  records the issue and continues. A scan with reported issues can finish with
  phase `complete`. Committed deletions notify `PlaybackService` so it can
  reconcile the active and saved queue. Explicit folder removal also deletes
  catalog rows under the root and leaves the source files on disk.
  [LibraryService](../../Airmedy/Application/Library/LibraryService.swift) ·
  [SQLiteStore](../../Airmedy/Infrastructure/SQLite/SQLiteStore.swift) ·
  [AppBootstrap](../../Airmedy/App/AppBootstrap.swift) ·
  [PlaybackService](../../Airmedy/Application/Playback/PlaybackService.swift)

For example, a rescan discovers a changed `/One/one.mp3`, but reading its
tags fails. The previous row and file stamp remain, the scan records one issue,
and another discovered file can still be imported.
[LibraryServiceTests](../../AirmedyTests/LibraryServiceTests.swift)

## Scan lifetime and cancellation

Manual and scheduled full syncs share the same job. Sync requests received while
the library is busy are skipped. The initial scheduler waits five seconds and
checks for an empty search index before applying the sync schedule. Manual mode
skips scheduled scans, launch mode runs once, and interval modes wait between
runs. Cancel requests cancellation of the active job. Cancellation preserves
earlier commits and refreshes the snapshot from storage. On Quit, the service
cancels and awaits its owned work before bootstrap closes SQLite.
[LibraryService](../../Airmedy/Application/Library/LibraryService.swift) ·
[LibrarySettings](../../Airmedy/Domain/Library/Library.swift) ·
[AppBootstrap](../../Airmedy/App/AppBootstrap.swift)

## Verification

- `LibraryServiceTests` uses temporary SQLite storage with controlled file,
  tag, and clock adapters to exercise unchanged and changed files, delimiter
  resplitting, inaccessible folders, cancellation, and scheduling. It also
  covers queue reconciliation after committed deletions.
  [LibraryServiceTests](../../AirmedyTests/LibraryServiceTests.swift)
- `NativeLibraryImportTests` uses native folder access, TagLib, and a temporary
  SQLite database. Its FLAC fixture covers symlink and hidden-file filtering,
  denied traversal, bookmark reuse after reopen, and removal on rescan.
  [NativeLibraryImportTests](../../AirmedyTests/LibraryServiceTests.swift) ·
  [Verification guide](../../.agents/skills/airmedy-verify/references/VERIFICATION.md#match-checks-to-the-change)
