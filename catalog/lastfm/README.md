# Last.fm

Airmedy for macOS sends Now Playing updates, scrobbles, and favorite changes
to Last.fm. The app-scoped `LastFmService` owns the account state and submission
worker. `ListeningTracker` decides when playback qualifies, `SQLiteStore`
owns the local library and listening history, and Keychain holds the account
session. Settings observes the service's account status.
[AppBootstrap](../../Airmedy/App/AppBootstrap.swift) ·
[LastFmService](../../Airmedy/Application/LastFm/LastFmService.swift) ·
[Settings](../../Airmedy/Presentation/Settings/IntegrationsSettingsView.swift)

## Ownership and data flow

```mermaid
flowchart LR
    Settings["LastFmSettingsModel"] -->|Connect and disconnect| Service["LastFmService"]
    Service -->|Account status| Settings
    Lifecycle["AppLifecycle"] -->|Browser callback| Service
    Tracker["ListeningTracker"] -->|Effects via PlaybackService| Recorder["ListeningRecorder"]
    Recorder -->|ScrobbleSink| Service
    Recorder -->|Local listening writes| SQLite["SQLiteStore"]
    Library["LibraryService"] -->|FavoriteChange| Service
    Service -->|LastFmTrackCatalog| SQLite
    Service -->|LastFmSessionStore| Keychain["KeychainLastFmSessionStore"]
    Service -->|LastFmAPI| HTTP["LastFmHTTPClient"]
    HTTP -->|HTTPS| LastFM["Last.fm"]
```

The listening recorder serializes local writes and forwards the network
effects through `ScrobbleSink`. For example, a qualifying tick queues a local
play count increment followed by a scrobble effect. The recorder attempts
the increment first and still forwards the next effect if that write fails.
A remote rejection leaves any successful local writes in place.
[ListeningTracker](../../Airmedy/Domain/Listening/Listening.swift) ·
[ListeningRecorder](../../Airmedy/Application/Listening/ListeningRecorder.swift) ·
[Last.fm ports](../../Airmedy/Application/LastFm/LastFmPorts.swift)

## Connect, restore, and disconnect

**Connect** in Settings → Integrations → Scrobbling opens the Last.fm
authorization page with the API key and `cb=airmedy%3A%2F%2Fauth`. The
`airmedy` URL scheme delivers the callback through `AppLifecycle`, including
when no window is open. While the browser is pending, the button can reopen
authorization. If macOS refuses to open the URL, Settings abandons that
authorization and returns to Connect.
[macOS setup](../../README.md) ·
[URL scheme](../../Airmedy/Info.plist) ·
[AppLifecycle](../../Airmedy/App/AppLifecycle.swift) ·
[Settings model](../../Airmedy/Presentation/Settings/LastFmSettingsModel.swift)

```mermaid
sequenceDiagram
    actor User
    participant Settings as Integrations Settings
    participant Service as LastFmService
    participant Browser as Browser and Last.fm authorization
    participant App as AppLifecycle
    participant API as LastFmHTTPClient
    participant Store as KeychainLastFmSessionStore
    autonumber
    User->>Settings: Select Connect
    Settings->>Service: Begin authorization
    Service->>API: Build authorization URL
    API-->>Service: Authorization URL
    Service-->>Settings: Authorizing and browser URL
    Settings->>Browser: Open URL
    User->>Browser: Approve access
    Browser->>App: Open airmedy://auth with token
    App->>Service: Handle callback
    alt Malformed token during authorization
        Service-->>Settings: Disconnected with callback failure
    else Valid token during authorization
        Service-->>Settings: Completing
        Service->>API: Exchange token with auth.getSession
        alt Exchange succeeds
            API-->>Service: Username and session key
            Service->>Store: Save session together with username
            alt Save succeeds
                Store-->>Service: Saved
                Service-->>Settings: Connected as the returned username
            else Save fails
                Store-->>Service: Keychain error
                Service-->>Settings: Disconnected with service failure
            end
        else Exchange fails
            API-->>Service: Exchange error
            Service-->>Settings: Disconnected with service failure
        end
    end
```

The service accepts a token only while `authorizing` in the current process.
The first `token` query value must contain 1–256 URL-unreserved ASCII
characters. For example, `airmedy://auth?token=abc123DEF-_x.y~` advances a
pending authorization to `completing`. Replaying that URL after connection has
no effect. `airmedy://auth?token=bad%20token` during authorization returns
Settings to `disconnected` with a callback error. A build missing either API
credential reports a configuration failure when Connect is selected.
[Callback handling](../../Airmedy/Application/LastFm/LastFmService.swift) ·
[Credential loading and session exchange](../../Airmedy/Infrastructure/LastFm/LastFmHTTPClient.swift)

