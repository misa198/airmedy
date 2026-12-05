# Playlists

Android and iOS show playlists from the active library snapshot and project local edits immediately, including offline. Each client owns its editor, local edit queue, and projected membership. SharedLogic coordinates reconciliation at the start of a Mac-initiated Sync, before the Mac prepares the replacement snapshot. [Shared coordinator](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/sync/PlaylistSync.kt) · [Library Sync](../library-sync/README.md)

## Platform status

| Capability | Shared | Android | iOS |
| --- | --- | --- | --- |
| Create, rename, delete, add or remove tracks, and set or clear covers | Mutation model and validation | Compose dialogs and Room projection | SwiftUI editor and SQLite projection |
| Favorites | Desired-state `SET_FAVORITE` mutation | Star actions and derived membership | Star actions and derived membership |
| Reorder membership | `MOVE_TRACK` with neighboring track IDs | Drag handles in playlist detail | Vertical drag handles in playlist detail |
| Reconcile on desktop Sync | Request validation, result signing, and acknowledgement order | MQTT and HTTP adapters | MQTT and HTTP adapters |

## Ownership and data flow

| Layer | Ownership |
| --- | --- |
| SharedLogic | `PlaylistReconciliationCoordinator` loads durable edits through `PlaylistMutationStore`, runs the transport, and publishes the signed result before acknowledging edits in the store. [PlaylistSync](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/sync/PlaylistSync.kt) |
| Android | `LibraryPlaylistsViewModel` and `PlaylistDetailsViewModel` queue edits in `AndroidLibrarySyncStore`. The store projects Room rows into observable playlist and track data. `MainActivity` wires the coordinator to the paired MQTT session and HTTP transport. [List model](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/screens/LibraryPlaylistsViewModel.kt) · [Detail model](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/screens/PlaylistDetailsViewModel.kt) · [Room store](../../androidApp/src/main/kotlin/me/misa198/airmedy/sync/SyncDatabase.kt) · [Session wiring](../../androidApp/src/main/kotlin/me/misa198/airmedy/MainActivity.kt) |
| iOS | Library views call `SyncModel`, which writes through `IOSLibrarySyncStore` and advances `playlistRevision` to refresh readers after edits and reconciliation. The store reads the active mirror and its local overlays. [SyncModel](../../iosApp/iosApp/Sync/SyncModel.swift) · [Edits](../../iosApp/iosApp/Sync/Library/LibraryPlaylistAdditions.swift) · [Snapshot projection](../../iosApp/iosApp/Sync/Library/LibrarySyncStore.swift) |

## Shared contract

A mutation carries a stable mutation ID, playlist ID, timestamp, operation, and operation-specific data. The operations are `CREATE`, `UPDATE`, `DELETE`, `ADD_TRACK`, `REMOVE_TRACK`, `MOVE_TRACK`, `SET_ARTWORK`, `REMOVE_ARTWORK`, and `SET_FAVORITE`. A scoped mirror can hold only part of the desktop library, so changes are expressed as deltas. Removing `t2` from playlist `p` sends that pair of IDs and leaves other desktop members outside the mirror intact. A move names the moved track and its neighbors. A favorite edit specifies the desired boolean state for a track in `favorites`, so resending an add expresses the same intent. [Mutation model and validation](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/sync/PlaylistSync.kt) · [Desktop application of edits](../../../Airmedy/Infrastructure/SQLite/SQLiteMobileSync.swift)

### Reconcile an offline edit

