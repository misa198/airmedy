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

[DiscCard](../../iosApp/iosApp/Components/DiscCard.swift) loads a local
thumbnail off the main actor and presents it in a square
[ArtworkCard](../../iosApp/iosApp/Components/ArtworkCard.swift) with rounded
corners and a thin border. The title and subtitle are exposed together to
VoiceOver. The current cards display metadata.
