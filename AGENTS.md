# Airmedy — Agent Instructions

## Project scope

Airmedy is a macOS music player and library manager built with Swift and SwiftUI. The [mobile companion](mobile) is maintained in this repository. Follow its [agent instructions](mobile/AGENTS.md) when working in that subtree and verify interoperability when changing shared protocols.

Use the app's implementation, tests, and documented contracts to understand current behavior. Preserve established domain vocabulary, identities, and user-visible behavior unless the task changes them.

## Working in the repository

Read the relevant [feature catalog](catalog/) before changing a subsystem. Its pages describe ownership, behavior, invariants, and verification for each feature.

| Area                            | Where to start                                                                                                                             |
| ------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------ |
| App setup and lifecycle         | [AirmedyApp](Airmedy/AirmedyApp.swift), [AppBootstrap](Airmedy/App/AppBootstrap.swift), and [AppLifecycle](Airmedy/App/AppLifecycle.swift) |
| Feature behavior and UI         | [Domain](Airmedy/Domain), [Application](Airmedy/Application), and [Presentation](Airmedy/Presentation)                                     |
| Persistence and native adapters | [Infrastructure](Airmedy/Infrastructure) and local Swift [packages](Packages)                                                              |
| Localization and themes         | [String catalog](Airmedy/Resources/Localizable.xcstrings) and [shared theme](Airmedy/Presentation/Shared/Theme)                            |
| Test targets and fixtures       | [AirmedyTests](AirmedyTests), [AirmedyUITests](AirmedyUITests), and [library fixtures](AirmedyTests/LibraryFixtures.bundle)                |
| CI and distribution             | [macOS CI](.github/workflows/macos-ci.yml), [dependency setup](.github/actions/setup-macos/action.yml), and [release metadata](releases)   |