The session becomes active after Keychain saves the username and key together
as one generic-password item. The macOS `/usr/bin/security` tool creates and
reads it, so replacing the app does not change the Keychain caller. The app
sends the credential to the tool over standard input. Other processes running
as the same user can also invoke the tool to read the item.

Its account is `session` and its service is the app bundle identifier plus
`.lastfm.cli` in Release or `.lastfm.cli.dev` in Debug. A bootstrap with an
explicit database URL uses `.lastfm.cli.test` in either build. Earlier native
items were created under the app's own identity and are left untouched. Users
with only an earlier item must connect once to create the new one.
For example, a session saved as `misa198.Airmedy.lastfm.cli` is restored in Release,
and Debug starts disconnected until it has its own session. Relaunching with
a saved session for `listener` restores **Connected as listener** independently
of library startup.
A Keychain read error leaves the account disconnected and surfaces a Settings
failure. An avatar lookup runs separately. If it fails or returns no HTTPS
image, the account stays connected with the default badge.
[KeychainLastFmSessionStore](../../Airmedy/Infrastructure/LastFm/KeychainLastFmSessionStore.swift) ·
[AppBootstrap](../../Airmedy/App/AppBootstrap.swift) ·
[LastFmService](../../Airmedy/Application/LastFm/LastFmService.swift)

**Disconnect** deletes the Keychain item before clearing the active session
and avatar. For example, if Keychain refuses deletion, Settings shows an
alert and the account stays connected. Successful deletion means a later
launch starts disconnected. Future submissions require an active session
when the worker handles them. An in-flight submission may finish with the
session it already captured.
[LastFmService](../../Airmedy/Application/LastFm/LastFmService.swift) ·
[Settings model](../../Airmedy/Presentation/Settings/LastFmSettingsModel.swift)

## When playback submits

