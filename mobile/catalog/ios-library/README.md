# iOS Library

[LibraryView](../../iosApp/iosApp/Features/Library/LibraryView.swift) shows
Recently Added below the Library navigation links. It uses the active snapshot
from [IOSLibrarySyncStore](../../iosApp/iosApp/Sync/Library/LibrarySyncStore.swift)
and reloads when [SyncModel](../../iosApp/iosApp/Sync/SyncModel.swift) finishes a
transfer or clears the mirror on unpair.

The grid shows up to 50 tracks, newest first. For example, if the active
snapshot contains two tracks, both appear with their title and artist. A
missing or unreadable cover displays a music note on the themed artwork
surface. The section is hidden when the mirror has no active tracks.

[DiscCard](../../iosApp/iosApp/Components/DiscCard.swift) presents the cover in a
square [ArtworkCard](../../iosApp/iosApp/Components/ArtworkCard.swift), shared
with the fullscreen player. The card uses
[LocalArtworkImage](../../iosApp/iosApp/Components/LocalArtworkImage.swift) to
decode the thumbnail off the main actor. The title and subtitle are exposed together to
VoiceOver. Tapping a card plays Recently Added from that track. Touch and hold a
card to open the native track menu with a horizontal preview. The menu lifts
the selected card. The preview shows the cover on the leading side and the
track title and artist alongside it.
See the
[iOS player](../ios-player/README.md).

## Home

The pinned Home header follows local time and uses the same greeting periods
as Android. Morning starts at midnight, afternoon at 12:00, evening at 17:00,
and night at 21:00. For example, the English title changes from “Good evening”
to “Good night” at 21:00.

[HomeView](../../iosApp/iosApp/Features/Home/HomeView.swift) uses the active
library snapshot and listening history to show up to 28 tracks per section.
Keep listening orders tracks by their latest session end, newest first.
Most played includes tracks with a positive play count, highest first.
You seem to have forgotten orders tracks by lowest play count, then oldest
metadata update. Ties use the library's alphabetical sort title and track ID.
For example, a synced track with no plays or sessions can appear in
You seem to have forgotten while the other sections are still empty.

Each nonempty section scrolls horizontally in two rows, with one row for a
single track. Tapping a card plays the section from that track. A long press
opens the Library track menu and linked album or artist details open on the
Home stack. An empty mirror shows a prompt to start Sync on the desktop.
Home reloads after a snapshot change, listening reconciliation, or a local
session or qualified play write.

[LibraryPlaybackTests](../../iosApp/iosAppTests/LibraryPlaybackTests.swift)
cover section order, limits, and active snapshot filtering. Check scrolling,
playback and context menu navigation with a synced library on iOS.

## Search

Library → Search shows active-library results in horizontal sections for Tracks,
Albums, Artists, Playlists, and Composers. Tracks fill three rows per column.
Tapping a track starts playback from that track in the ranked track results.
Track and album menus reuse the existing Library actions. Tapping another result
opens its Library detail, and returning preserves the query.

[LibrarySearchView](../../iosApp/iosApp/Features/Library/LibrarySearchView.swift)
debounces nonempty input by 200 ms. It reloads the source projections after a
library or playlist revision and cancels outdated queries. Blank input shows a
prompt. A completed search without matches shows an empty state.
[LibrarySearchResults](../../iosApp/iosApp/Features/Library/LibrarySearchResults.swift)
folds case and diacritics, requires every word prefix, and sorts exact field
matches before phrase prefixes and other matches. Ties sort by name and ID.
For example, `dc elec` can match an AC/DC track tagged Electronic. Track matches
include titles, artists, album names, and genres. Album matches include titles
and artists, and playlist matches include names and descriptions.

[LibraryPlaybackTests](../../iosApp/iosAppTests/LibraryPlaybackTests.swift)
covers ranking, metadata matching across sections, and exclusion of staged
tracks. Check horizontal scrolling, returning from a detail, and playback and
menu actions with a synced library on iOS Simulator or a device.

## Artists, Composers, and Genres

