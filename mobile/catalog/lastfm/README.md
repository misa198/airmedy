# Last.fm

Android and iOS connect to Last.fm from Settings → Integrations → Last.fm. Each app owns its account session and sends playback activity directly to Last.fm. Shared logic decides when a playback attempt is eligible for Now Playing and a scrobble. [Shared tracker](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/lastfm/LastFmScrobbleTracker.kt)

## Platform status

| Capability | Shared | Android | iOS |
| --- | --- | --- | --- |
| Browser authorization | Callback route used by both apps | Intent routed by `MainActivity` | URL routed by `iOSApp` during an active authorization |
| Now Playing and scrobble | Position thresholds and one event of each kind per attempt | Direct HTTPS submissions | Direct HTTPS submissions |
| Love and unlove | Platform-owned | Individual Favorites toggle in the player | Individual Favorites toggles in track menus, the player, and the system Like command |
| Account storage | Platform-owned | Keystore-encrypted session key in DataStore | Device-only Keychain item |

## Ownership and data flow

| Component | Responsibility |
| --- | --- |
| Shared `LastFmScrobbleTracker` | Tracks the active library track ID and emits playback events. [Tracker](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/lastfm/LastFmScrobbleTracker.kt) |
| Android `LastFmService` | One process-scoped instance shared by the activity and playback service. Owns authorization, session persistence, profile image cache, signed requests, and playback event dispatch. [Service](../../androidApp/src/main/kotlin/me/misa198/airmedy/lastfm/LastFmService.kt) · [Activity](../../androidApp/src/main/kotlin/me/misa198/airmedy/MainActivity.kt) · [Playback service](../../androidApp/src/main/kotlin/me/misa198/airmedy/player/PlaybackService.kt) |
| iOS `IOSLastFmService` | App-scoped account state for Settings and the playback actor. `LastFmClient` signs requests and `LastFmSessionStore` persists the account. [Service](../../iosApp/iosApp/LastFm/IOSLastFmService.swift) · [Client](../../iosApp/iosApp/LastFm/LastFmClient.swift) · [Store](../../iosApp/iosApp/LastFm/LastFmSessionStore.swift) |

### Connect an account

```mermaid
sequenceDiagram
    actor Listener
    participant App as Mobile app
    participant Browser as Last.fm in browser
    participant API as Last.fm API
    participant Store as Session store
    Listener->>App: Tap Connect
    App->>Browser: Open authorization URL
    Browser->>App: Return to airmedy://lastfm/auth with token
    App->>API: Exchange token with auth.getSession
    API-->>App: Return username and session key
    App->>Store: Save account
    App-->>Listener: Display connected username
```

