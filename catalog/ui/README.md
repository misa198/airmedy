# macOS UI

Airmedy composes its main window, mini player, and menu bar tray in SwiftUI. AppKit owns the native mini player window and tray, and supplies the reusable tables and grids inside SwiftUI screens. Each surface owns its layout and interaction state. `PlaybackService` owns the queue and transport across all surfaces. See [app architecture](../architecture/README.md) and the [player contract](../player/README.md#queue-commands-and-shared-state).

## Surface ownership

```mermaid
flowchart LR
    App["AirmedyApp"] --> Main["Main SwiftUI Window"]
    Main --> Content["ContentView"]
    Content --> Layout["MainLayoutState"]
    Content --> Native["VirtualTable and VirtualGrid"]
    Content --> MainModel["Main-window PlaybackModel"]
    App --> Mini["MiniPlayerController"]
    App --> Tray["TrayController"]
    App --> Commands["PlaybackCommands"]
    Mini --> MiniView["NSWindow hosts MiniPlayerView"]
    Tray --> TrayView["NSStatusItem and NSPanel hosting TrayPanelView"]
    MiniView --> AppModel["App-scoped PlaybackModel"]
    TrayView --> AppModel
    Commands --> AppModel
    MainModel <-->|"Commands and snapshots"| Service["PlaybackService"]
    AppModel <-->|"Commands and snapshots"| Service
```

| Surface | Ownership and observable behavior |
| --- | --- |
| Main window | `AirmedyApp` declares a single SwiftUI `Window` with ID `main`. The minimum content size is 1,000 × 768 pt, so the window can be resized to fit a portrait display with a 1,080 pt wide visible area. `ContentView` owns `MainLayoutState`, the footer, navigation, and drawers. Selecting Lyrics while Queue is open replaces the active drawer. Fullscreen player panel selection is separate and resets when the fullscreen player opens. [AirmedyApp](../../Airmedy/AirmedyApp.swift) · [ContentView](../../Airmedy/Presentation/Layout/ContentView.swift) · [MainLayoutState](../../Airmedy/Presentation/Layout/MainLayoutState.swift) |
| Mini player | `MiniPlayerController` owns the `NSWindow`, hosting view, resizing, pinning, and saved placement. The main window's mini player action shows that window and dismisses `main`. Closing the mini player tears down its window and calls back to reopen `main`. If its saved display is disconnected, the window centers in the primary display's visible area. [AirmedyApp](../../Airmedy/AirmedyApp.swift) · [MiniPlayerController](../../Airmedy/Presentation/MiniPlayer/MiniPlayerWindow.swift) · [MiniPlayerLayout](../../Airmedy/Presentation/MiniPlayer/MiniPlayerLayout.swift) |
| Tray | `TrayController` owns the `NSStatusItem`, native menu, and nonactivating `NSPanel` hosting `TrayPanelView`. Left-click toggles the panel. Right-click or Control-click opens the Show Airmedy and Quit menu. Show Airmedy restores or raises an eligible player window, including the mini player, and opens `main` if none exists. [TrayController](../../Airmedy/Presentation/Tray/TrayController.swift) · [TrayPanelView](../../Airmedy/Presentation/Tray/TrayPanelView.swift) |

Settings commands use the focused scene's `MainLayoutState` when available. With the main window closed, pressing `⌘,` records a pending General request and opens `main`. `ContentView` consumes the request on appearance, so Settings opens inside the main window. Playback menu commands use the app-scoped model and become enabled when storage is ready. [AirmedyApp](../../Airmedy/AirmedyApp.swift) · [ContentView](../../Airmedy/Presentation/Layout/ContentView.swift)

General opens with Behavior. Turning on Start at login registers Airmedy with macOS so it opens on subsequent logins. macOS owns registration and approval. When approval is required, the row links to Login Items in System Settings and refreshes when Airmedy becomes active. Turning the switch off unregisters Airmedy. Check for updates automatically controls Sparkle's saved scheduling preference and is disabled when the updater is unavailable. [GeneralSettingsView](../../Airmedy/Presentation/Settings/GeneralSettingsView.swift) · [AppUpdates](../../Airmedy/Presentation/Settings/AppUpdates.swift)

About displays the installed app version and links to the GitHub repository, app license, and third-party licenses in `NOTICES`. Sponsor opens the Airmedy sponsorship page in the default browser. Open Application Data Folder opens the directory selected by bootstrap in Finder. For example, a Debug build using the default storage location opens `~/Library/Application Support/misa198.airmedy-dev`. [AboutSettingsView](../../Airmedy/Presentation/Settings/AboutSettingsView.swift) · [AppBootstrap](../../Airmedy/App/AppBootstrap.swift)

Right-click the mini player's controls in normal or compact mode to open the current track's menu. That menu and the Up Next track menu omit Track Info, Find Lyrics, Go to Album, Go to Artist, and Edit Metadata. For example, right-clicking the play/pause button shows Refresh Lyrics and Show in Finder. The main window's queue offers all five actions. [MiniPlayerView](../../Airmedy/Presentation/MiniPlayer/MiniPlayerView.swift) · [QueueDrawer](../../Airmedy/Presentation/Playback/QueueDrawer.swift) · [TrackContextMenu](../../Airmedy/Presentation/Playback/TrackContextMenu.swift)

`AppAppearance` supplies the theme palette and locale to the main and mini player hosts. Native library views take appearance and cell configuration from their SwiftUI callers. The tray resolves its icon and panel themes from tray preferences and takes its language from app appearance. For example, changing the app language updates the main player footer and the tray's Show Airmedy label while the tray retains its configured theme. [AppAppearance](../../Airmedy/Presentation/Shared/Theme/ThemePalette.swift) · [AlbumsView](../../Airmedy/Presentation/Library/AlbumsView.swift) · [TrayController](../../Airmedy/Presentation/Tray/TrayController.swift)

## Pause from the tray while the mini player is open

The mini player and tray share the app-scoped `PlaybackModel`, whose observation starts in `TrayController.start()`. Hiding the status item or panel leaves that observation active. The main window creates a second `PlaybackModel` for its view state. It starts observing on appearance and cancels its subscriptions and pending artwork work on disappearance. Each new `PlaybackService.updates()` subscriber immediately receives the current snapshot. [TrayController](../../Airmedy/Presentation/Tray/TrayController.swift) · [ContentView](../../Airmedy/Presentation/Layout/ContentView.swift) · [PlaybackModel](../../Airmedy/Presentation/Playback/PlaybackModel.swift) · [PlaybackService](../../Airmedy/Application/Playback/PlaybackService.swift)

```mermaid
sequenceDiagram
    actor Listener
    participant Tray as TrayPanelView
    participant AppModel as App-scoped PlaybackModel
    participant Service as PlaybackService
    participant Mini as MiniPlayerView
    participant Main as Main-window PlaybackModel
    autonumber
    Listener->>Tray: Click Pause while a track is playing
    Tray->>AppModel: toggle()
    AppModel->>Service: toggle()
    Service->>Service: Pause current playback
    Service-->>AppModel: Publish paused snapshot
    AppModel-->>Tray: Show Play control
    AppModel-->>Mini: Show Play control
    Listener->>Mini: Close mini player
    Note over Mini,Main: Mini player close callback reopens main
    Main->>Service: Subscribe with updates()
    Service-->>Main: Yield current paused snapshot
    Note over Main: Footer shows the same track paused
```

Closing the last window leaves the app, tray, and transport running. Quit uses `AppLifecycle` to await `AppBootstrap.shutdown()`, which shuts down playback and drains listening writes before closing SQLite. If shutdown throws, the delegate presents an alert and declines termination. [AppLifecycle](../../Airmedy/App/AppLifecycle.swift) · [AppBootstrap](../../Airmedy/App/AppBootstrap.swift)

## Native library tables and grids

### When to use AppKit for scrolling

Use reusable AppKit cells for large, scrollable library surfaces with rich rows or cards, especially when each item has artwork, metadata, or its own controls. Use `VirtualTable` for rows such as Tracks, the Albums list, grouped album tracks, and the queue. Use `VirtualGrid` for card collections such as the Albums grid, Recently Added, and Playlists. Keep screen layout, filters, headers, and navigation in SwiftUI. [Repository instructions](../../AGENTS.md#macos-presentation) · [GroupedAlbumTracksView](../../Airmedy/Presentation/Library/GroupedAlbumTracksView.swift)

For example, in a large Albums grid, AppKit reuses card views as the user scrolls. Each reused card binds to its next album and cancels pending artwork work when it leaves the viewport. This limits view creation and image work during scrolling. Verify responsiveness with a representative library when changing the viewport or cell. [VirtualGrid](../../Airmedy/Presentation/Shared/VirtualGrid.swift) · [RecentlyAddedGridCell](../../Airmedy/Presentation/Library/RecentlyAddedGridCell.swift)

### Viewport contracts

SwiftUI screens supply display items, cell configuration, and actions. The viewport coordinators bind that input to reusable AppKit cells. Screen actions carry library IDs back through the appropriate presentation model or application service. For example, the Albums list opens an album by its ID on row activation, and the Albums grid wires its card's Play control to `PlaybackModel.playAlbum(album.id)`. [AlbumsView](../../Airmedy/Presentation/Library/AlbumsView.swift)

| Viewport | Contract and example |
| --- | --- |
| [`VirtualTable`](../../Airmedy/Presentation/Shared/VirtualTable.swift) | Wraps an `NSTableView` in an `NSScrollView`. The caller provides cell layout, configuration, and any header or column controls. The coordinator reconfigures available cells and reloads on changes to the sequence of item IDs, restoring selected rows by ID. If a selected track moves from the fifth row to the second during a reload, selection follows that track. The Tracks viewport and playback queue use this bridge. [TrackTableViewport](../../Airmedy/Presentation/Playback/TrackTableViewport.swift) · [QueueDrawer](../../Airmedy/Presentation/Playback/QueueDrawer.swift) |
| [`VirtualGrid`](../../Airmedy/Presentation/Shared/VirtualGrid.swift) | Wraps an adaptive `NSCollectionView`. It uses the SwiftUI destination width for card sizing, reloads when the item count changes, and reconfigures visible cards for same-count item or configuration changes. For example, filtering Albums to a different set of the same size updates visible card content and actions. Albums, Recently Added, and Playlists use this bridge. [AlbumsView](../../Airmedy/Presentation/Library/AlbumsView.swift) · [RecentlyAddedView](../../Airmedy/Presentation/Library/RecentlyAddedView.swift) · [PlaylistsView](../../Airmedy/Presentation/Playlists/PlaylistsView.swift) |

Keep native cell configuration tied to the current item. `VirtualGrid` invokes its end-display callback when a card leaves display or when the viewport dismantles with cards still visible. `RecentlyAddedGridCell` cancels artwork work, clears its old actions, and also runs that cleanup on reuse. When a card changes from album A to album B with a different artwork key, its loader clears the previous image and applies a completed image only if the request is still active and its key matches. If B's image is unavailable, the card keeps its fallback. Tracks rows likewise cancel pending artwork on reuse or a key change. [RecentlyAddedGridCell](../../Airmedy/Presentation/Library/RecentlyAddedGridCell.swift) · [TrackTableViewport](../../Airmedy/Presentation/Playback/TrackTableViewport.swift) · [Artwork cell reuse](../artwork/README.md#reusing-an-appkit-album-cell)

## Verification

- Use `testMainWindowStaysUniqueAndReopensAfterClosing`, `testMiniPlayerOpensClosesAndReopensWithoutTitleBar`, and `testPlaybackMenuControlsPlayer` for window and command routing. `testAlbumsOptionsUsesSharedMenuAndEnablesColumnsInListMode` and `testFullscreenQueueRestoresSelectionAfterRightClickMenuCloses` cover native viewport interactions. Use a unique `AIRMEDY_UI_TEST_PREFERENCES` suite for journeys that exercise persisted state. [AirmedyUITests](../../AirmedyUITests/AirmedyUITests.swift)
- `MiniPlayerTests` covers pinning and placement, including a disconnected display. `TrayTests` checks that Show Airmedy reveals an existing mini player without opening the main window. `AppearanceTests` covers persistence and system appearance changes. [MiniPlayerTests](../../AirmedyTests/MiniPlayerTests.swift) · [TrayTests](../../AirmedyTests/TrayTests.swift) · [AppearanceTests](../../AirmedyTests/AppearanceTests.swift)
- On macOS, exercise the tray-to-mini-player pause scenario, then close and reopen the main window while playback continues. When changing a native viewport, scroll a representative large library and check artwork reuse, keyboard focus, and accessible actions across appearance and language changes. [Verification guide](../../.agents/skills/airmedy-verify/references/VERIFICATION.md)