[LibraryEntitiesView](../../iosApp/iosApp/Features/Library/LibraryEntitiesView.swift)
shares the list, pull-down search, sort menu, and trailing alphabetical index
across the three Library destinations. Each destination saves its own Name or
Date Added sort and direction. Search matches displayed names without regard to
case or accents. For example, `diep` finds `Điệp`. Name uses the synced sort
name when available and shows an index for the visible results. Date Added hides
the index.

[IOSLibrarySyncStore](../../iosApp/iosApp/Sync/Library/LibrarySyncStore.swift)
reads entity memberships from the active snapshot and groups them by synced ID.
Two artists with the same name remain separate. Artists show local artwork
or a person icon. Composer and genre rows show their names. Tapping a row
opens its details. Touch and hold a row to open the native context menu.
It offers Play Next, Add to Queue and Add to Playlist. The row and detail
menus use the same album and track order. Add to Queue appears when at least
one of those tracks is outside the queue.

[LibraryEntityDetailView](../../iosApp/iosApp/Features/Library/LibraryEntityDetailView.swift)
shares its header, playback controls and album rows across Artists, Composers
and Genres. Artist details show a circular portrait or person icon. All three
show album and track counts and sort albums by sort title, sort artist and ID.
Tapping an album opens its complete track list. Play, Shuffle, Play Next, Add
to Queue and Add to Playlist use only the entity's tracks on those albums,
in album order and then in disc and track order. For example, on a compilation
with one track by the selected artist, the artist's Play action uses that one
track. Opening the compilation shows every track on it. Details reload when
the active snapshot changes.

The entity playlist picker can create a manual playlist with the selected
tracks or apply the selection to existing manual playlists. The list-row
menus and Artist Details add tracks only. Composer and Genre Details show a
checkmark when a playlist contains the entire group. Tapping a checked row
removes the group. For example, if a genre selects `[t2, t1]` and a playlist
contains `[t3, t2]`, the first tap appends `t1` and the second leaves `[t3]`.

[LibraryPlaybackTests](../../iosApp/iosAppTests/LibraryPlaybackTests.swift)
cover active-snapshot membership, artwork lookup, detail album and track order,
search and index targets. Check row navigation, detail actions, index gestures
and context menus with a synced library on iOS Simulator or a device.

## Tracks

[LibraryTracksView](../../iosApp/iosApp/Features/Library/LibraryTracksView.swift)
lists tracks from the active sync snapshot and reloads on the same library
revision as Recently Added. The screen opens at the top of the results, with
Play and Shuffle above available tracks. Pull down to reveal Search as part of the same scroll
content. With an empty field, releasing partway settles on Search or the playback
actions depending on how far the field was revealed. An active query lets the
field scroll freely with the results. Search matches the
displayed title and artist, ignoring case and accents.
For example, `di giua` finds `Đi Giữa Trời`.

The Library root and its destinations share the system navigation bar. Its
Liquid Glass Back and Sort By buttons animate at the screen edges during
push and interactive pop as the pages slide underneath.

The navigation bar's Sort By menu saves the sort field and direction on the
device. Name and Artist provide a section index at the trailing edge that
holds its position when the mini player changes size. Drag across the index
to jump between sections with a medium impact haptic as the letter changes.
For example, `Đi Giữa Trời` falls under D when sorted by name and a title such
as `99 Songs` falls under #. The index reflects the current search results.

Play and Shuffle are available when the list contains tracks. Both actions and
row taps pass the current results to the existing playback model. Play starts
at the first displayed track and a row tap starts at that
track. Touch and hold the track's artwork or text to open its menu with a
rounded horizontal preview. More Options opens the same actions, including
Play Next and Add to Queue. [iOS player](../ios-player/README.md)

[LibraryPlaybackTests](../../iosApp/iosAppTests/LibraryPlaybackTests.swift) cover
active snapshot selection, accent-insensitive search, index grouping and sort
order using a temporary library. Check pull-down search, index taps and row
menus on iOS Simulator or a device with a synced library.

## Albums

[LibraryAlbumsView](../../iosApp/iosApp/Features/Library/LibraryAlbumsView.swift)
reads albums from the active snapshot and reloads on library revision changes.
[IOSLibrarySyncStore](../../iosApp/iosApp/Sync/Library/LibrarySyncStore.swift)
groups tracks by synced album ID and resolves cover art from the album's artwork
asset. Two albums with the same title stay separate. Tracks within each album
follow disc number, track number, and snapshot order, with missing numbers last.

