# Search

The macOS Search destination finds tracks, albums, artists, playlists, and
composers in the local library. Each window owns its query and visible results.
The app shares one `SearchService`, and `SQLiteStore` owns the rebuildable search
index alongside the library records.

## Ownership and data flow

```mermaid
flowchart LR
    View[SearchView] -->|Input and refresh events| Model[SearchModel]
    Model -->|Query text| Service[SearchService]
    Service -->|SearchRepository| Store[SQLiteStore]
    Store -->|Match and rank| Index[SQLite FTS5]
    Store -->|Resolve entity IDs| Rows[Library and playlist rows]
    Service -->|Preview tracks| Playlists[PlaylistService]
```

[`ContentView`](../../Airmedy/Presentation/Layout/ContentView.swift) keeps the
window's [`SearchModel`](../../Airmedy/Presentation/Search/SearchModel.swift)
when the user navigates away. Opening Search from the sidebar or with Command-F
focuses the input on entry. For example, type `Queen`, go Home, then press
Command-F to return to the `Queen` query with the input focused.
[`SearchView`](../../Airmedy/Presentation/Search/SearchView.swift) ·
[Focus UI test](../../AirmedyUITests/AirmedyUITests.swift)

[`AppBootstrap`](../../Airmedy/App/AppBootstrap.swift) injects the store through
`SearchRepository` and supplies playlist previews through `PlaylistService`.
Two windows can search for `Queen` and `Blue` independently while querying the
same catalog. [`SearchService`](../../Airmedy/Application/Search/SearchService.swift)

## From input to ranked results

```mermaid
sequenceDiagram
    autonumber
    actor User
    participant View as SearchView
    participant Model as SearchModel
    participant Service as SearchService
    participant Store as SQLiteStore
    User->>View: Type more than
    View->>Model: Submit changed text
    Note over Model: Debounce for 300 ms
    Model->>Service: Search for more than
    Service->>Store: Match and rank parsed query in FTS5
    Store-->>Service: Ranked entity IDs and types
    Service->>Store: Load track IDs
    Store-->>Service: Current track records
    Service-->>Model: Results in rank order within each type
    Model-->>View: Publish if the request is still current
    View-->>User: Show More Than You Know before Than Ever More
```

The diagram follows a query with two track hits. `SearchQuery` folds case and
diacritics, strips `*`, splits on whitespace, and tokenizes each remaining term.
Every term must match, potentially across fields. A term matches a token prefix.
A term with punctuation inside it, such as `ac/d`, matches adjacent tokens with
the last token treated as a prefix. Only generated tokens reach the bound FTS5
expression. For example, `den vau` matches artist text `Đen Vâu`, `mat* tro`
matches `Mặt Trời`, and `more axwell` can match a track whose title contains
`More` and whose artist is `Axwell`. A query containing only `*` and whitespace
returns an empty result without consulting SQLite. [Query policy](../../Airmedy/Domain/Search/Search.swift) ·
[Search tests](../../AirmedyTests/SearchTests.swift)

| Result type | Indexed text |
| --- | --- |
| Track | Title, track artists, album title, genres |
| Album | Title and album artists, with track artists used on import when album artists are absent |
| Artist | Name |
| Playlist | Name and description |
| Composer | Name |

SQLite takes up to 200 hits across all types. With multiple terms, exact phrase
matches sort first. BM25 orders hits within each phrase-match tier, with document
row ID breaking ties. For `more than`, both track titles in the diagram match,
and the contiguous phrase puts `More Than You Know` first. [`SQLiteSearch`](../../Airmedy/Infrastructure/SQLite/SQLiteSearch.swift)

`SearchService` deduplicates by type and entity ID and restores each type's
rank order after loading the current records. If a track disappears between the
index lookup and the record load, the service skips that ID. The view displays
nonempty groups in the order tracks, albums, artists, playlists, composers.
Selecting a track sends the ranked track IDs to playback with that track as the
start. A playlist card uses its artwork override when present, otherwise it
uses artwork from up to the first four preview tracks. For example, if the
`Blue Mix` preview fails to load and the playlist has no artwork override, the
card stays in the results with a playlist icon. [`SearchService`](../../Airmedy/Application/Search/SearchService.swift) ·
[`PlaylistService`](../../Airmedy/Application/Playlists/PlaylistService.swift) ·
[`SearchView`](../../Airmedy/Presentation/Search/SearchView.swift)

