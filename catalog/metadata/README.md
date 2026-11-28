# macOS Metadata

`LibraryService` coordinates read-only tag imports and explicit edits to local
audio files. The metadata editor owns the draft, TagLib reads and writes the
container, and `SQLiteStore` owns the indexed metadata. Only an explicit save
from Edit Metadata writes tags to the source audio file.
[AppBootstrap](../../Airmedy/App/AppBootstrap.swift) ·
[NativeTagLib setup](../../Packages/NativeTagLib/README.md)

## Read tags during library import

Add Folder and Sync Library scan under the watched folder's security-scoped
access. `LibraryService` submits new or changed file stamps to bounded extraction
workers. A metadata-version backfill also rereads unchanged files. The extractor
maps tags and audio properties into `MetadataRead`, retains TagLib's text
property map as `otherMetadata` JSON, and returns embedded lyrics and the first
embedded picture when it fits the size limit. It rechecks size and modification
time before returning so a changed file can be retried on a later scan.
[LibraryService](../../Airmedy/Application/Library/LibraryService.swift) ·
[TagLibMetadataExtractor](../../Airmedy/Infrastructure/Library/TagLibMetadataExtractor.swift) ·
[Library catalog](../library/README.md)

```mermaid
flowchart LR
    A["Authorized scan and file stamp"] --> B["TagLib read"]
    B -->|Metadata| C["Cache picture if present"]
    C --> D["LibraryPolicy builds track and relationships"]
    D --> E["SQLite commits track and search index"]
    B -->|Read failure| F["Report issue and keep discovered path"]
```

`LibraryPolicy` splits the raw artist, album artist, genre, and composer values
using the library delimiters and derives track identity from the absolute path.
SQLite upserts by path and commits the track, relationships, and search index
together. A failed tag read leaves that discovered path eligible for a later
scan and preserves any existing row during missing-file reconciliation. A normal
import writes embedded lyrics to SQLite when the tag is nonempty.
[LibraryPolicy](../../Airmedy/Domain/Library/Library.swift) ·
[SQLiteStore](../../Airmedy/Infrastructure/SQLite/SQLiteStore.swift) ·
[LibraryService](../../Airmedy/Application/Library/LibraryService.swift)

## Explicit metadata editing

Edit Metadata opens from the track context menu in the main window. The editor resolves the track
by library ID, rereads the file under its watched folder's access, and loads the
raw tag values into the draft. Save becomes available after a successful load.
Cancel discards the draft. Save accepts empty or valid partial dates and
nonnegative track and disc numbers, totals, and BPM. The artwork picker stages a
validated JPEG or PNG for replacement. With no replacement selected, the writer
preserves the embedded pictures. Export writes the initially loaded artwork to
the chosen destination.
[TrackContextMenu](../../Airmedy/Presentation/Playback/TrackContextMenu.swift) ·
[MetadataEditModal](../../Airmedy/Presentation/Playback/MetadataEditModal.swift) ·
[MetadataEditModel](../../Airmedy/Presentation/Playback/MetadataEditModel.swift) ·
[MetadataUpdate](../../Airmedy/Domain/Library/MetadataUpdate.swift) ·
[NativeMetadataArtworkFiles](../../Airmedy/Infrastructure/Library/NativeMetadataArtworkFiles.swift)

```mermaid
sequenceDiagram
    autonumber
    actor User
    participant Editor as Metadata editor
    participant Library as LibraryService
    participant Playback as PlaybackService
    participant Tags as TagLibMetadataWriter
    participant Store as SQLiteStore
    User->>Editor: Save metadata
    Editor->>Library: Submit validated draft by track ID
    Library->>Playback: Prepare edit and release affected decoders
    Library->>Tags: Patch and verify a temporary sibling
    alt Source file replaced
        Tags-->>Library: File commit succeeds
        Library->>Tags: Reread committed file
        opt Reread and import preparation succeed
            Library->>Store: Persist rebuilt metadata and search index
            Store-->>Library: Commit or return an error
        end
        Note over Library: After catalog commit, notify change and refresh snapshot
    else Write fails before replacement
        Tags-->>Library: Report write failure
    end
    Library->>Playback: Finish edit and refresh queued metadata
    Library-->>Editor: Complete save or report failed stage
```

- **File commit.** The library's busy state excludes concurrent saves and
  scans. The writer checks that the source is a writable regular file at its
  canonical path, then patches editable tags and removes conflicting aliases on
  a temporary sibling. It rereads the copy to verify editable fields, artwork,
  duration, sample rate, and copyright. Before replacement it checks cancellation
  and verifies the source's size, modification time, and file number against
  their original values. A failed round trip leaves the source intact. The
  container determines write support. The DFF fixture without an ID3 chunk,
  for example, is readable and rejects writes.
  [LibraryService](../../Airmedy/Application/Library/LibraryService.swift) ·
  [TagLibMetadataWriter](../../Airmedy/Infrastructure/Library/TagLibMetadataWriter.swift) ·
  [MetadataEditTests](../../AirmedyTests/MetadataEditTests.swift)