Albums opens at the top of the results, with Play and Shuffle above available
albums. Pull down to reveal Search, just as in Tracks. Search matches album
title and artist, ignoring case and accents. The Sort By menu persists the
layout, sort field and direction. The default is a two-column grid. List is
available from the same menu. Changing layouts returns to the top of the current
results and keeps the search query. Name and Artist display the filtered alphabetical
index. An index jump in grid layout scrolls to the row containing the first
matching album. Year and Date Added use synced album metadata, with the track
creation date as a fallback for Date Added.

Play and Shuffle use the tracks from the visible albums in their displayed
order. For example, if a filter shows one two-disc album, Play starts with the
first track on disc one. Tapping the cover or list row opens the album's track
list. Touching and holding a grid card or list row opens the same album menu
as the detail screen's More Options button. In Grid and List, the menu lifts
the selected item on a transparent background and displays a rounded horizontal
preview with the cover, album title, and artist. The menu offers Play, Shuffle, Play Next, Add to
Queue, Add to Favorites, and Add to Playlist. Add to Queue
appears when at least one album track is absent from the queue.

## Album details

[LibraryAlbumDetailView](../../iosApp/iosApp/Features/Library/LibraryAlbumDetailView.swift)
shows the synced cover, title, artist, optional release year, track count, total
duration, and optional album copyright. Missing or negative durations contribute
zero. A single track tagged as track 8 with a duration of 283 seconds appears as
track 8 and gives a total of 4:43. A row without a positive track number uses
its one-based position in the displayed album.

Play and Shuffle use the album's ordered tracks. Tapping a row uses the same
order and starts at the selected track.
Find Lyrics can save lyrics for track 8 while a different track plays.

## Track menus

Recently Added, Tracks, Album Details, and Playlist Details share the
[track menu](../../iosApp/iosApp/Features/Library/LibraryDetailTrackActions.swift).
Touch and hold a track to lift it on a transparent background and open the
menu with system feedback and a rounded horizontal preview. Album Details
uses the album cover when the track has no cover of its own.

[Track Info](../../iosApp/iosApp/Features/Library/LibraryTrackInfoView.swift)
reads the active snapshot and shows the track title, artist and album above
the metadata rows, with the same artwork sizing as Album Details. The subtitle
prefers the tagged album artist and falls back to the track artist. For
example, a synced MP3 with an album shows `Artist · Album` and a Lossy badge
even before its audio is downloaded. Unknown formats omit the badge.
Tracks, Album Details, and Playlist Details also provide a More Options button. The menu offers Play Next,
Add to Queue, Track Info, Find Lyrics, a Favorites toggle, and Add to Playlist.
For the current track, both queue items are hidden. A different queued track
still offers Play Next.

Recently Added, Tracks, and Playlist Details offer Go to Album when the track
links to an album. Album Details already shows that album. Artist links use synced artist IDs. A
single artist opens their details directly and multiple artists open a submenu.
Remove from Playlist appears on editable manual playlist details. Favorites
uses the Favorites toggle to remove tracks. For example, removing track 8
from Road Trip immediately leaves it out of that playlist, while its album still
shows track 8.

Membership edits take effect offline and use the existing playlist
reconciliation operations on the next desktop Sync. If an edit is rejected,
the current snapshot and remaining edits determine membership.
On devices with haptics, Add to Favorites gives one medium impact when tapped,
whether invoked from a track menu, an album menu, or the fullscreen player star.

Albums and Tracks share the scrollable search and index in
[LibraryBrowseView](../../iosApp/iosApp/Features/Library/LibraryBrowseView.swift)
and the playback and sort controls in
[LibraryControls](../../iosApp/iosApp/Features/Library/LibraryControls.swift).

[LibraryPlaybackTests](../../iosApp/iosAppTests/LibraryPlaybackTests.swift)
cover active-snapshot album projection, cover resolution, disc order, filtered
playback order, index targets, album duration, track numbering and Track Info.
On iOS Simulator or a device with a synced library, check navigation, layout
switching, index gestures, playback and queue actions, and the album's Track
Info and Find Lyrics sheets.

