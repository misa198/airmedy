# macOS Database

`SQLiteStore` is the app-scoped actor that owns the native SQLite connection.
`AppBootstrap` injects the same store into the repository ports used by library,
playback, listening, and other services. The store maps SQLite rows to app types
and keeps database access behind those ports.
[SQLiteStore](../../Airmedy/Infrastructure/SQLite/SQLiteStore.swift) ·
[AppBootstrap](../../Airmedy/App/AppBootstrap.swift)

## Location and directory move

The default path is under the current user's Application Support directory.
[SQLiteStore](../../Airmedy/Infrastructure/SQLite/SQLiteStore.swift)

| Build | Database path |
| --- | --- |
| Release | `~/Library/Application Support/misa198.airmedy/airmedy-native.sqlite` |
| Debug | `~/Library/Application Support/misa198.airmedy-dev/airmedy-native.sqlite` |

On default-path Release startup, the app moves the entire older `AirmedyNative`
directory to `misa198.airmedy` before creating the destination or starting the
file log. This preserves the database and sibling files such as artwork. If both
directories exist, startup fails and leaves both in place. Debug startup and
explicit database URLs skip the move. Hosted tests use temporary database paths.
[SQLiteStore](../../Airmedy/Infrastructure/SQLite/SQLiteStore.swift) ·
[AppBootstrap](../../Airmedy/App/AppBootstrap.swift) ·
[AirmedyApp](../../Airmedy/AirmedyApp.swift)

## Startup and recovery

```mermaid
flowchart LR
    Start["Launch or Retry"] --> Path{"Prepare database path?"}
    Path -->|Ready| Open{"Open SQLite?"}
    Open -->|Opened| Migration{"Validate and migrate?"}
    Migration -->|Committed| WAL{"Configure WAL?"}
    WAL -->|Configured| Install["Install connection and start services"]
    Path -->|Error| Failure["Show error and Retry"]
    Open -->|Error| Failure
    Migration -->|Error| Failure
    WAL -->|Error| Failure
    Failure -->|Retry| Start
```

The connection enables foreign keys and a five-second busy timeout when it
opens. The store verifies write-ahead logging (WAL) and sets `synchronous = NORMAL`
after the migration transaction. Only after those steps and a cancellation check
does the store retain the connection. Repository access while closed throws
`LibraryError.storageClosed`. The main library window becomes available after
bootstrap reaches `.ready`.
[SQLiteConnection](../../Airmedy/Infrastructure/SQLite/SQLiteConnection.swift) ·
[SQLiteStore](../../Airmedy/Infrastructure/SQLite/SQLiteStore.swift) ·
[AirmedyApp](../../Airmedy/AirmedyApp.swift)

On a path, open, or upgrade error, the main window displays the error details
and a Retry button. Startup preserves the library file and performs no automatic
reset. After the underlying issue is resolved, Retry reruns startup with the
same store and path. An unsupported schema history requires an app build that
supports it. An error after the migration commits, such as failure to enable
WAL, leaves the committed schema in place. Retry reads the ledger and resumes
from that version. The earlier directory move also survives a later failure.
[AppBootstrap](../../Airmedy/App/AppBootstrap.swift) ·
[StorageStartupView](../../Airmedy/Presentation/Startup/StorageStartupView.swift) ·
[SQLiteStore](../../Airmedy/Infrastructure/SQLite/SQLiteStore.swift) ·
[SQLiteMigrations](../../Airmedy/Infrastructure/SQLite/SQLiteMigrations.swift)

## Native identity and migration transaction

- A new database with no schema objects and an unset `application_id` receives
  the native ID `0x414D4E41`. Existing files must carry that ID and have a
  `schema_migrations` ledger with a nonempty, consecutive prefix of the compiled
  versions. Unmarked legacy Desktop databases, missing or gapped history, and
  versions newer than the app are rejected before configuring WAL.
  [Migration runner](../../Airmedy/Infrastructure/SQLite/SQLiteMigrations.swift)
- Append each new version to the native migration list in order. One
  `BEGIN IMMEDIATE` transaction covers identity, all pending migration scripts,
  and their ledger rows. When migrations run, `foreign_key_check` must pass
  before commit. An error or cancellation before commit rolls back the pending
  upgrade together. A failed first migration also rolls back the native ID.
  [Migration runner](../../Airmedy/Infrastructure/SQLite/SQLiteMigrations.swift) ·
  [Transaction helper](../../Airmedy/Infrastructure/SQLite/SQLiteConnection.swift) ·
  [Initial schema](../../Airmedy/Infrastructure/SQLite/Migrations/SQLiteMigration%2BV001NativeStorage.swift)

In the rollback fixture, version 3 adds a column and updates an existing row,
then version 4 fails. The added column and row update both roll back, and the
migration ledger still contains only versions 1 and 2. Retrying with a working
version 4 applies both pending migrations.
[SQLiteTests](../../AirmedyTests/SQLiteTests.swift)

## Track identity and import commits

During a folder scan, `LibraryService` extracts tags and calls
`LibraryRepository.persist` with a normalized track import. `SQLiteStore` uses
the unique file path to match an existing row and preserves its library ID on
update. Other features use that ID for playlist membership and playback queue
references. Each track import commits the catalog rows, relationships, and
search index changes together. Cancellation before that commit rolls back the
in-flight import. Earlier imports remain committed, and the service refreshes
its library snapshot after cancellation.
[LibraryService](../../Airmedy/Application/Library/LibraryService.swift) ·
[SQLiteStore](../../Airmedy/Infrastructure/SQLite/SQLiteStore.swift) ·
[Search index adapter](../../Airmedy/Infrastructure/SQLite/SQLiteSearch.swift)

## Store lifetime

Closing the main window leaves the store open. On Quit, bootstrap shuts down
library and playback, drains the listening recorder including the final span,
shuts down playlists and analysis, then closes SQLite. If saving playback state
throws, macOS termination is cancelled and that shutdown attempt skips the
drain and close steps.
[AppBootstrap](../../Airmedy/App/AppBootstrap.swift) ·
[AppLifecycle](../../Airmedy/App/AppLifecycle.swift) ·
[PlaybackService](../../Airmedy/Application/Playback/PlaybackService.swift)

## Verification

- `SQLiteTests` uses temporary databases to cover fresh open and reopen,
  idempotent upgrade, rollback of a multi-step upgrade, rejection of foreign or
  invalid histories, corrupt file preservation, and retry on the same store.
  It also checks directory relocation and destination conflicts.
  [SQLiteTests](../../AirmedyTests/SQLiteTests.swift)
- `LibraryServiceTests` covers import and reconciliation after reopen, and
  cancellation during a scan. `testQuitAfterStorageStartup` checks launch and
  Quit in an isolated UI test session. For changes to the recovery UI, reproduce
  a startup failure with an isolated database and verify Retry after repairing
  the cause.
  [LibraryServiceTests](../../AirmedyTests/LibraryServiceTests.swift) ·
  [AirmedyUITests](../../AirmedyUITests/AirmedyUITests.swift) ·
  [Verification guide](../../.agents/skills/airmedy-verify/references/VERIFICATION.md#match-checks-to-the-change)