- **Catalog commit.** After replacement, the service rereads the new file, caches
  artwork, and rebuilds the import using library settings. SQLite updates the
  same track row, preserving its ID, creation date, favorite flag, play count,
  and playlist references. The transaction updates relationships, the search
  index, and embedded lyric content, including an explicit clear. A changed
  file stamp invalidates stored analysis. An accepted save is owned by the library
  service, and Quit cancels and awaits its mutation. Once replacement succeeds,
  reconciliation runs to completion or reports an error even during shutdown.
  If refreshing fails after replacement, the file already contains the edit.
  Retry Save to reconcile the catalog.
  [LibraryService](../../Airmedy/Application/Library/LibraryService.swift) ·
  [SQLiteStore](../../Airmedy/Infrastructure/SQLite/SQLiteStore.swift)
- **Playback recovery.** When possible, playback closes the affected live
  decoders or clears the preload before replacement, and holds the edited track
  out of new loads and preloads until the edit finishes. After preparation
  succeeds, the library finishes the playback session even if the write or
  catalog refresh fails. Playback refreshes queued metadata and restores the
  captured transport state and position when the selection and generation still
  match. The position is clamped to the stored duration, and a newer playback
  request takes precedence. A recovery error can be reported after both the
  file and catalog commits.
  [PlaybackService](../../Airmedy/Application/Playback/PlaybackService.swift) ·
  [LibraryService](../../Airmedy/Application/Library/LibraryService.swift)

## Release dates on macOS and Android

The extractor preserves the available precision of a Gregorian date as `YYYY`,
`YYYY-MM`, or `YYYY-MM-DD`. It trims whitespace and strips a recognized time
suffix from a full date during import. Each field takes the first valid value
in tag order. The editor accepts the canonical date strings or an empty value.
[TagLibMetadataExtractor](../../Airmedy/Infrastructure/Library/TagLibMetadataExtractor.swift) ·
[PartialMetadataDate](../../Airmedy/Domain/Library/MetadataUpdate.swift)

| Field | Tag order | Fallback |
| --- | --- | --- |
| Release date | `TDRL`, `RELEASEDATE`, `TDRC`, `DATE`, `TYER`, `YEAR` | Empty string |
| Original date | `TDOR`, `ORIGINALDATE`, `TORY` | Release date |

The extractor copies both dates to the album metadata. The macOS sync document
sends the stored `release_date` and `original_date` strings on the track and its
nested album, and omits a separate `year` field. Android retains both partial
dates in the synced JSON and falls back to the release date when projecting an
album with a blank original date. Displayed Year uses the first four digits of
the release date. For example, release `2024-06` and original `1998` display a
Year of `2024` while retaining both values in the snapshot.
[SQLiteMobileSync](../../Airmedy/Infrastructure/SQLite/SQLiteMobileSync.swift) ·
[Android SyncDatabase](../../mobile/androidApp/src/main/kotlin/me/misa198/airmedy/sync/SyncDatabase.kt) ·
[Android track info](../../mobile/androidApp/src/main/kotlin/me/misa198/airmedy/ui/components/TrackInfoContent.kt) ·
[Mobile README](../../mobile/README.md)

On macOS, Track Info shows Release Date and Original Date above Copyright.
Like the track table, it displays `2024-06` and `1998` at their stored
precision. Track Info omits rows for empty dates.
[TrackInfoDrawer](../../Airmedy/Presentation/Playback/TrackInfoDrawer.swift)

## Verification

- `LibraryMetadataTests` reads native fixtures without changing their bytes and
  covers corrupt files, artwork extraction, and partial-date precedence.
  [LibraryTests](../../AirmedyTests/LibraryTests.swift)
- `MetadataEditTests` uses temporary files and SQLite to cover round trips,
  failed writes, explicit lyric clearing, preserved track data, and retry after
  a catalog commit failure. Playback tests use a fake audio port for restoration
  and newer-selection behavior. A separate test reopens a replaced WAV with the
  native decoder.
  [MetadataEditTests](../../AirmedyTests/MetadataEditTests.swift)
- `MobileSyncTests` checks the exported dates. Android host tests cover album
  fallback and deriving Year from a partial release date. For changes to the
  wire contract, verify a completed sync with a supported Android client.
  [MobileSyncTests](../../AirmedyTests/MobileSyncTests.swift) ·
  [LibraryArtistMapperTest](../../mobile/androidApp/src/test/kotlin/me/misa198/airmedy/sync/LibraryArtistMapperTest.kt) ·
  [TrackInfoContentTest](../../mobile/androidApp/src/test/kotlin/me/misa198/airmedy/ui/components/TrackInfoContentTest.kt) ·
  [Verification guide](../../.agents/skills/airmedy-verify/references/VERIFICATION.md#match-checks-to-the-change)