## Playlists

[LibraryPlaylistsView](../../iosApp/iosApp/Features/Library/LibraryPlaylistsView.swift)
shows playlists from the active snapshot and local creations, with Favorites
first and the remaining playlists ordered by name. Favorites follows the synced
favorite flags in snapshot order. Other playlists follow their saved membership order. For
example, membership `[t2, missing, t1]` displays `t2` followed by `t1` if the
active snapshot contains both tracks. Empty synced playlists remain visible.

The Playlists toolbar opens a creation sheet with a required name and optional
photo cover. Entering `  Road Trip  ` saves an empty manual playlist named
`Road Trip` and opens its detail, including when the device is offline.
[IOSLibrarySyncStore](../../iosApp/iosApp/Sync/Library/LibraryPlaylistAdditions.swift)
saves the local playlist with its queued creation and cover mutations. The next
desktop Sync uploads the cover before submitting the mutations, with creation
ordered before the cover and any track additions. Once reconciliation resolves
the queued creation and cover mutations, the local row and staged cover are
retired when a snapshot containing the playlist activates. A rejected creation
stays visible with a sync failure label. A scope conflict removes the local
creation.

Add to Favorites adds the album tracks that are absent from Favorites. Add to
Playlist shows editable manual playlists and appends missing tracks in album
order. For example, adding an album with tracks `[t1, t2, t3]` to a playlist
with `[t2]` immediately displays `[t2, t1, t3]`.
[IOSLibrarySyncStore](../../iosApp/iosApp/Sync/Library/LibraryPlaylistAdditions.swift)
persists the additions and submits them through the existing
[playlist reconciliation](../../../catalog/mobile-sync/README.md) when the
desktop starts Sync. Accepted additions remain visible until the replacement
snapshot activates. Rejected additions are removed from the local projection.

The list and detail prefer a custom playlist cover, including one staged on the
device. With four distinct track covers and no custom cover, they display a
two-by-two grid. With one to three, they display the first cover.

[LibraryPlaylistMenu](../../iosApp/iosApp/Features/Library/LibraryPlaylistMenu.swift)
provides the same actions and order in both native menus. Tap a row to open
its detail or press and hold it to open the menu shown by the detail hero’s
More Options button. The row lifts on a transparent background with system
feedback and shows a rounded horizontal preview with the playlist cover and title. For example,
pressing and holding an empty manual playlist offers Edit and Delete. Play Next
and Add to Queue are available for nonempty playlists. Edit opens the same
editor as Create, with the saved name and
custom cover. Favorites only edits its cover. Smart playlists have queue
actions and keep their desktop-managed metadata. Delete requires confirmation
and is available for manual playlists, including failed local creations.

The list and detail reflect saves immediately, including offline. For example,
renaming `Road Trip` to `Night Drive` and clearing its custom cover preserves
the playlist’s tracks and description and brings back the track artwork.
Deleting a playlist hides it until the desktop processes the queued deletion.
Accepted changes remain projected until the replacement snapshot activates.
Rejected edits stop projecting and the remaining edits or snapshot determine
the displayed metadata. Deleting a failed local creation discards it locally.

[LibraryPlaylistDetailView](../../iosApp/iosApp/Features/Library/LibraryPlaylistDetailView.swift)
shows artwork, title, track count, and total duration using the same
[LibraryDetailHero](../../iosApp/iosApp/Features/Library/LibraryDetailHero.swift)
and backdrop as album details. Play and Shuffle use playlist membership order
as their source. Tapping the second row starts at the second track.

[LibraryPlaybackTests](../../iosApp/iosAppTests/LibraryPlaybackTests.swift)
cover the active snapshot, Favorites, membership order, missing tracks, cover
precedence, duration, and durable playlist mutations through reconciliation.
On iOS Simulator or a device, check the album menus in grid, list, and detail
in light and dark appearance. Check that the Playlists toolbar opens the
creation sheet and saving opens the new playlist. Long-press an empty playlist,
edit its name and cover, then open the detail menu to clear the cover or
delete the playlist. With a paired Mac, verify that the next Sync applies the
metadata and deletion and preserves unrelated Favorites and playlist membership.
