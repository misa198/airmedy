# macOS App Architecture

Airmedy is a SwiftUI and AppKit music player with one app-scoped playback service
and one SQLite store. The main window, mini player, tray, and macOS media controls
operate on the same queue and transport. The app assembles the services and native
adapters at launch and keeps them alive across window changes.
[AirmedyApp](../../Airmedy/AirmedyApp.swift) ·
[AppBootstrap](../../Airmedy/App/AppBootstrap.swift)

## Source dependencies and ports

```mermaid
flowchart LR
    P["Presentation<br/>PlaybackModel"] -->|"calls inbound API"| A["Application<br/>PlaybackService and ports"]
    A -->|"uses domain rules"| D["Domain<br/>PlaybackQueue and Track"]
    I["Infrastructure<br/>SFBAudioOutput and SQLiteStore"] -->|"implements PlaybackAudio and PlaybackRepository"| A
    I -->|"maps native data to domain types"| D
```

The arrows show source dependencies. `PlaybackService` accepts commands through
its public methods and owns the live queue and transport. `PlaybackQueue` owns
original order, active order, selection, shuffle, and repeat rules. The service
calls the injected `PlaybackAudio` and `PlaybackRepository` ports at runtime.
`SFBAudioOutput` owns the native graph and file access scopes. `SQLiteStore` maps
database rows to tracks and stores playback settings and the saved queue.
[PlaybackService](../../Airmedy/Application/Playback/PlaybackService.swift) ·
[PlaybackQueue](../../Airmedy/Domain/Playback/PlaybackQueue.swift) ·
[Playback ports](../../Airmedy/Application/Playback/PlaybackPorts.swift) ·
[SFBAudioOutput](../../Airmedy/Infrastructure/Audio/SFBAudioOutput.swift) ·
[SQLite playback adapter](../../Airmedy/Infrastructure/SQLite/SQLitePlayback.swift) ·
[Player audio node architecture](../player/README.md#audio-node-architecture)

## Play from the library table

Double-clicking a row in the library table submits the displayed track IDs in
table order and the selected track ID. The service resolves the IDs, keeps the
selected track within the queue's size limit, and checks for an accessible folder
before loading the file. This sequence follows a successful load and start.
[TrackTableViewport](../../Airmedy/Presentation/Playback/TrackTableViewport.swift) ·
[TrackTable](../../Airmedy/Presentation/Playback/TrackTable.swift) ·
[PlaybackModel](../../Airmedy/Presentation/Playback/PlaybackModel.swift) ·
[PlaybackService](../../Airmedy/Application/Playback/PlaybackService.swift)

```mermaid
sequenceDiagram
    autonumber
    actor Listener
    participant Table as Library TrackTable
    participant Model as Window PlaybackModel
    participant Player as PlaybackService
    participant Store as PlaybackRepository / SQLiteStore
    participant Audio as PlaybackAudio / SFBAudioOutput
    participant Engine as AudioEngineGraph
    Listener->>Table: Double-click a track
    Table->>Model: playTableTracks(ids, start)
    Model->>Player: playTracks(ids, start)
    Player->>Store: Resolve track IDs
    Store-->>Player: Tracks in table order
    Player->>Player: Replace PlaybackQueue and select track
    Player->>Store: Resolve accessible folder for the file
    Store-->>Player: Folder and access bookmark
    Player->>Audio: Load file with folder access
    Audio->>Engine: Load decoder
    Player->>Audio: Apply playback gain and play
    Audio->>Engine: Start playback
    Note over Player,Audio: Prepare the next track when available
    Player-->>Model: Yield PlaybackSnapshot on updates stream
    par UI subscription
        Model-->>Table: Update current row and playing indicator
    and Persistence
        Player->>Store: Save queue, selection, position and settings
    end
```

Each subscriber receives the current snapshot on subscription and later updates
from the same service. The main-window model derives the active row from the
snapshot. The app-level model receives the same playback state for the mini
player and tray. The service publishes before awaiting the save, so a visible
playing state can precede persistence. The initiating model surfaces errors
thrown by the command.
[PlaybackService](../../Airmedy/Application/Playback/PlaybackService.swift) ·
[PlaybackModel](../../Airmedy/Presentation/Playback/PlaybackModel.swift) ·
[AudioEngineGraph](../../Airmedy/Infrastructure/Audio/AudioEngineGraph.swift)

## App and window ownership

| Owner | Lifetime and state |
| --- | --- |
| [AirmedyApp](../../Airmedy/AirmedyApp.swift) | Creates the store and bootstrap. Holds shared appearance and the app-level `PlaybackModel` used by the mini player, tray, and Playback menu. |
| [AppBootstrap](../../Airmedy/App/AppBootstrap.swift) | Wires one `SQLiteStore` into the repository ports and one `SFBAudioOutput` into `PlaybackService`. Owns the app-scoped library, playlists, search, analysis, analytics, listening recorder, lyrics and plugins, Last.fm, pairing, and mobile sync services. |
| [ContentView](../../Airmedy/Presentation/Layout/ContentView.swift) | Owns the main window's layout and its own `PlaybackModel`. The model subscribes on appearance and cancels its subscriptions and artwork work on disappearance. Both models use the same playback service. |
| [AppLifecycle](../../Airmedy/App/AppLifecycle.swift) | Handles macOS launch, reopen, external URLs, and termination. Starts the [tray controller](../../Airmedy/Presentation/Tray/TrayController.swift), which starts the app-level playback model. |

On startup, the bootstrap opens and migrates the store before starting the
listening recorder, analysis, playback, and library services. The main window
shows a loading view until startup reaches `.ready`, or a retry view on a
startup error. Last.fm session restoration runs in a separate task. Mobile sync
startup failures are logged and the app can still reach `.ready`.
[AppBootstrap](../../Airmedy/App/AppBootstrap.swift) ·
[SQLiteStore](../../Airmedy/Infrastructure/SQLite/SQLiteStore.swift) ·
[AirmedyApp](../../Airmedy/AirmedyApp.swift)

## Closing a window and quitting

Closing the last window leaves the app running. The main window drops its
playback subscription, while the bootstrap keeps the queue, transport, and
storage alive. The tray can reopen the main window, whose model receives the
current snapshot when it subscribes again. Switching to the mini player also
dismisses the main window while playback continues.
[AppLifecycle](../../Airmedy/App/AppLifecycle.swift) ·
[AirmedyApp](../../Airmedy/AirmedyApp.swift) ·
[ContentView](../../Airmedy/Presentation/Layout/ContentView.swift)

1. On Quit, `AppLifecycle` returns `.terminateLater` while it awaits bootstrap
   shutdown. The bootstrap cancels and awaits startup, shuts down Last.fm and
   awaits its startup task, then stops pairing, mobile sync, and the library.
   [AppLifecycle](../../Airmedy/App/AppLifecycle.swift) ·
   [AppBootstrap](../../Airmedy/App/AppBootstrap.swift)
2. Playback samples the current audio position and saves playback state. It
   then stops its timers and overlap, submits the final listening effects,
   closes audio, releases the sleep assertion, and finishes its snapshot streams.
   [PlaybackService](../../Airmedy/Application/Playback/PlaybackService.swift)
3. The listening recorder finishes its input stream and awaits the worker
   draining queued writes. The bootstrap shuts down playlists and analysis,
   closes SQLite, and finishes the file log. The lifecycle then stops the tray
   and replies to macOS to complete termination.
   [ListeningRecorder](../../Airmedy/Application/Listening/ListeningRecorder.swift) ·
   [AppBootstrap](../../Airmedy/App/AppBootstrap.swift) ·
   [AppLifecycle](../../Airmedy/App/AppLifecycle.swift)

If the playback save throws during shutdown, the later drain and store-close
steps are skipped on that attempt. The lifecycle presents an error and replies
to macOS to cancel termination.
[PlaybackService](../../Airmedy/Application/Playback/PlaybackService.swift) ·
[AppBootstrap](../../Airmedy/App/AppBootstrap.swift) ·
[AppLifecycle](../../Airmedy/App/AppLifecycle.swift)

## Verification

- `PlaybackQueueTests` covers queue order and selection rules.
  `PlaybackPersistenceTests` exercises snapshot publication with a fake audio port
  and playback state persistence in temporary SQLite databases.
  [PlaybackQueueTests](../../AirmedyTests/PlaybackQueueTests.swift) ·
  [PlaybackPersistenceTests](../../AirmedyTests/PlaybackPersistenceTests.swift)
- `ListeningTests` covers recorder drain with a fake repository and listening
  persistence with SQLite. The UI tests exercise Playback menu commands and
  mini-player open, close, and reopen.
  [ListeningTests](../../AirmedyTests/ListeningTests.swift) ·
  [AirmedyUITests](../../AirmedyUITests/AirmedyUITests.swift)
- For lifecycle changes, play a local track through native audio, close and
  reopen the main window, use the tray and media keys, then quit and relaunch
  to check saved playback state and the final listening record.
  [Verification guide](../../.agents/skills/airmedy-verify/references/VERIFICATION.md#architecture-and-lifecycle-review)