The request arrives on a dedicated MQTT stream separate from library transfer. The coordinator checks the paired identities, freshness, scope, and desktop signature. The HTTP adapter uploads referenced staged covers before submitting the mutation batch, then exchanges listening history. The coordinator requires one terminal result per submitted mutation ID. It signs and publishes those results over MQTT before acknowledging them locally. Even with an empty playlist queue, reconciliation runs when the Mac starts Sync. [Coordinator](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/sync/PlaylistSync.kt) · [Android transport](../../androidApp/src/main/kotlin/me/misa198/airmedy/sync/AndroidPlaylistReconciliation.kt) · [iOS transport](../../iosApp/iosApp/Sync/Library/SyncHTTP.swift) · [Desktop preparation](../../../catalog/mobile-sync/README.md#from-sync-to-an-active-android-library)

```mermaid
sequenceDiagram
    autonumber
    participant UI as Mobile playlist UI
    participant Store as Local store
    participant Mac as Paired Mac
    participant Coordinator as Shared coordinator
    participant HTTP as Mobile HTTP adapter
    participant Sync as Mobile Library Sync
    UI->>Store: Queue DELETE for Road Trip
    Store-->>UI: Hide Road Trip
    Mac->>Coordinator: Send signed MQTT reconciliation request
    Coordinator->>Store: Read pending mutations
    Coordinator->>HTTP: Upload pending edits
    opt Batch contains cover edits
        HTTP->>Mac: Upload staged cover bytes
    end
    HTTP->>Mac: Submit mutation batch
    Mac-->>HTTP: Return per-mutation results
    HTTP->>Mac: Exchange listening history
    HTTP-->>Coordinator: Return mutation results
    alt Signed result publishes successfully
        Coordinator->>Mac: Publish signed MQTT result
        Coordinator->>Store: Acknowledge the results
        Note over Store: Applied deletion still hides Road Trip
        Mac->>Sync: Announce replacement plan
        Sync->>Store: Activate verified snapshot
        Store-->>UI: Show the new snapshot with accepted edits retired
    else Result cannot publish
        Note over Store: Keep the edit pending with the same mutation ID
    end
```

| Terminal result | Effect after acknowledgement |
| --- | --- |
| `applied`, `duplicate` | Stop sending the edit and keep the accepted projection until a replacement snapshot activates. For example, a deleted playlist stays hidden while the new snapshot downloads or if that download fails. |
| `stale`, `rejected`, `scope-conflict` | Stop sending the edit and stop projecting it. A rejected deletion of a synced playlist can reveal the active snapshot row again. A `scope-conflict` on creation discards the local-only playlist and its queued edits. Rejected creations have a visible sync failure instead. |

Upload failures, incomplete result sets, and publish failures leave edits pending. For example, if the Mac processed a deletion but the connection dropped before the phone could publish the result, the next Sync can resend the original mutation ID and get `duplicate`. [Shared retry tests](../../sharedLogic/src/commonTest/kotlin/me/misa198/airmedy/sync/PlaylistSyncTest.kt) · [Android acknowledgement](../../androidApp/src/main/kotlin/me/misa198/airmedy/sync/SyncDatabase.kt) · [iOS acknowledgement](../../iosApp/iosApp/Sync/Library/LibraryPlaylistAdditions.swift)

## Behavior

- **Browsing and playback.** Favorites appears first, with the remaining playlists ordered by name and empty playlists still visible. Playlist details use saved membership order and skip tracks absent from the active mirror. For membership `[t2, missing, t1]`, the visible order is `[t2, t1]` and tapping the second row starts at `t1`. [Android detail](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/screens/PlaylistDetailsViewModel.kt) · [iOS detail](../../iosApp/iosApp/Features/Library/LibraryPlaylistDetailView.swift)
- **Creation and membership.** Saving `  Road Trip  ` from the Playlists editor opens a local manual playlist named `Road Trip`, with an optional photo cover. Track choices update the local projection. Adding `[t1, t2, t3]` in that order to `[t2]` displays `[t2, t1, t3]`. Removing `t2` then displays `[t1, t3]`. [Android list model](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/screens/LibraryPlaylistsViewModel.kt) · [Android projection](../../androidApp/src/main/kotlin/me/misa198/airmedy/sync/SyncDatabase.kt) · [iOS editor](../../iosApp/iosApp/Features/Library/LibraryPlaylistEditor.swift) · [iOS membership](../../iosApp/iosApp/Sync/Library/LibraryPlaylistAdditions.swift)
- **Favorites.** The star represents the effective track favorite flag from the active snapshot and local favorite edits. Starring an unfavorited track in the player adds it immediately. Favorites supports cover editing and has fixed metadata and derived membership order. [Android Favorites](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/screens/LibraryPlaylistsViewModel.kt) · [Android favorite edit](../../androidApp/src/main/kotlin/me/misa198/airmedy/sync/SyncDatabase.kt) · [iOS availability and membership](../../iosApp/iosApp/Sync/Library/LibrarySyncStore.swift)
- **Cover selection.** A custom cover, including a staged cover, takes precedence. Clearing it falls back to the first four distinct member covers as a two-by-two mosaic, the first cover if one to three are available, or a placeholder. Favorites uses a star placeholder. [Android cover selection](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/screens/LibraryPlaylistsViewModel.kt) · [Android cover rendering](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/components/PlaylistRow.kt) · [iOS cover selection](../../iosApp/iosApp/Features/Library/LibraryPlaylist.swift) · [iOS cover rendering](../../iosApp/iosApp/Features/Library/LibraryPlaylistArtwork.swift)

## Android

Reorder is available from the detail menu, with drag handles and a Done action. Holding a handle lifts its row; while it is held the list scrolls only by reorder auto-scroll, which starts at the edges of the area left visible by the page header and navigation chrome. The held row stays below the hero and above the end of the last track while those edges are on screen, and auto-scroll toward the hero stops once the hero reaches the held row. Dropping `t3` between `t1` and `t2` queues one `MOVE_TRACK` naming `t1` and `t2` as its previous and next anchors. The local projection places the track before a surviving next anchor, after a surviving previous anchor if the next one is absent, or at the end if both are absent. Favorites omits Reorder. The detail menu currently exposes Reorder for synced smart playlists as well, but the Mac rejects manual edits to smart playlists and the rejected move stops projecting. [Detail controls](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/screens/PlaylistDetailsContent.kt) · [Menu](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/components/PlaylistContextMenu.kt) · [Room projection](../../androidApp/src/main/kotlin/me/misa198/airmedy/sync/SyncDatabase.kt) · [Desktop validation](../../../Airmedy/Infrastructure/SQLite/SQLiteMobileSync.swift)

The creation and edit dialogs accept an optional photo. An unreadable Android picker selection is ignored, so creation can still save the playlist without a custom cover. The list and detail menus offer Edit and Delete for manual playlists, and Delete asks for confirmation. Deleting a failed local creation discards it on the device. [Dialog](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/screens/CreatePlaylistDialog.kt) · [List actions](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/screens/LibraryPlaylistsContent.kt) · [Edit and delete handling](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/screens/LibraryPlaylistsViewModel.kt)

## iOS

The row context menu and detail More Options menu share playlist actions. Nonempty playlists offer Play Next and Add to Queue. Manual playlists use the same sheet for creation and editing, and Delete requires confirmation. The sheet preserves the description when renaming and reports a photo preparation error. Smart playlists keep desktop-managed metadata and offer queue actions when playable. The client supports membership additions and removals. For a manual playlist that has at least two tracks and has synced, the detail menu also offers Reorder. The detail keeps its scroll position and replaces each row's More Options button with a drag handle, and the toolbar shows Done. Reordering hides the tab bar and the mini player accessory, so neither can minimize, shift the bottom edge, or take touches mid-drag. They return on Done or when the screen disappears. As in the queue, holding a handle lifts its row, and moving before the hold completes scrolls the list. The held row moves only vertically and stays within the track list. If the system cancels the hold, the row returns to its original position without a move. Pushing the held row past the top or bottom of the visible area scrolls the list, faster the further it goes. Nudging a fully visible row never scrolls. Scrolling continues until the row reaches the first or last position. A selection haptic marks the lift and each row the dragged row passes. Each drop queues one `MOVE_TRACK` with the neighboring tracks as anchors, and the projection places the track as on Android. Favorites, smart playlists, and failed local creations omit Reorder, and the store rejects moves for them. If a move fails, the detail leaves reorder mode and shows an error. For example, editing the cover of `Road Trip` keeps its membership order, and deleting a failed local creation discards it locally. [List and row menu](../../iosApp/iosApp/Features/Library/LibraryPlaylistsView.swift) · [Menu actions](../../iosApp/iosApp/Features/Library/LibraryPlaylistMenu.swift) · [Editor](../../iosApp/iosApp/Features/Library/LibraryPlaylistEditor.swift) · [Edit persistence](../../iosApp/iosApp/Sync/Library/LibraryPlaylistAdditions.swift)

## Persistence and lifecycle

- **Android.** Room stores local creations, mutation rows, and artwork staging metadata. Inside the creation transaction, `CREATE` is queued before the optional `SET_ARTWORK` and initial track additions. Pending mutations are submitted in timestamp and mutation ID order. Acknowledgement moves accepted edits to `awaiting_sync` and excludes them from subsequent uploads. Activation switches the snapshot and retires those projections in the same transaction. Android also merges in-scope pending edits when staging a plan. [Room store](../../androidApp/src/main/kotlin/me/misa198/airmedy/sync/SyncDatabase.kt) · [Projection and scope test](../../androidApp/src/test/kotlin/me/misa198/airmedy/sync/PlaylistReconciliationHostTest.kt)
- **iOS.** The SQLite mirror stores creations in `local_playlists` and later changes in `playlist_edits`. Both sources feed the pending batch in timestamp and mutation ID order. Accepted edit rows remain readable with `acknowledged = 1` until activation. Activation retires accepted edits and retires the local creation when the new snapshot contains its playlist or an accepted deletion removes it. Version 6 migrates earlier membership additions into `playlist_edits` with their acknowledgement state. Version 7 adds the `previousTrackId` and `nextTrackId` anchor columns. Move rows leave `isMember` empty, so membership reads ignore them. [Edit store](../../iosApp/iosApp/Sync/Library/LibraryPlaylistAdditions.swift) · [Activation and migration](../../iosApp/iosApp/Sync/Library/LibrarySyncStore.swift)
- **Staged artwork.** Both editors prepare a JPEG in app-private storage. Staging supplies the SHA-256 digest, MIME type, byte size, and relative path. The upload verifies the staged file's size and digest before submitting the mutation batch. For example, if a pending cover is missing or corrupted, reconciliation stops and the edits remain pending. Activation and cleanup retire covers that are no longer needed by the local projection or queue. [Android staging](../../androidApp/src/main/kotlin/me/misa198/airmedy/sync/PlaylistArtworkStorage.kt) · [Android upload](../../androidApp/src/main/kotlin/me/misa198/airmedy/sync/AndroidPlaylistReconciliation.kt) · [iOS staging](../../iosApp/iosApp/Sync/Library/LibraryPlaylistAdditions.swift) · [iOS upload](../../iosApp/iosApp/Sync/Library/SyncHTTP.swift)

## Desktop interop

The Mac owns scope rules, desktop mutation application and deduplication, and the wire contract. Playlist reconciliation can commit before the library transfer starts. For example, the Mac can accept a rename and then fail to prepare the plan. The phone still shows the accepted rename over the active snapshot. [Scope and preparation](../../../catalog/mobile-sync/README.md#from-sync-to-an-active-android-library) · [Wire authorization](../../../catalog/mobile-sync/README.md#wire-authorization-and-acknowledgements) · [Mobile plan activation](../library-sync/README.md#persistence-and-lifecycle)

## Invariants

- Keep playlist IDs, track IDs, and mutation IDs stable across retries. A dropped result for an edit to `p` resends the same mutation against `p`.
- Publish the signed result before removing an edit from the pending queue. Keep accepted changes projected through the snapshot switch.
- Use track favorite state for Favorites membership. A `SET_FAVORITE(false)` removes the track from Favorites while preserving its membership in manual playlists.

## Verification

- Shared tests cover validation, the dedicated reconciliation stream, complete result sets, publish-before-acknowledge ordering, and retry after upload or publish failure. [PlaylistSyncTest](../../sharedLogic/src/commonTest/kotlin/me/misa198/airmedy/sync/PlaylistSyncTest.kt)
- Android host tests cover staged artwork integrity and upload order, projection and scope, visible membership, and the drag-to-anchor mapping. Compose tests cover list and detail controls. [Reconciliation tests](../../androidApp/src/test/kotlin/me/misa198/airmedy/sync/PlaylistReconciliationHostTest.kt) · [Reorder tests](../../androidApp/src/test/kotlin/me/misa198/airmedy/ui/screens/PlaylistDetailsReorderTest.kt) · [List UI tests](../../androidApp/src/androidTest/kotlin/me/misa198/airmedy/ui/screens/LibraryPlaylistsContentTest.kt) · [Detail UI tests](../../androidApp/src/androidTest/kotlin/me/misa198/airmedy/ui/screens/PlaylistDetailsContentTest.kt)
- iOS tests cover offline creation and reopening, membership order, move anchors and projection, reorder drag bounds, migration, accepted edits through activation, scope conflicts, and rejected mutations. [LibraryPlaybackTests](../../iosApp/iosAppTests/LibraryPlaybackTests.swift)

Run focused runtime checks from the repository root when changing this behavior. Use an installed simulator ID for iOS. [Build and verification setup](../build-and-release/README.md)

```sh
rtk proxy ./mobile/gradlew -p mobile :sharedLogic:testAndroidHostTest --tests '*PlaylistSyncTest'
rtk proxy ./mobile/gradlew -p mobile :androidApp:testDevDebugUnitTest \
  --tests '*PlaylistReconciliationHostTest' --tests '*PlaylistDetailsReorderTest' \
  --tests '*PlaylistDetailsViewModelTest' --tests '*LibraryPlaylistsViewModelTest'
rtk proxy xcodebuild test -project mobile/iosApp/iosApp.xcodeproj -scheme Airmedy \
  -destination 'id=<simulator-udid>' -only-testing:iosAppTests/LibraryPlaybackTests
```

For a runtime change, use a paired Mac and the affected mobile clients to create or rename a playlist offline, set a cover, and delete another playlist. Reconnect and start Sync on the Mac. Interrupt the transfer after reconciliation, check that the deletion remains hidden, then retry and confirm the accepted name, cover, and membership after activation. Verify a scope conflict for a local creation and check the Android drag order on the Mac after Sync.
