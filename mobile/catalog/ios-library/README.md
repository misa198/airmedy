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
VoiceOver. Tapping a card plays Recently Added from that track. See the
[iOS player](../ios-player/README.md).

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
track. The row menu offers Play Next and Add to Queue. [iOS player](../ios-player/README.md)

[LibraryPlaybackTests](../../iosApp/iosAppTests/LibraryPlaybackTests.swift) cover
active snapshot selection, accent-insensitive search, index grouping and sort
order using a temporary library. Check pull-down search, index taps and row
menus on iOS Simulator or a device with a synced library.
