# Library

Home and Library let listeners browse their synced music, search its metadata, and start playback from the current selection. Android and iOS own their browse state and read from their local active library mirror. [Library sync](../library-sync/README.md) owns snapshot activation, and [Playlists](../playlists/README.md) owns offline membership edits.

## Platform status

| Surface | Shared | Android | iOS |
| --- | --- | --- | --- |
| Home and Recently Added | Synced track identity | Compose sections and Library grid | SwiftUI sections and Library grid |
| Browse, sort, and alphabetical index | Synced metadata | ViewModels and lazy lists | SwiftUI projections and lazy lists |
| Library Search | Synced metadata and projected playlists | Room candidate lookup and Kotlin ranking | Swift ranking over local projections |
| Detail actions | Playback queue and playlist mutation contracts | Compose menus and sheets | Native menus, previews, and sheets |

## Ownership and data flow

```mermaid
flowchart LR
    Mirror["Active library mirror"] --> Browse["Android Library ViewModels / iOS SyncModel and Library views"]
    History["Local listening history"] --> Browse
    Playlists["Effective playlist membership"] --> Browse
    Browse --> UI["Home, Library, Search, and details"]
    UI -->|"Ordered track IDs and selection"| Playback["App playback model"]
    UI -->|"Favorites and membership edits"| Edits["Playlist reconciliation"]
```

| Owner | Responsibility |
| --- | --- |
| Shared | [LibrarySync](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/sync/LibrarySync.kt) defines snapshot inputs. The platform hosts implement browse filtering, sorting, and ranking. |
| Android | [AndroidLibrarySyncStore](../../androidApp/src/main/kotlin/me/misa198/airmedy/sync/SyncDatabase.kt) exposes local projections. [LibraryTracksViewModel](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/screens/LibraryTracksViewModel.kt) and the other Library ViewModels prepare results for Compose. |
| iOS | [IOSLibrarySyncStore](../../iosApp/iosApp/Sync/Library/LibrarySyncStore.swift) reads the active SQLite snapshot. [SyncModel](../../iosApp/iosApp/Sync/SyncModel.swift) exposes it and publishes revisions that drive SwiftUI reloads. |

## Shared contract

The active snapshot supplies stable library IDs and metadata. Browse hands playback a collection of track IDs and a starting selection. For example, tapping `t2` in a filtered list of `[t1, t2, t3]` selects `t2` in that collection. Playback resolves those IDs against cached audio. [Library sync](../library-sync/README.md) · [Shared playback queue](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/player/PlaybackQueue.kt)

## Behavior

### Home and Recently Added

Home shows up to 28 tracks per section. **Keep listening** uses the latest listening session end per track, newest first. **Most played** includes positive play counts, highest first. **You seem to have forgotten** sorts by fewest plays, then oldest metadata update. Sort title and track ID break remaining ties. A newly synced track with zero plays and no sessions can appear in You seem to have forgotten while the other two sections are hidden. A section with one track uses one row, and larger sections use two horizontally scrolling rows. Tapping a card starts playback from that track in its section. [Android Home](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/components/HomeContent.kt) · [iOS Home](../../iosApp/iosApp/Features/Home/HomeView.swift)

Library links to Search, Artists, Albums, Tracks, Genres, Composers, and Playlists. Below the links, Recently Added shows up to 50 active tracks, newest by creation date first. It is hidden when empty. Tapping a card starts playback from that track in the grid's order. A missing cover uses the music-note fallback. [Android Library](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/screens/LibraryContent.kt) · [iOS Library](../../iosApp/iosApp/Features/Library/LibraryView.swift)

### Browse and sort

Tracks and Albums open with playback controls above the results. Pull down to reveal the inline filter. It matches displayed title and artist without regard to case or diacritics. Artist, Genre, and Composer lists filter by displayed name. For example, `di giua` finds `Đi Giữa Trời`. The alphabetical index follows the filtered rows and uses the current alphabetical sort key. Tracks and Albums show it for Name and Artist. Artists, Genres, and Composers show it for Name. An album grid index jump targets the row containing the first matching album. [Android virtual list](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/components/LibraryVirtualList.kt) · [iOS browse controls](../../iosApp/iosApp/Features/Library/LibraryBrowseView.swift) · [iOS entity lists](../../iosApp/iosApp/Features/Library/LibraryEntitiesView.swift)

| List | Sort options in both directions |
| --- | --- |
| Tracks | Name, Artist, Duration, Album, Year, Release Date, Original Date, Play Count, Disc Number, Track Number, Album Artist, Composer, Date Added |
| Albums | Name, Artist, Year, Date Added |
| Artists, Genres, Composers | Name, Date Added |