`PlaybackService` samples the current track position every 500 ms while
playing. `ListeningTracker` confirms position with a sample below two seconds
or an explicit seek. Before a play is counted, it discards a sample more than
five seconds ahead of the time expected from the playback start reference.
The thresholds operate on confirmed track position while playing.
[PlaybackService](../../Airmedy/Application/Playback/PlaybackService.swift) ·
[ListeningTracker](../../Airmedy/Domain/Listening/Listening.swift) ·
[Player listening history](../player/README.md#listening-history)

| Submission | Trigger | Example |
| --- | --- | --- |
| Now Playing | First confirmed sample at or beyond 3 seconds for the current threshold state | A 29-second track can send Now Playing at 3 seconds. |
| Scrobble | Track duration at least 30 seconds and confirmed position at or beyond half the duration or 240 seconds, whichever comes first | A 200-second track qualifies at 100 seconds. A 1,200-second track qualifies at 240 seconds. A 29-second track never qualifies. |

```mermaid
sequenceDiagram
    participant Player as PlaybackService
    participant Tracker as ListeningTracker
    participant Recorder as ListeningRecorder
    participant Service as LastFmService
    participant DB as SQLiteStore
    participant API as LastFmHTTPClient
    autonumber
    Note over Player,Tracker: Connected session and a 200-second track confirmed near its start
    Player->>Tracker: Tick at position 3 s
    Tracker-->>Player: Now Playing effect
    Player->>Recorder: Enqueue effect
    Recorder->>Service: Enqueue Now Playing by track ID
    Service->>DB: Resolve submission fields by ID
    DB-->>Service: LastFmTrack
    Service->>API: Post track.updateNowPlaying
    API-->>Service: Last.fm response
    Player->>Tracker: Tick at position 100 s
    Tracker-->>Player: Play count and scrobble effects
    Player->>Recorder: Enqueue effects in order
    Recorder->>DB: Increment local play count
    Recorder->>Service: Enqueue scrobble with track ID and start time
    Service->>DB: Resolve current submission fields by ID
    DB-->>Service: LastFmTrack
    Service->>API: Post track.scrobble with start timestamp
    API-->>Service: Last.fm response
```

Playback can reach the next threshold while the worker is still sending the
Now Playing request. Pause and resume on the same track preserve the threshold
flags. After qualification, a sample below one second rearms the scrobble
and resets its start reference while leaving the Now Playing flag set.
For example, a seek to 120 seconds five seconds after starting a 200-second
track can qualify on the next valid playing sample. The scrobble start is
then 115 seconds before the original start, computed as seek time minus
position. The HTTP adapter sends that adjusted time as Unix seconds rounded
down. The local listening clock still measures the actual playing spans.
[ListeningTracker](../../Airmedy/Domain/Listening/Listening.swift) ·
[ListeningTests](../../AirmedyTests/ListeningTests.swift) ·
[LastFmHTTPClient](../../Airmedy/Infrastructure/LastFm/LastFmHTTPClient.swift)

## Track fields and favorites

The worker reads the current track fields by stable library ID at send time.
It takes the first track artist and the first album artist in tag order.
For example, the SQLite fixture for `t1` has artists `First` and `Second`,
album artist `Band`, title `Song`, album `Album`, track number 3, and
duration 241 seconds. The following are the decoded track fields of its
Now Playing request. A scrobble carries the same fields plus `timestamp`.
The adapter adds the API key, session key, signature, and response format.
[SQLiteListening](../../Airmedy/Infrastructure/SQLite/SQLiteListening.swift) ·
[LastFmTrack](../../Airmedy/Domain/LastFm/LastFm.swift) ·
[SQLite fixture](../../AirmedyTests/ListeningTests.swift)

```text
method = track.updateNowPlaying
artist = First
track = Song
album = Album
albumArtist = Band
trackNumber = 3
duration = 241
```

Empty album titles and `Unknown Album` omit `album`. An empty album artist,
zero or negative track number, and zero or negative duration omit their
respective fields. Requests use signed, form-encoded HTTPS POSTs for track
operations and a signed GET for `auth.getSession`. The signature hashes the
sorted parameter names and values followed by the API secret using MD5,
excluding `format`, `callback`, and `api_sig`. For example, an artist of
`AC/DC & Friends` is encoded as `AC%2FDC%20%26%20Friends` in the form body.
[LastFmHTTPClient](../../Airmedy/Infrastructure/LastFm/LastFmHTTPClient.swift) ·
[Request fixtures](../../AirmedyTests/LastFmTests.swift)

A committed favorite update reaches the same worker through `LibraryService`.
Applied mobile favorite mutations reported by reconciliation take the same
path. Setting `t1` as a favorite sends `track.love` for `First` / `Song`.
Clearing the favorite sends `track.unlove`. These two methods send only
artist and title as track fields. The local favorite persists if Last.fm
rejects the request.
[LibraryService](../../Airmedy/Application/Library/LibraryService.swift) ·
[AppBootstrap](../../Airmedy/App/AppBootstrap.swift) ·
[MobileLibrarySyncService](../../Airmedy/Application/MobileSync/MobileLibrarySyncService.swift) ·
[LastFmHTTPClient](../../Airmedy/Infrastructure/LastFm/LastFmHTTPClient.swift)

## Queue and failure behavior

| Condition | Observable result |
| --- | --- |
| An event arrives before Keychain restoration finishes | It waits in memory for the worker to start. A queued Now Playing event can use the restored session. |
| No session when the worker handles the event, missing track, or empty artist or title | The worker skips the event. For example, deleting a queued track before lookup prevents its scrobble. |
| All 64 waiting slots are occupied | The new event is dropped and logged. Older queued work keeps its order. The listening recorder also has its own bounded queue upstream. |
| Transport, catalog, HTTP, or Last.fm API error | The failure is logged and the worker proceeds to the next event. A rejected session key on submission leaves the Settings account state connected. |
| HTTP 200 with `scrobbles.@attr.ignored` greater than zero | The adapter reports an ignored scrobble. For example, fixture code `3` is reported for a timestamp that is too old. |
| App quit | Last.fm finishes accepting events, cancels its worker and awaits it. Pending remote submissions can be lost. The listening recorder subsequently drains local writes before SQLite closes. |

Remote submissions have no durable outbox or application-level retry. For
example, a scrobble that fails while offline is absent from Last.fm after
reconnection, while its successful local play count remains in the library.
Submission diagnostics use the `lastfm` log category and omit session keys,
callback tokens, and request signatures.
[LastFmService](../../Airmedy/Application/LastFm/LastFmService.swift) ·
[LastFmHTTPClient](../../Airmedy/Infrastructure/LastFm/LastFmHTTPClient.swift) ·
[ListeningRecorder](../../Airmedy/Application/Listening/ListeningRecorder.swift) ·
[AppLifecycle](../../Airmedy/App/AppLifecycle.swift) ·
[AppBootstrap](../../Airmedy/App/AppBootstrap.swift)

## Verification

- `LastFmTests` uses fake API and session-store ports for callback gating,
  save failures, restored sessions, and submission ordering. Request fixtures
  cover signing, escaping, and ignored-scrobble responses. A Keychain round
  trip uses a unique item and checks creation, replacement, and deletion.
  [LastFmTests](../../AirmedyTests/LastFmTests.swift)
- `ListeningTests` exercises thresholds, stale positions, seeks, and restarts,
  and uses a temporary SQLite database to check submission field mapping.
  [ListeningTests](../../AirmedyTests/ListeningTests.swift)
- To verify native integration, use a configured build and a Last.fm test
  account. Connect through the browser, relaunch to confirm Keychain restore,
  play a tagged track past both thresholds and check its Last.fm activity,
  toggle its favorite, then disconnect and relaunch to confirm the session
  was removed. Use the native test workflow for changes to these contracts.
  [Verification guide](../../.agents/skills/airmedy-verify/references/VERIFICATION.md)