Use the shared [Airmedy scheme](Airmedy.xcodeproj/xcshareddata/xcschemes/Airmedy.xcscheme) in [Airmedy.xcodeproj](Airmedy.xcodeproj). For a fresh checkout, prepare TagLib, Lua, analysis libraries, and SFBAudioEngine before resolving Swift packages. Follow the setup steps in the [verification guide](.agents/skills/airmedy-verify/references/VERIFICATION.md#commands). Check the effective deployment target, SDK, actor isolation, and target membership for the targets affected by the change.

## Domain concepts

- **Library.** A `Track` has a stable library ID, a local file path, and indexed metadata. Albums, artists, genres, and composers have their own identities and relationships. Use library IDs for catalog operations, playlist membership, and queue entries. [Library domain](Airmedy/Domain/Library)
- **Playlists and Favorites.** Manual playlists store ordered membership. Smart playlists use rules with live results or a saved snapshot. Favorites is a system playlist whose membership comes from the track's favorite flag. [Playlist domain](Airmedy/Domain/Playlists)
- **Playback queue.** The queue tracks original order, active order, current selection, shuffle, and repeat. One app-scoped playback service owns the queue and transport across the main window, mini player, and tray. [Playback queue](Airmedy/Domain/Playback/PlaybackQueue.swift)
- **Listening and analysis.** A listening session records a continuous span of audible listening. A playback attempt survives pause and resume and records the outcome used by listening analytics. Audio analysis derives track properties used by features such as Mood Radio. [Listening domain](Airmedy/Domain/Listening/Listening.swift) · [Analysis domain](Airmedy/Domain/Analysis)
- **Lyrics.** Embedded tags, local sidecars, and providers supply lyrics. The lyrics service resolves sources using the user's preferences, and timed lyrics follow playback position. [Lyrics service](Airmedy/Application/Lyrics/LyricsService.swift)
- **Pairing and sync.** Pairing establishes a trusted device identity. Library sync uses that identity to authorize a transfer scoped to the whole library or selected playlists. [Mobile sync domain](Airmedy/Domain/MobileSync)

## Architecture

### Domain-Driven Design (DDD)

- Use the ubiquitous language from the domain model in code, tests, and documentation. Preserve the meaning of terms such as `Track`, `Playlist`, `PlaybackQueue`, and `ListeningSession` across features.
- Model entities around their identities and value objects around their values. A `Track` is referenced by its ID across the library, playlists, and playback. `LexoRank` is a value that represents playlist position. [Track](Airmedy/Domain/Library/Library.swift) · [LexoRank](Airmedy/Domain/Playlists/LexoRank.swift)
- Keep invariants with their owning domain types and policies. For example, `PlaybackQueue` maintains queue order and selection, and `ListeningTracker` determines when listening qualifies as a play. Application services coordinate these rules and effects across ports. Introduce an aggregate only when related state needs a shared consistency boundary. [PlaybackQueue](Airmedy/Domain/Playback/PlaybackQueue.swift) · [ListeningTracker](Airmedy/Domain/Listening/Listening.swift)

### Hexagonal Architecture (Ports & Adapters)

- **Inbound ports** are application use-case APIs. Driving adapters such as presentation models and macOS commands invoke them. For example, `PlaybackModel` invokes `PlaybackService` and observes its snapshots. Existing service APIs can serve as inbound ports directly.
- **Outbound ports** describe capabilities needed by the domain or a use case. Define the contract in the owning inner layer and inject the implementation. For example, `PlaybackService` uses the `PlaybackAudio` port implemented by `SFBAudioOutput`. `PlaylistRepository` is a domain port implemented by `SQLiteStore`. [Playback ports](Airmedy/Application/Playback/PlaybackPorts.swift) · [SQLite playlist adapter](Airmedy/Infrastructure/SQLite/SQLitePlaylists.swift)
- Map platform types, database rows, and wire payloads at their boundaries. Keep port signatures in domain or application terms and pass test implementations through the same contracts.

### Clean Architecture and ownership

Source dependencies point inward through `Presentation → Application → Domain`. Infrastructure depends on Domain and may depend on Application for the ports it implements. Only the composition root assembles all layers. The application can call an outer adapter at runtime through an inner port while the source dependency still points inward.

- **Domain** owns business types, identities, and rules such as queue ordering and listening thresholds. Keep it independent of outer layers, UI, observation, database, audio, network, and persistence frameworks.
- **Application** owns use-case orchestration and shared behavior. Services execute domain policies and coordinate persistence, files, audio, and external integrations through injected ports.
- **Presentation** owns interaction and display state. SwiftUI screens and AppKit components send user intent to application operations and render the resulting state. Keep persistence and audio-engine control behind application APIs.
- **Infrastructure** implements ports, translates storage, wire, and platform types, and validates inputs at the boundary. SQLite, TagLib, SFBAudioEngine, and network adapters live here.
- **Composition and lifetime** are wired through `AirmedyApp` and `AppBootstrap` using constructor injection. Share application services across windows and keep window-specific state with the window. Closing a window preserves playback. `AppLifecycle` coordinates app shutdown, and `AppBootstrap` drains pending listening writes before closing storage.

### Flows to follow

- **Playback.** UI actions go through `PlaybackModel` to the `PlaybackService` actor. The service applies queue rules, commands the audio adapter through its port, persists playback state through the repository, and publishes snapshots. [Playback model](Airmedy/Presentation/Playback/PlaybackModel.swift) · [Playback service](Airmedy/Application/Playback/PlaybackService.swift) · [Audio adapter](Airmedy/Infrastructure/Audio/SFBAudioOutput.swift)
- **Library import.** `LibraryService` scans authorized folders through the file port, reads tags through the metadata extractor, and passes normalized imports to the repository. `SQLiteStore` persists the catalog and search-index updates together. Committed library changes can trigger analysis and reconcile deleted tracks with playback. [Library service](Airmedy/Application/Library/LibraryService.swift) · [SQLite store](Airmedy/Infrastructure/SQLite/SQLiteStore.swift)

## Implementation

- Trace affected callers, ports, tests, fixtures, configuration, resources, and Xcode target membership. Prefer the smallest complete change using existing patterns and platform APIs.
- Keep blocking I/O, scanning, decoding, indexing, and analysis off the main actor. Give each task, observer, stream, timer, and native handle an owner and a cleanup path. Respect cancellation and discard stale results. Resolve actor-isolation issues at the ownership boundary and avoid blanket concurrency escape hatches.
- Write to music files only after an explicit user Save Metadata action. Preserve user data through transactional [SQLite migrations](Airmedy/Infrastructure/SQLite/Migrations) and test upgrades from supported versions. On a storage error, retain the library and surface a recoverable failure. Use temporary databases and controlled fixtures for data tests.
- Validate file access and untrusted input in adapters. Keep credentials behind their dedicated stores. Last.fm sessions use Keychain, and the mobile pairing key uses a permission-restricted file managed by its adapter. Keep credentials out of logs and arbitrary local paths out of LAN APIs. [Pairing key store](Airmedy/Infrastructure/MobileSync/FilePairingKeyStore.swift)
- For changes to pairing or sync, trace the app's [protocol contracts](Airmedy/Application/MobileSync) and mobile callers together. Preserve compatibility with supported clients and cover authorization failure, revocation, and interrupted or retried transfers where relevant.
- Preserve unrelated and untracked user files. Commit and publish only on request. Explain any signing or deployment setting change required by the task.

## macOS presentation

- Use semantic theme tokens, localized strings, accessible controls, and stable identity. Preserve supported themes and locales. Check keyboard focus and shortcuts when changing navigation, menus, or controls.
- For large library surfaces with rich rows or cards, reuse [VirtualTable](Airmedy/Presentation/Shared/VirtualTable.swift) or [VirtualGrid](Airmedy/Presentation/Shared/VirtualGrid.swift) with reusable native AppKit cells. Keep SwiftUI at the screen boundary. Cancel pending artwork work on reuse and apply results only while the cell still represents the same item.
- Use [AppModal](Airmedy/Presentation/Shared/Modal/AppModal.swift) for app-owned modals. Align the title, body, and counters to the leading edge and actions to the trailing edge. Use an opaque semantic surface and center indeterminate spinners explicitly. Style Cancel as a neutral secondary action and apply primary styling explicitly to affirmative actions. Keep macOS layout for native alerts and file panels.

## Verification and documentation

- Use [airmedy-verify](.agents/skills/airmedy-verify/SKILL.md) and follow the [verification guide](.agents/skills/airmedy-verify/references/VERIFICATION.md) for setup, commands, and evidence. Add focused tests for non-trivial behavior and bug fixes, including relevant failure and cancellation cases.
- Choose the smallest set of checks that covers the change and run them after implementation. Use `-only-testing:<target>/<suite>` for focused XCTest runs. Use `AIRMEDY_UI_TEST_PREFERENCES` with a unique suite for UI journeys that exercise persisted state. Documentation-only changes need reference and whitespace checks. Follow the [test budget](.agents/skills/airmedy-verify/references/VERIFICATION.md#test-budget-and-stop-rules), including the single targeted retry after a concrete fix.
- Verify playback changes with the native engine and relevant output hardware. Verify protocol changes with a supported mobile client and check large-library performance with a representative fixture when the affected path warrants it.
- Report what changed, checks actually run, failures or blockers, and relevant manual, hardware, or interoperability checks still outstanding. Distinguish test doubles from native integration and real-device evidence.
- Maintain the [feature catalog](catalog/) in English as an operational contract. Update the relevant pages in the same change when a new feature or an update introduces or changes feature behavior, business rules, invariants, ownership, setup, persistence, protocols, or lifecycle. Add a page if a new subsystem has no relevant entry.
- Leave the catalog as-is for fixes that restore already documented behavior and for refactors, formatting, or cosmetic changes that preserve the documented contract.
