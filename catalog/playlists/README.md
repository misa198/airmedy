# Playlists

Airmedy groups library tracks into manual playlists, smart playlists, and Favorites.
The app-scoped `PlaylistService` coordinates playlist reads and edits for every
window. `SQLiteStore` persists playlist records, rules, and ordered membership.
`LibraryService` owns changes to a track’s favorite flag. [AppBootstrap](../../Airmedy/App/AppBootstrap.swift)

## Ownership and read paths

```mermaid
flowchart LR
    Views["PlaylistsView and PlaylistDetailView"] --> Playlists["PlaylistService"]
    Playlists -->|"PlaylistRepository"| Store["SQLiteStore"]
    Library["LibraryService"] -->|"LibraryRepository"| Store
    Store --> Records["Playlist records and rules"]
    Store --> Membership["Ranked membership"]
    Store --> Tracks["Library tracks and favorite flags"]
    Playlists -->|"Playlist changes"| Views
    Library -->|"Favorite changes and library revisions"| Views
```

Each playlist has its own ID. Stored membership pairs that ID with a library
track ID. Duplicate playlist names can therefore identify distinct playlists, and
the same track can belong to several playlists. Deleting a playlist cascades to
its membership rows. Deleting a track from the library removes its rows from
every stored playlist, including snapshots. [Playlist domain](../../Airmedy/Domain/Playlists/Playlist.swift) · [Playlist schema](../../Airmedy/Infrastructure/SQLite/Migrations/SQLiteMigration+V006Playlists.swift)

| Playlist | Membership source | Default track order | When membership changes |
| --- | --- | --- | --- |
| Manual | User-selected track IDs in `playlist_tracks` | Stored LexoRank, with track ID as a tiebreaker | Add or remove members, or delete a track from the library. A move changes order. |
| Live smart | Saved rules evaluated against the current library on each read | Title by default, or the enabled limit’s sort order | Each read reflects the data and time used by the query. A random sort can produce a different result on the next read. |
| Smart snapshot | Track IDs matched when the rules were saved, stored in `playlist_tracks` | Stored LexoRank preserves the order of the save-time result | Creating the playlist or saving its rules materializes a result. Library deletion can remove a member between saves. |
| Favorites | Tracks whose `is_favorite` flag is true | Title, with track ID as a tiebreaker | A favorite flag changes or a favorited track leaves the library. |

`PlaylistService.tracks` selects the read path. Favorites has the fixed ID
`favorites` and a seeded playlist row for identity and artwork. Members are
added or removed by changing the track’s favorite flag. The service blocks
direct membership edits for both kinds of smart playlist and Favorites, and it
blocks renaming or deleting Favorites. [PlaylistService](../../Airmedy/Application/Playlists/PlaylistService.swift) · [LibraryService](../../Airmedy/Application/Library/LibraryService.swift)

## Manual drag reorder commits before refresh

In a manual playlist with at least two tracks, the detail view enables drag
reorder while the search is empty and no table sort is selected. For example,
dragging `t4` before `t1` in `[t1, t2, t3, t4]` sends `t4` with no previous
neighbor and `t1` as the next neighbor. The next read returns
`[t4, t1, t2, t3]`. [PlaylistDetailView](../../Airmedy/Presentation/Playlists/PlaylistDetailView.swift)

```mermaid
sequenceDiagram
    autonumber
    actor User
    participant Detail as PlaylistDetailView
    participant Service as PlaylistService
    participant Store as SQLiteStore
    User->>Detail: Drag t4 before t1
    Detail->>Service: Move t4 before t1
    Service->>Store: Read playlist and check manual membership policy
    Store-->>Service: Manual playlist
    Service->>Store: Move using the current neighbor ranks
    alt Move commits
        Store-->>Service: Write complete
        Service-->>Detail: Publish tracks change for this playlist
        Detail->>Service: Reload playlist and tracks
        Service->>Store: Read tracks in rank order
        Store-->>Service: t4, t1, t2, t3
        Service-->>Detail: Updated tracks
    else Track or neighbor is missing from membership
        Store-->>Service: Throw missingTrack
        Service-->>Detail: Return error
        Detail-->>User: Show the move error
    end
```