Track and album Name sorts use the projected sort title, then sort artist and ID. Other track and album sorts break ties with sort title and ID, apart from Android's undated track group described below. Track Album uses the album sort title when supplied. Album Year comes from the album release date, and Album Date Added can fall back to track creation date. Sort field and direction are stored separately for each list. [Android track sort](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/screens/LibraryTracksViewModel.kt) · [Android album sort](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/screens/LibraryAlbumsViewModel.kt) · [iOS track sort](../../iosApp/iosApp/Features/Library/LibraryTracks.swift) · [iOS album sort](../../iosApp/iosApp/Features/Library/LibraryAlbums.swift)

| Track sort | Date source in priority order |
| --- | --- |
| Year | Track release date → track original date → album release date, compared by year |
| Release Date | Track release date → track original date → album release date, compared at stored precision |
| Original Date | Track original date → track release date → album original date → album release date, compared at stored precision |

For a track with an original date of `1998-06`, an album release date of `2001`, and a blank track release date, Year uses `1998` and Release Date uses `1998-06`. Items without an effective date sort first ascending and last descending. Android keeps the undated track group newest-added first in either direction, then uses title and ID. iOS applies the normal title and ID tie-breaks in the selected direction. [Android date projection](../../androidApp/src/main/kotlin/me/misa198/airmedy/sync/SyncDatabase.kt) · [Android track comparator](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/screens/LibraryTracksViewModel.kt) · [iOS date projection](../../iosApp/iosApp/Sync/Library/LibrarySyncStore.swift) · [iOS track comparator](../../iosApp/iosApp/Features/Library/LibraryTracks.swift)

### Search

Library Search shows horizontal sections for Tracks, Albums, Artists, Playlists, and Composers, with tracks arranged three per column. Both platforms debounce nonempty input by 200 ms. A blank query shows a prompt, and a completed query with no matches shows an empty state. Search folds case and diacritics and requires every query token to prefix a word in the item's searchable fields. Exact field matches rank first, then field phrase prefixes, then other token matches. Sort name and ID break ties. Track fields include title, artist, album, and genres. Albums match title and artist, playlists match name and description, and artists and composers match name. For example, `dc elec` can match an AC/DC track tagged Electronic. [Android search model](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/screens/LibrarySearchViewModel.kt) · [iOS ranking](../../iosApp/iosApp/Features/Library/LibrarySearchResults.swift)

Tapping a track plays the ranked track results from that track. Tapping an album, artist, playlist, or composer opens its detail by ID. Returning to Search retains the query. [Android Search](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/screens/LibrarySearchContent.kt) · [iOS Search](../../iosApp/iosApp/Features/Library/LibrarySearchView.swift)

### Detail pages and playback order

| Detail | Track selection and order |
| --- | --- |
| Album | Groups by synced album ID. Rows follow disc number, track number, then snapshot order, with missing numbers last. The hero sums nonnegative durations, displaying `4:43` for 283 seconds or `1:00:00` for 3,600 seconds. |
| Artist, Genre, Composer | Groups by synced entity ID. Albums sort by sort title, sort artist, and ID. Group actions use the entity's tracks in album and disc/track order. An artist with one track on a compilation plays that track from Artist Details. Opening the compilation shows the full album. |
| Playlist | Resolves current membership against available library rows in membership order. A playlist containing `[t2, missing, t1]` shows `[t2, t1]` when only those two tracks exist in the active mirror. Favorites and editing follow the [playlist contract](../playlists/README.md). |

Play and Shuffle use the displayed collection. A track tap starts from the selected row in that collection. On the Albums browse screen the collection follows the visible album order, with each album's tracks in detail order. [Android album details](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/screens/AlbumDetailsViewModel.kt) · [Android artist details](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/screens/ArtistDetailsViewModel.kt) · [Android playlist details](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/screens/PlaylistDetailsViewModel.kt) · [iOS library projections](../../iosApp/iosApp/Sync/Library/LibrarySyncStore.swift)

### Track Info and context actions

Track Info uses local metadata and can show an audio quality badge before the audio file is available. The subtitle prefers the tagged album artist, then the track artist, alongside the album title when present. Populated rows appear in the following order.

1. Artist, Genre, Year, Composer, Disc, Track, Play Count, and Label
2. Release Date, Original Date, Copyright, and ISRC
3. Duration, Format, Bitrate, Sample Rate, Bit Depth, Codec, BPM, and File Size

Release Date and Original Date show the stored track values at their original precision. For example, `1998-06` remains `1998-06`, and a blank Original Date has no row even if the sort can fall back to another date. [Android Track Info](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/components/TrackInfoContent.kt) · [iOS Track Info projection](../../iosApp/iosApp/Sync/Library/LibrarySyncStore.swift)

