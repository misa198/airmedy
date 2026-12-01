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
VoiceOver. Tapping a card plays Recently Added from that track; its context
menu offers Play Next and Add to Queue. See the [iOS player](../ios-player/README.md).