Appending keeps existing members in place and assigns ranks to new IDs in input
order. For example, `[t2, t1, t2]` in a new playlist stores `[t2, t1]`. A
missing library track aborts the append. During creation, the same failure rolls
back the playlist row and its initial membership. A move computes a rank between
the supplied neighbors, using a missing neighbor argument to denote an edge.
When the new rank exceeds 10 characters, the same transaction rebalances the
ranks while preserving the resulting order. [Playlist ordering policy](../../Airmedy/Domain/Playlists/Playlist.swift) · [SQLite playlist adapter](../../Airmedy/Infrastructure/SQLite/SQLitePlaylists.swift)

## Smart rules, limits, and snapshots

Smart rules are saved as JSON in the playlist row. A rule tree can nest `all`
and `any` groups. Saving through the service validates each rule operand,
requires 1–16 rules across the tree, and requires a positive count for an
enabled limit. SQLite translates fields and operators into fixed SQL fragments
and binds operand values. Sorting precedes truncation. For example, a rule for
favorite tracks with a limit of five by most played puts a nine-play track
ahead of a five-play track. A cover preview asking for four tracks caps the
query at four, even with a saved limit of five. [SmartPlaylistConfig](../../Airmedy/Domain/Playlists/SmartPlaylist.swift) · [SQLite rule query](../../Airmedy/Infrastructure/SQLite/SQLitePlaylists.swift)

Take tracks `a` and `c` as favorites with five and nine plays respectively.
A live smart playlist for favorite tracks with the default title order returns
`[a, c]` when the titles follow those IDs. A snapshot with the same predicate
and a limit of five by most played saves `[c, a]`. Marking `b` as a favorite
makes Favorites and the live playlist return `[a, b, c]` in title order. The
snapshot stays `[c, a]` until the rules are saved again, even if the rule
configuration is identical. The snapshot stores IDs and order, so editing a
member’s title can still change what the detail view displays. [Smart playlist and Favorites fixture](../../AirmedyTests/PlaylistTests.swift)

SQLite applies a rule save and any optional rename in the same transaction
that replaces the snapshot. Switching a snapshot to live mode clears its stored
membership. If rebuilding the snapshot fails, the prior rules, name, and ranks
survive. If the stored rules cannot be decoded, the playlist stays listed and
opening it shows an `invalidRule` error. [SQLite playlist adapter](../../Airmedy/Infrastructure/SQLite/SQLitePlaylists.swift) · [PlaylistDetailView](../../Airmedy/Presentation/Playlists/PlaylistDetailView.swift)

## Refresh across windows

The service publishes `.playlists` for list changes, `.tracks` for membership
edits, and `.rules` for smart rule saves after storage succeeds. A detail view
reloads on list changes or on a track or rule event for its ID. It also
observes completed library revisions and favorite events. For example, favoriting
`b` triggers a reread in an open Favorites view and in a live smart playlist
whose rules test favorite status, even when `b` was outside the previous result.
A view also rereads when the changed track is already loaded, so a snapshot
can show the updated favorite flag while retaining its saved membership.
View-owned tasks cancel when superseded or when the view leaves. Detail loads
check cancellation before applying their result. [PlaylistDetailView](../../Airmedy/Presentation/Playlists/PlaylistDetailView.swift) · [PlaylistService](../../Airmedy/Application/Playlists/PlaylistService.swift)

## Verification

`PlaylistTests` uses isolated SQLite fixtures to exercise duplicate appends,
neighbor-based moves, rebalance, cascade deletes, create rollback, saved rule
limits, live reads, snapshot rollback, and Favorites. The service tests also
check change events and rejected edits. When changing drag or refresh behavior,
check a manual playlist with and without a table sort, then open Favorites and
a favorite-dependent live playlist in separate windows and toggle a track’s
favorite flag. [PlaylistTests](../../AirmedyTests/PlaylistTests.swift) · [Verification guide](../../.agents/skills/airmedy-verify/references/VERIFICATION.md)