Track menus provide Play Next, Add to Queue, Track Info, Find Lyrics, a Favorites toggle, and Add to Playlist where the surface supports them. The current track hides both queue actions. A different track already in the queue can still move to Play Next. Go to Album and Go to Artist resolve synced IDs. Multiple linked artists open a submenu. Playlist detail track menus omit Add to Playlist and retain the Favorites toggle. Editable manual playlist details also offer Remove from Playlist. Album menus apply actions to the album's ordered tracks, and Add to Queue appears when at least one can be added. For example, removing track 8 from a manual playlist changes that playlist's membership while the album continues to show track 8. [Android track menu](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/components/TrackContextMenu.kt) · [Android album menu](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/components/AlbumContextMenu.kt) · [iOS track actions](../../iosApp/iosApp/Features/Library/LibraryDetailTrackActions.swift) · [iOS album menu](../../iosApp/iosApp/Features/Library/LibraryAlbumMenu.swift)

## Android

Compose uses keyed lazy rows and grids so a filter or index jump can work without eagerly creating the full list. Long presses and More Options route through the shared Compose action menu, which delegates queue and playlist changes through callbacks. Track Info and Find Lyrics open sheets. Adding a track to Favorites requests confirmation haptic feedback. [Virtual list](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/components/LibraryVirtualList.kt) · [Track context menu](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/components/TrackContextMenu.kt)

## iOS

Library uses the shared pinned tab header at its root. Pushed pages use the system navigation bar, with native menus for sort and layout. Albums defaults to a two-column grid and switching between Grid and List keeps the query and returns to the top. A long press on a track card lifts it and shows a rounded horizontal preview with artwork, title, and artist. The alphabetical index gives a medium impact when a drag changes letters, and adding to Favorites gives a medium impact on supported devices. [Library root](../../iosApp/iosApp/Features/Library/LibraryView.swift) · [Album browse](../../iosApp/iosApp/Features/Library/LibraryAlbumsView.swift) · [Browse and index](../../iosApp/iosApp/Features/Library/LibraryBrowseView.swift) · [Native context menu](../../iosApp/iosApp/Components/LibraryContextMenu.swift) · [Track actions](../../iosApp/iosApp/Features/Library/LibraryDetailTrackActions.swift)

## Persistence and lifecycle

- Android observes Room flows and stores each list's sort and the album layout in [LibraryDisplayPreferences](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/screens/LibraryDisplayPreferences.kt). Search switches candidate streams as the debounced query changes.
- iOS stores sort and album layout using `@AppStorage`. Search reloads projections on library or playlist revisions and checks cancellation before publishing results. Home refreshes on library and listening revisions. [Tracks view](../../iosApp/iosApp/Features/Library/LibraryTracksView.swift) · [Albums view](../../iosApp/iosApp/Features/Library/LibraryAlbumsView.swift) · [Search view](../../iosApp/iosApp/Features/Library/LibrarySearchView.swift) · [Home view](../../iosApp/iosApp/Features/Home/HomeView.swift)
- The active snapshot controls visibility. For example, a replacement plan containing a new album contributes rows after activation. Playlist edits may also update the effective playlist projection while offline. [Library sync lifecycle](../library-sync/README.md#persistence-and-lifecycle) · [Playlist behavior](../playlists/README.md#behavior)

## Desktop interop

The [desktop sync catalog](../../../catalog/mobile-sync/README.md#scope-and-snapshot-identity) owns snapshot scope, identity, and the transfer contract. Browse and Search use the active local mirror. Existing entries stay available offline, and playback resolves the selected IDs against local audio assets.

## Invariants

- Group and navigate by synced IDs. Identically titled albums or identically named artists remain distinct.
- Use the displayed result order for playback and resolve row actions against the current selection. Keep entity playback scoped when an album contains tracks by multiple artists.
- Preserve synced date precision in Track Info and apply date fallbacks only when building sort keys.

## Verification

- Android host coverage includes [track sorting and Home](../../androidApp/src/test/kotlin/me/misa198/airmedy/LibraryTracksViewModelTest.kt), [album browse](../../androidApp/src/test/kotlin/me/misa198/airmedy/LibraryAlbumsViewModelTest.kt), [Search](../../androidApp/src/test/kotlin/me/misa198/airmedy/LibrarySearchViewModelTest.kt), [saved display preferences](../../androidApp/src/test/kotlin/me/misa198/airmedy/ui/screens/LibraryDisplayPreferencesTest.kt), and [Track Info](../../androidApp/src/test/kotlin/me/misa198/airmedy/ui/components/TrackInfoContentTest.kt).
- [iOS LibraryPlaybackTests](../../iosApp/iosAppTests/LibraryPlaybackTests.swift) cover active snapshot filtering, Home ranking, search, alphabetical indexes, entity-scoped playback, album duration, and Track Info without audio.
- For UI changes, use a synced library to check the pull-down filter, index jumps after filtering, opening a detail and returning to Search, the selected track and queue order, and menu previews and feedback on supported hardware.
