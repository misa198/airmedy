# Artwork

Airmedy selects artwork keys for library items and playlists, caches the image
bytes and thumbnails on disk, and derives playback colors from the current
cover. SQLite owns the persisted references. `DiskArtworkCache` owns the files,
while playback and library views own their display state.

## Ownership and data flow

[AppBootstrap](../../Airmedy/App/AppBootstrap.swift) places the shared
`artwork/` directory beside the [native database](../database/README.md#location-and-directory-move).
`LibraryService` saves imported pictures and serves image reads.
`PlaylistService` uses the same cache for custom covers. `ArtworkPaletteReader`
reads originals from that directory for playback and custom playlist colors.

```mermaid
flowchart LR
    Tags["TagLibMetadataExtractor"] -->|Embedded bytes| Library["LibraryService"]
    Files["NativeLibraryFiles"] -->|Artist image bytes| Library
    Library -->|Save and read| Cache["DiskArtworkCache"]
    Playlists["PlaylistService"] -->|Import custom cover| Cache
    Library -->|Track, album and artist keys| Store["SQLiteStore"]
    Playlists -->|Custom cover key| Store
    Store -->|Active keys| Cache
    Views["Library cells and PlaybackModel"] -->|Key and size| Library
    Cache -->|Thumbnail bytes| Library
    Library -->|Thumbnail bytes| Views
    Disk["artwork/"] <-->|Originals and variants| Cache
    Disk -->|Original bytes| Palette["ArtworkPaletteReader"]
    Palette -->|ThemeColors| Playback["PlaybackService"]
    Palette -->|Custom cover colors| Playlists
```

## Selecting an artwork key

**Tracks and albums.** During a scan, [TagLibMetadataExtractor](../../Airmedy/Infrastructure/Library/TagLibMetadataExtractor.swift)
reads the first embedded picture. [LibraryService](../../Airmedy/Application/Library/LibraryService.swift)
saves it and passes the same key for the track and album to
[SQLiteStore](../../Airmedy/Infrastructure/SQLite/SQLiteStore.swift). An artwork
save error is reported against the file and metadata import continues.
Cancellation stops the import work. When the incoming track has an empty key
and the album already exists, SQLite copies the album's stored key to the
track during persistence. For example, if the first song has a valid embedded
cover and the next song on that album has none, the next song inherits the
stored key. [Recently Added](../../Airmedy/Infrastructure/SQLite/SQLitePlayback.swift)
also uses the album key at read time when a track's key is empty. See
[Explicit metadata editing](../metadata/README.md#explicit-metadata-editing)
for changing the embedded picture on disk.

**Artists.** [NativeLibraryFiles](../../Airmedy/Infrastructure/Library/NativeLibraryFiles.swift)
looks for `artist.jpg`, `artist.jpeg`, then `artist.png` in a scanned directory,
matching names case-insensitively. SQLite records the local key when the
directory identifies one album artist. If there are no candidates from tracks,
it looks up the normalized directory name. For example, a valid `Artist.PNG`
in a directory with one album artist supplies that artist's local key. A
directory with two album artists leaves the stored references as they were.
Artist [details](../../Airmedy/Infrastructure/SQLite/SQLiteEntityDetails.swift)
and [search](../../Airmedy/Infrastructure/SQLite/SQLiteSearch.swift) select the
first nonempty key in manual, local, online order. When automatic fetching
is enabled in Settings, opening Artist Details can start an artwork lookup
independently of names, albums and tracks.
Visible Artists rows read saved artwork. For example, a slow provider
leaves the person symbol in place while the user opens an album or filters
the list. A successful lookup updates the row thumbnail and header in
place. [Automatic artist artwork](../artist-artwork-plugins/README.md#automatic-lookup)

The [artist artwork editor](../../Airmedy/Presentation/Library/ArtistArtworkEditModal.swift)
opens from the pencil on the Artist Details photo, including its placeholder.
For example, choosing a PNG shows a draft alongside the current photo. Cancel
leaves the original visible. Save registers the draft in the shared cache and
commits its key to the artist's existing manual column. An image chosen from
[online search](../artist-artwork-plugins/README.md#manual-search) uses the same
manual priority. A failed write keeps the previous key and the editor's draft.
After commit, [ArtistArtworkLookup](../../Airmedy/Application/Artwork/ArtistArtworkLookup.swift)
notifies the detail and visible Artists rows by ID so they reload the effective
key. A late automatic lookup leaves the new manual key in place.

**Playlists.** [PlaylistCoverRequest](../../Airmedy/Presentation/Playlists/PlaylistsView.swift)
prefers a custom key. With no custom key, it looks at up to four preview
tracks in order. Four distinct nonempty keys make a mosaic. Otherwise the
first nonempty key supplies the cover, or the card shows its symbol when
there is no key. For example, preview keys `[A, A, B, C]` yield a single cover
from `A`. A custom key whose image cannot be loaded leaves the placeholder
visible. [PlaylistService](../../Airmedy/Application/Playlists/PlaylistService.swift)
registers a new JPEG or PNG cover after the cache saves it and publishes the
change after registration. An invalid replacement leaves the current key
in place. Removing the custom cover clears the reference and restores preview
selection.

## Disk cache and cleanup

[DiskArtworkCache](../../Airmedy/Infrastructure/Library/DiskArtworkCache.swift)
uses the lowercase SHA-256 of the original bytes as the filename stem.
Identical bytes share one key. A valid original key has 64 hex characters and
a `.jpg`, `.png`, or `.webp` extension. The cache validates image type and
dimensions on save and caps image data at 32 MiB.

| File | Example for a 1000 × 800 PNG with hash `H` |
| --- | --- |
| `H.png` | Original bytes |
| `H_sm.jpg` | 64 × approximately 51 px JPEG, used by album rows |
| `H_md.jpg` | 640 × 512 px JPEG, used by artwork cards |

New medium variants have a maximum long edge of 640 px. Variants preserve
aspect ratio and never upscale. Existing variants are reused, including
medium variants saved with the earlier 500 px limit. If the medium variant
is missing, a read rebuilds it from the original and attempts to write it back.
The read still returns the generated JPEG if that write fails. If both the
requested variant and original are missing, the read returns no image.

Library scans and folder removal trigger a sweep using SQLite's active keys
for tracks, albums, artists, playlists, and unexpired mobile playlist cover
staging. For example, removing a custom playlist cover leaves its files
eligible for the next sweep. If a track still uses that same key, the original
and both variants survive. The cache skips a sweep while a playlist cover or
artist image is registering its key. It also skips a sweep when a
registration starts while the sweep awaits its database snapshot. A later
sweep can then use the committed reference.

## Palette and playback fallback

[ArtworkPaletteReader](../../Airmedy/Infrastructure/Library/ArtworkPalette.swift)
samples the cached original off the caller's actor and skips pixels below
50% alpha. The dominant color comes from the largest cluster, the vibrant color
favors colorful clusters with enough coverage, and muted comes from the
strongest remaining cluster or the backdrop. The backdrop averages a separate
24-pixel-long-side sample. For example, the solid red fixture in the palette
tests produces colors close to the input red. A fully transparent cover
produces the extractor's fixed fallback palette.

[PlaybackService](../../Airmedy/Application/Playback/PlaybackService.swift)
keeps the colors while the current artwork key stays the same. On a new key,
it clears the colors, cancels the old task, and publishes a result only if
the request is still current. If A's extraction completes after B becomes
current, A's colors are discarded. An empty key or unreadable original
leaves the snapshot without artwork colors, so the
[fullscreen background](../../Airmedy/Presentation/Playback/FullscreenPlayerView.swift)
uses its base surface. Its Living setting can add a mesh or blurred
background driven by the decoded cover.

[PlaybackModel](../../Airmedy/Presentation/Playback/PlaybackModel.swift) loads
the medium and small images separately from the palette. For a nonempty new
key, it holds the previous images until the reads finish and then applies
only the current request. The fullscreen cover uses the medium image and
shows a music-note placeholder if the read finds no cover. An empty key
clears both images immediately.

In Settings → Playback → Player, **Fullscreen artwork** offers **Square cover**
and **Vinyl record**. **Square cover** is the default. `AppearanceState` stores
the choice as `square` or `vinyl` in `appearance.fullscreenArtwork`. When there
is no valid mode saved, it migrates the old `appearance.fullscreenVinyl` boolean.
For example, `true` becomes `vinyl`, which takes precedence on later launches.
In **Vinyl record** mode the stylus moves from the outer groove toward
the label as the seek bar advances. At full speed the record completes one turn
every 12 seconds on its own Core Animation layer. Seek previews retarget
only the tonearm, which glides from its visible angle even if a drag reverses. On pause or stop it
returns to rest while the record coasts to a halt. Reduce Motion keeps the
record still and shows the tonearm in its current position without animation.

The fullscreen player and the mini player's normal controls share the
**Blend artwork during crossfade** preference. For example, if track B's
cover arrives while audio is still fading from A to B, the view blends in
B's cover over three seconds. PlaybackModel retains A's cover and the blend's
start time for fullscreen. Opening either the square cover or vinyl record 1.5
seconds into the blend shows both covers halfway through the transition and
finishes in the remaining 1.5 seconds. With the preference off or Reduce Motion on,
the cover swaps immediately. The compact controls and lyrics backgrounds
display the current cover as it becomes available.
[PlaybackArtworkImage](../../Airmedy/Presentation/Playback/PlaybackArtworkImage.swift) ·
[MiniPlayerNormalControl](../../Airmedy/Presentation/MiniPlayer/MiniPlayerNormalControl.swift)

## Reusing an AppKit album cell

[AlbumListCell](../../Airmedy/Presentation/Library/AlbumListCell.swift)
cancels outstanding work on reuse or detachment from its window. It configures
`LibraryCellArtwork`, also used by
[RecentlyAddedGridCell](../../Airmedy/Presentation/Library/RecentlyAddedGridCell.swift),
with the artwork key and thumbnail size. A changed key clears the displayed
image before the loader checks the decoded image cache or fetches from disk.
The loader checks cancellation after reading and decoding, then checks the
key before caching or applying the result. Cells using the same artwork key
can keep the image because the key identifies the bytes.

```mermaid
sequenceDiagram
    participant Table as AppKit table
    participant Cell as AlbumListCell
    participant Loader as LibraryCellArtwork
    participant Library as LibraryService
    Note over Cell,Library: Album A thumbnail read is pending
    Table->>Cell: Reuse cell for album B
    Cell->>Loader: Cancel outstanding load
    Cell->>Loader: Load B's small artwork
    Loader-->>Cell: Clear image and show placeholder
    alt B is in the decoded image cache
        Loader-->>Cell: Show B immediately
        Library-->>Loader: A's read completes
        Note over Loader: A's task is cancelled
    else B needs a disk read
        Loader->>Library: Read B's small variant
        Library-->>Loader: A's read completes
        Note over Loader: A's task is cancelled
        Library-->>Loader: B's read completes
        alt B decodes and the request is still current
            Loader-->>Cell: Show B
        else B is missing or fails to decode
            Note over Cell: Placeholder stays visible
        end
    end
```

## Verification

- [LibraryTests](../../AirmedyTests/LibraryTests.swift) covers embedded picture
  extraction, artist assignment, variant sizes, regeneration, and orphan cleanup.
- [PlaylistTests](../../AirmedyTests/PlaylistTests.swift) covers preview keys,
  cover registration during cleanup, cancellation, and failed replacement.
- [ArtistArtworkLookupTests](../../AirmedyTests/ArtistArtworkLookupTests.swift)
  covers manual image validation, write failure and retry, and priority over
  an automatic lookup that finishes later.
- [ArtworkPaletteTests](../../AirmedyTests/ArtworkPaletteTests.swift) covers
  color extraction, missing or invalid keys, and late playback palette results.
- To check AppKit reuse, scroll between albums with distinct covers and albums
  with missing covers while thumbnails are loading. A reused row should show
  its own cover or placeholder, even when the previous read finishes later.