## Superseded requests and refreshes

- Each input edit cancels the previous task and increments the request version.
  A response or error can update the model only while its version is current and
  its task is active. If `slow` finishes after `latest`, the model keeps the
  `latest` results. A whitespace-only edit clears the results and returns to the
  search prompt immediately. [`SearchModel`](../../Airmedy/Presentation/Search/SearchModel.swift) ·
  [Stale-response test](../../AirmedyTests/SearchTests.swift)
- While Search is mounted, it refreshes the current nonblank query on an idle
  `.complete` library snapshot, a playlist change, or a favorite change. A
  refresh supersedes pending work and fetches immediately without setting
  `loading` to `true`. For example, renaming `Road Trip` to `Night Drive` keeps
  the old `road` results visible until the refreshed response replaces them
  with the no-results state. If Favorites appears in the results, favoriting a
  track can change its mosaic while the searchable text stays the same.
  [`SearchView`](../../Airmedy/Presentation/Search/SearchView.swift) ·
  [`SearchModel`](../../Airmedy/Presentation/Search/SearchModel.swift)
- A failed current request clears the results and shows an error with Retry.
  For example, if storage closes during a lookup, Retry fetches the same query
  again. Cancellation and superseded failures leave the newer state alone.
  [`SearchModel`](../../Airmedy/Presentation/Search/SearchModel.swift) ·
  [`SearchView`](../../Airmedy/Presentation/Search/SearchView.swift)

## Index updates and rebuilds

Migration 7 creates `search_documents`, keyed by `(doc_type, entity_id)`, and
the external-content FTS5 table `search_index`. Triggers mirror document
inserts, updates, and deletes in FTS5. Track imports and explicit metadata edits
write their search documents in the same transaction as the library records.
Playlist creation and searchable text edits do the same, including accepted
mobile playlist creates and updates. Entity deletion triggers remove the
corresponding documents, including entities deleted during orphan cleanup.
For example, importing `Song` by `Singer` on `Record` makes `singer` match
the track, album, and artist. Reconciling its file away removes those hits if
the related album and artist become orphaned. [Index migration](../../Airmedy/Infrastructure/SQLite/Migrations/SQLiteMigration+V007SearchIndex.swift) ·
[Library writes](../../Airmedy/Infrastructure/SQLite/SQLiteStore.swift) ·
[Playlist writes](../../Airmedy/Infrastructure/SQLite/SQLitePlaylists.swift) ·
[Mobile playlist writes](../../Airmedy/Infrastructure/SQLite/SQLiteMobileSync.swift)

On startup, `LibraryService` schedules a background rebuild when the library
contains tracks and the document count is zero. **Optimize Search** in Library
settings requests a foreground rebuild and shares the sync job's busy guard.
The store replaces the documents from current library and playlist rows and runs
FTS5 optimization in one transaction. For example, an upgraded library with
`Bohemian Rhapsody` and no search documents regains its `queen` hits after
the rebuild. Cancellation observed before commit rolls the transaction back,
preserving the previous index. The library snapshot reports `.cancelled` on
cancellation and `.failed` on error. [`LibraryService`](../../Airmedy/Application/Library/LibraryService.swift) ·
[Optimize Search action](../../Airmedy/Presentation/Settings/LibraryFoldersSection.swift) ·
[`SQLiteSearch`](../../Airmedy/Infrastructure/SQLite/SQLiteSearch.swift) ·
[Transaction handling](../../Airmedy/Infrastructure/SQLite/SQLiteConnection.swift)

## Verification

- [`SearchTests`](../../AirmedyTests/SearchTests.swift) exercises temporary
  SQLite databases for query parsing and ranking, document maintenance, and
  rebuild rollback. It also covers entity resolution, the playlist preview cap,
  and refresh, failure, and superseded responses in `SearchModel`.
- [`testSearchFocusesInputEachTimeItOpens`](../../AirmedyUITests/AirmedyUITests.swift)
  exercises sidebar entry, Command-F, and typing on re-entry with isolated
  preferences. For a change to search performance, use a representative large
  library and record query and rebuild behavior alongside library size and
  hardware. [Verification guide](../../.agents/skills/airmedy-verify/references/VERIFICATION.md)
