# Last.fm on iOS

Settings → Integrations → Last.fm connects an independent Last.fm account
from an iOS build with [Last.fm credentials](../../README.md#ios-setup).
The [iOS Last.fm service](../../iosApp/iosApp/LastFm/IOSLastFmService.swift)
owns account state for the app lifetime. The
[HTTP client](../../iosApp/iosApp/LastFm/LastFmClient.swift) signs the API
request parameters with MD5 and sends them over HTTPS.

## Account lifecycle

```mermaid
sequenceDiagram
    actor Listener
    participant App as iOS app
    participant Browser as Last.fm in browser
    participant API as Last.fm API
    participant Store as Keychain
    Listener->>App: Tap Connect
    App->>Browser: Open authorization URL
    Browser->>App: airmedy://lastfm/auth with token
    App->>API: Exchange token for session
    API->>App: Return username and key
    App->>Store: Save both in one item
    App->>Listener: Show connected account
```

The [app URL router](../../iosApp/iosApp/iOSApp.swift) sends the callback to
the service. A callback is accepted during authorization in the running app.
For example, a callback with a single `token=approved` can proceed to the
session exchange, while a second copy after connecting has no effect.
Relaunch restores the session from the device-only
[Keychain item](../../iosApp/iosApp/LastFm/LastFmSessionStore.swift).
Profile lookup supplies an HTTPS image URL for the Settings avatar. A failed
image lookup leaves the waveform placeholder. Disconnect removes the Keychain
item before clearing the account. A deletion failure leaves the account
connected and shows a Settings error.

## Playback submissions

The [playback actor](../../iosApp/iosApp/Playback/PlaybackService.swift)
supplies the current playback attempt and position while playing. The
[shared Android and iOS tracker](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/lastfm/LastFmScrobbleTracker.kt)
sends Now Playing at three seconds and scrobbles tracks of at least 30 seconds
at half their duration or four minutes, whichever comes first. For a 200-second
track this means Now Playing at 3 seconds and a scrobble at 100 seconds.
Pause and resume retain the attempt. A new track or an automatic repeat
creates a new attempt, including a gapless or crossfade handoff. A seek
updates the timestamp to the current time minus the target position and
keeps the submission flags for the attempt.

The [library playback adapter](../../iosApp/iosApp/Playback/LibraryPlayback.swift)
supplies the first structured artist and album artist, the album and the track
number. For example, `Earth, Wind & Fire` followed by a guest artist sends
`Earth, Wind & Fire` intact. Missing title or artist skips the request.
Last.fm submissions use the connected session and leave local listening writes
independent. For example, a scrobble attempted offline can be lost while
local listening is retained. The service supports signed love/unlove requests
for a future iOS Favorites mutation.

## Verification

Run `-only-testing:iosAppTests/LastFmTests` and
`-only-testing:iosAppTests/LibraryPlaybackTests` with the
[iOS simulator command](../../README.md#navigation).
The tests use a temporary library and Keychain items plus fixture HTTP
responses to check metadata, callback handling, session restore and removal,
signed payloads, and per-attempt submission. Use a configured build and a
Last.fm test account to verify the browser callback and actual remote activity.