Connect requires both build credentials. For example, a build with an API key and an empty API secret disables Connect. With both values, accepting access in the browser returns a token to the app. The service exchanges it for a valid username and session key and persists them before reporting success. A failed exchange surfaces an error in Settings. API requests use HTTPS and a Last.fm MD5 signature over sorted request fields plus the API secret. [Credential setup](../build-and-release/README.md#optional-lastfm-credentials) · [Android Settings](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/screens/IntegrationContent.kt) · [iOS Settings](../../iosApp/iosApp/Features/Settings/IntegrationSettingsView.swift)

## Shared contract

The tracker emits Now Playing once at a reported position of at least three seconds. It emits a scrobble once when a track of at least 30 seconds reaches half its duration or four minutes, whichever comes first. A 200-second track reaches those thresholds at 3 and 100 seconds. A 10-minute track scrobbles at four minutes. A 20-second track can emit Now Playing, with no scrobble. The tracker ignores updates for paused playback or a different track ID. [Event rules](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/lastfm/LastFmScrobbleTracker.kt) · [Qualification rule](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/player/ListeningTracker.kt)

Starting a new playback attempt resets both flags, even for an automatic repeat of the same track or an incoming track at a gapless or crossfade handoff. Pausing and resuming an active attempt preserves its flags. Seeking adjusts the scrobble timestamp to the current Unix time in whole seconds minus the target position in whole seconds. For example, seeking to 90 seconds at Unix time 1,700,000,000 sets the timestamp to 1,699,999,910. A subsequent playing update can qualify immediately if it crosses a threshold, while an event already emitted for that attempt stays consumed. [Android playback](../../androidApp/src/main/kotlin/me/misa198/airmedy/player/PlaybackService.kt) · [Android timestamps](../../androidApp/src/main/kotlin/me/misa198/airmedy/lastfm/LastFmService.kt) · [iOS playback](../../iosApp/iosApp/Playback/PlaybackService.swift) · [iOS timestamps](../../iosApp/iosApp/LastFm/LastFmClient.swift)

## Behavior

Playback submissions require a connected session and a title and artist. They can include album, album artist, positive track number, and duration in whole seconds when available. For example, an album labeled `Unknown Album` is omitted, and 200,000 milliseconds is sent as a duration of 200 seconds. Only a scrobble carries the playback start timestamp. The tracker consumes eligibility before the network result. If a scrobble fails while offline, the app can still save local listening history and the same attempt has no Last.fm retry. [Android submissions](../../androidApp/src/main/kotlin/me/misa198/airmedy/lastfm/LastFmService.kt) · [iOS submissions](../../iosApp/iosApp/LastFm/LastFmClient.swift) · [Local listening](../listening/README.md)

## Android

- The activity accepts the registered `airmedy://lastfm/auth` route with a nonblank token from an initial or subsequent intent. It consumes the intent data and forwards the URI to the service, which waits for session restore before exchange. For example, a matching callback with an empty token is ignored by the activity. The exchange uses POST. [Manifest](../../androidApp/src/main/AndroidManifest.xml) · [Intent routing](../../androidApp/src/main/kotlin/me/misa198/airmedy/MainActivity.kt) · [Exchange](../../androidApp/src/main/kotlin/me/misa198/airmedy/lastfm/LastFmService.kt)
- Playback reporting uses the playback item's artist string. If structured metadata lists `Earth, Wind & Fire` and `Guest Artist`, the resolver joins both names for playback. The player’s individual Favorites toggle first writes the local change and then sends `track.love` or `track.unlove` for the library ID. That request uses the first structured artist, so the same track's love request uses `Earth, Wind & Fire`. Bulk Add to Favorites writes local membership only. A remote failure leaves the local change in place. [Playback metadata](../../androidApp/src/main/kotlin/me/misa198/airmedy/player/AndroidPlaybackRuntime.kt) · [Favorites callers](../../androidApp/src/main/kotlin/me/misa198/airmedy/MainActivity.kt) · [Love metadata](../../androidApp/src/main/kotlin/me/misa198/airmedy/lastfm/LastFmService.kt)

## iOS

- The app handles the callback while authorization is active. Exactly one token is accepted, with 1–256 ASCII letters, digits, or `-._~`. User info, a port, or a fragment invalidates the URL. For example, `?token=approved` can start the exchange, while a duplicate token parameter fails and replaying the valid URL after connection has no effect. The exchange and profile lookup use GET. [URL routing](../../iosApp/iosApp/iOSApp.swift) · [Callback validation](../../iosApp/iosApp/LastFm/LastFmClient.swift) · [Authorization state](../../iosApp/iosApp/LastFm/IOSLastFmService.swift)
- Playback uses the first structured artist and album artist. For example, `Earth, Wind & Fire` followed by a guest sends `Earth, Wind & Fire` intact. When the first structured name is missing or blank, the adapter takes the first comma-separated segment of the fallback. [Playback metadata](../../iosApp/iosApp/Playback/LibraryPlayback.swift)
- An individual Favorites toggle goes through `SyncModel.setFavorite`. It commits the local change, then the composition root asks the service to send `track.love` or `track.unlove` for the library ID. The toggle can come from a track context menu, the full-screen player star, or the system Now Playing Like command. The service resolves metadata from the active snapshot with the same rules as playback, so a track that is not downloaded can still be loved. Bulk Add to Favorites from an album menu writes local membership only. A disconnected account, an unknown track, or a remote failure leaves the local change in place. [Favorites toggle](../../iosApp/iosApp/Sync/SyncModel.swift) · [Wiring](../../iosApp/iosApp/iOSApp.swift) · [Love and unlove](../../iosApp/iosApp/LastFm/IOSLastFmService.swift)

## Persistence and lifecycle

- **Android.** DataStore holds the username, the AES-GCM-encrypted session key, and the relative avatar path. Android Keystore holds the encryption key. For example, a relaunch can restore the username and show an existing cached avatar while refreshing the profile. Avatar downloads require HTTPS, image data, and a size of at most 2 MiB. Disconnect removes the stored account and avatar reference before clearing the in-memory session and attempts to delete the avatar file. [Session and avatar lifecycle](../../androidApp/src/main/kotlin/me/misa198/airmedy/lastfm/LastFmService.kt)
- **iOS.** Keychain stores the username and key together in a bundle-scoped item accessible after first unlock on the same device. Relaunch restores the session and fetches the profile's HTTPS avatar URL. If the profile has no usable image, Settings shows the waveform placeholder. Disconnect removes the Keychain item before clearing account state. A deletion failure keeps the account connected and shows a Settings error. [Keychain store](../../iosApp/iosApp/LastFm/LastFmSessionStore.swift) · [Account lifecycle](../../iosApp/iosApp/LastFm/IOSLastFmService.swift) · [Settings](../../iosApp/iosApp/Features/Settings/IntegrationSettingsView.swift)

## Desktop interop

Last.fm sessions and submissions are independent of desktop pairing and Library Sync. For example, a phone playing previously synced tracks can submit to Last.fm while the Mac is off, provided the phone has Internet access and a valid Last.fm session. [Mobile listening and history exchange](../listening/README.md) · [macOS Last.fm contract](../../../catalog/lastfm/README.md)

## Verification

Run the focused suites from the repository root using the [mobile build setup](../build-and-release/README.md).

```sh
rtk proxy ./mobile/gradlew -p mobile :sharedLogic:testAndroidHostTest \
  --tests 'me.misa198.airmedy.lastfm.LastFmScrobbleTrackerTest'
rtk proxy ./mobile/gradlew -p mobile :androidApp:testDevDebugUnitTest \
  --tests 'me.misa198.airmedy.lastfm.LastFmServiceTest'
rtk proxy xcodebuild test -project mobile/iosApp/iosApp.xcodeproj -scheme Airmedy \
  -destination 'id=<simulator-udid>' \
  -only-testing:iosAppTests/LastFmTests \
  -only-testing:iosAppTests/LibraryPlaybackTests/testLastFmUsesFirstStructuredArtistWithoutSplittingItsName \
  -only-testing:iosAppTests/LibraryPlaybackTests/testLastFmTrackLookupMatchesPlaybackAndDoesNotRequireAudio
```

- Shared tests cover threshold boundaries and per-attempt events. Android host tests cover signature generation, callback route validation, and avatar selection. Android Compose tests cover the Settings presentation. [Tracker tests](../../sharedLogic/src/commonTest/kotlin/me/misa198/airmedy/lastfm/LastFmScrobbleTrackerTest.kt) · [Android host tests](../../androidApp/src/test/kotlin/me/misa198/airmedy/lastfm/LastFmServiceTest.kt) · [Compose tests](../../androidApp/src/androidTest/kotlin/me/misa198/airmedy/ui/screens/IntegrationContentTest.kt)
- iOS tests use HTTP fixtures and a temporary Keychain service to exercise authorization, restoration, disconnect, signed playback submissions, and love and unlove by library ID. The temporary library fixture verifies that a structured artist with commas is preserved and that love metadata does not require downloaded audio. [iOS Last.fm tests](../../iosApp/iosAppTests/LastFmTests.swift) · [iOS metadata test](../../iosApp/iosAppTests/LibraryPlaybackTests.swift)
- For live verification, connect a Last.fm test account in a configured build, relaunch to check session restore, then play a known track through both thresholds. Confirm the activity on Last.fm, toggle a player favorite on each platform to verify love and unlove, then disconnect and confirm that relaunch shows Connect.
