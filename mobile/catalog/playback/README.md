# Playback

Airmedy plays audio from the active mobile library mirror. `sharedLogic` owns queue order, loudness calculation, and listening qualification. Each platform's playback service owns transport, native audio, system controls, and local session restore. [Shared playback rules](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/player) · [Library sync](../library-sync/README.md)

## Shared contract

[PlaybackQueue](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/player/PlaybackQueue.kt) keeps the same set of unique library track IDs in two orders. `originalTrackIds` holds the source order as modified by insertions and removals. `activeTrackIds` drives playback and the queue panel. `currentIndex` points into the active order, with `-1` denoting no selection. Shuffle and repeat are part of the snapshot. A queued ID is resolved to a local audio asset when the platform loads it.

- The queue holds up to 1,000 tracks. For example, adding a new track to a full queue preserves the current track and trims the oldest history first, then the farthest future entries as needed.
- Enabling shuffle on an existing queue shuffles only the tracks after the current one. For example, if B is current in A → B → C → D, only C and D can swap. Disabling shuffle restores the source order and finds B by ID. Repeat All wraps through the same active order.
- Seek and the three-second Previous rule belong to the service. The queue supplies transitions and exposes `peekNext()` for preloading without moving the cursor. For example, Repeat One makes the current ID its own successor.

### Loudness and listening

The shared normalization rule returns target LUFS minus source LUFS in dB. Album mode uses the mean of available album loudness values when the next queued track belongs to the same album. Otherwise it uses the current track's loudness. With clipping prevention, boost is limited by that track's true peak. For example, a −20 LUFS track with a −14 LUFS target asks for +6 dB. A −2 dB true peak caps that boost at +2 dB. A track without analysis gets 0 dB. During gain calculation, a snapshot with no analysis at all causes the platform to disable normalization. [Shared gain calculation](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/player/VolumeNormalization.kt) · [Android service](../../androidApp/src/main/kotlin/me/misa198/airmedy/player/PlaybackService.kt) · [iOS service](../../iosApp/iosApp/Playback/PlaybackService.swift)

Both playback services feed position and timing to the shared listening tracker. A three-minute track qualifies once at 90 seconds, with the same attempt surviving pause and resume. [Listening contract](../listening/README.md#shared-contract)

## Platform status

| Capability | Shared | Android | iOS |
| --- | --- | --- | --- |
| Queue and transport | Queue order, selection, shuffle and repeat | Foreground service and state flows | Actor and playback snapshots |
| Gapless and crossfade | Successor selection | Two native source slots on one AAudio stream | Same-deck gapless and two-deck crossfade |
| Normalization and EQ | Loudness gain calculation | Source gain and 10-band native EQ | Deck gain and 10-band AVAudioUnitEQ |
| System controls | Queue transitions | MediaSession, notification and Output Switcher | Now Playing, remote commands and AirPlay route picker |
| Session restore | Queue snapshot | DataStore JSON | UserDefaults JSON |

## Ownership and data flow

```mermaid
flowchart LR
    AndroidUI["Compose / ViewModel"] --> Controller["PlaybackController"]
    Controller -->|Service intents| AndroidService["Android PlaybackService"]
    AndroidService --> Runtime["AndroidPlaybackRuntime"]
    Runtime --> JNI["FfmpegDecoder JNI"]
    JNI --> FFmpeg["FFmpeg source slots"]
    FFmpeg --> DSP["PCM mix and EQ"]
    DSP --> AAudio["AAudio"]
    iOSUI["SwiftUI"] --> Model["PlaybackModel"]
    Model --> iOSService["iOS PlaybackService actor"]
    iOSService --> Graph["AudioEngineGraph"]
    Graph --> Decks["Two AudioDecks with SFBAudioEngine"]
    Decks --> Mixer["Bus mixer and EQ"]
    Mixer --> AV["AVAudioEngine output"]
    AndroidService --> Rules["sharedLogic playback rules"]
    iOSService --> Rules
```

| Owner | Responsibility |
| --- | --- |
| Shared queue and policies | Select IDs and compute gain and listening qualification. The caller serializes queue mutations. [Shared playback rules](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/player) |
| Android controller and service | The controller sends explicit intents and exposes read-only playback and queue flows. The service serializes queue mutations, transport, native transition handling, and system callbacks. [PlaybackController](../../androidApp/src/main/kotlin/me/misa198/airmedy/player/PlaybackController.kt) · [PlaybackService](../../androidApp/src/main/kotlin/me/misa198/airmedy/player/PlaybackService.kt) |
| Android native adapter | The runtime resolves IDs against the mirror and creates the decoder. JNI owns the FFmpeg workers, PCM buffers, mix, and AAudio stream. [AndroidPlaybackRuntime](../../androidApp/src/main/kotlin/me/misa198/airmedy/player/AndroidPlaybackRuntime.kt) · [FfmpegDecoder](../../androidApp/src/main/kotlin/me/misa198/airmedy/player/FfmpegDecoder.kt) · [Native player](../../androidApp/src/main/cpp/ffmpeg_player.cpp) |
| iOS model and service | The main-actor model forwards intents and observes snapshots. The service actor owns the queue, transport, and preload. Its `PlaybackLibrary` port supplies local assets, analysis, and listening writes. [PlaybackModel](../../iosApp/iosApp/Playback/PlaybackModel.swift) · [PlaybackService](../../iosApp/iosApp/Playback/PlaybackService.swift) · [PlaybackLibrary](../../iosApp/iosApp/Playback/LibraryPlayback.swift) |
| iOS native graph | The graph owns the engine and routes each deck's ring buffer through an AVAudioSourceNode to the bus mixer, EQ, and main mixer. [AudioEngineGraph](../../iosApp/iosApp/Playback/Engine/AudioEngineGraph.swift) · [AudioDeck](../../iosApp/iosApp/Playback/Engine/AudioDeck.swift) |

## Transport and queue commands

| Command | Observable behavior |
| --- | --- |
| Play or Shuffle a source | Replaces the queue with IDs from the source. Play begins at the requested index in the retained order. Shuffle begins with the first track in a randomized order. |
| Pause and Play | Pause retains track and position. Play resumes from that position, or starts from the beginning of the active order after natural completion with Repeat Off. |
| Next and natural end | Both use the queue's next transition. Repeat One selects the same ID. Repeat All wraps. With Repeat Off at the last track, natural completion keeps it paused at its end. Pressing Next there also keeps it paused, at position zero. Next and Previous to another track preserve a paused transport. |
| Previous | Restarts the loaded track when its position exceeds three seconds. On iOS this also rewinds the last track after natural completion, keeping it selected and paused. At or before three seconds, it uses the queue. At the first entry, Repeat All wraps to the last and other modes replay the first. |
| Seek | Clamps to zero and to the duration when known. For example, seeking to 200 seconds in a 180-second track stops the position at 180 seconds. iOS also drops a seek tagged with an ID that has since ceased to be current. |
| Play Next or Append | Places a batch after the current ID or at the tail. Existing entries are moved and the current ID is excluded. With A current in A → B → C, Play Next [C, D] produces A → C → D → B. |
| Select, Remove or Reorder | Select plays an ID already in the queue. Removing the current ID selects its successor, with wrap at the tail only in Repeat All. Reorder accepts a complete permutation of active IDs and keeps the current ID. For example, sending A → C for a three-track queue leaves the order untouched. |
| Clear queue | Stops playback and resets the cursor, shuffle, and repeat. |

[Queue commands](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/player/PlaybackQueue.kt) · [Android transport](../../androidApp/src/main/kotlin/me/misa198/airmedy/player/PlaybackService.kt) · [iOS transport](../../iosApp/iosApp/Playback/PlaybackService.swift)

## Gapless playback and crossfade

After loading a track or changing its successor, the service preloads the ID returned by `peekNext()`. With crossfade off, Android promotes the prepared slot in the AAudio callback at the track boundary. On iOS the same deck reads across two segments in its PCM ring. If the prepared handoff is unavailable, the service can load the successor at track end. Position comes from rendered audio, so decoding ahead does not advance the displayed time. [Android service and handoff](../../androidApp/src/main/kotlin/me/misa198/airmedy/player/PlaybackService.kt) · [Android native player](../../androidApp/src/main/cpp/ffmpeg_player.cpp) · [iOS graph](../../iosApp/iosApp/Playback/Engine/AudioEngineGraph.swift) · [iOS service](../../iosApp/iosApp/Playback/PlaybackService.swift)

Crossfade is off at 0 seconds and supports 1–12 seconds when enabled, with 4 seconds as the initial enabled value. Both players require a prepared successor and an outgoing track at least two seconds long. The window opens at the smaller of the configured fade and half the outgoing duration, and closes at 400 ms remaining. A 4-second setting on a 6-second track opens the window at 3 seconds remaining. If the service starts the fade at 2.8 seconds remaining, the overlap lasts at most 2.8 seconds. [Android timing rules](../../androidApp/src/main/kotlin/me/misa198/airmedy/player/PlaybackModels.kt) · [Android preferences](../../androidApp/src/main/kotlin/me/misa198/airmedy/player/PlaybackPreferences.kt) · [iOS timing rules](../../iosApp/iosApp/Playback/PlaybackService.swift) · [iOS preferences](../../iosApp/iosApp/Playback/PlaybackPreferences.swift)

```mermaid
sequenceDiagram
    participant Service as Playback service
    participant Queue as PlaybackQueue
    participant Engine as Native engine
    participant State as App and system controls
    Service->>Queue: Look up the immediate successor
    Queue-->>Service: B follows A
    Service->>Engine: Preload B
    Note over Service,Engine: A enters the crossfade window
    Service->>Engine: Begin overlap with B
    Engine-->>Service: B is active
    Service->>Queue: Advance selection to B
    Service->>State: Publish B while A fades out
    Engine-->>Service: A's slot is free
    Service->>Engine: Preload the next eligible track
```

The incoming track becomes current at the start of the equal-power overlap. At the midpoint each source has a fade multiplier of about 0.707, in addition to its source gain. Both slots are occupied until the outgoing track retires. If B is fading in and an edit moves D ahead of C, the service ends the overlap, keeps B current, and uses the freed slot for D. Pause, seek, and manual navigation can also end an active fade. Artwork blending consumes the transition separately. [Android mix](../../androidApp/src/main/cpp/ffmpeg_player.cpp) · [iOS ramp](../../iosApp/iosApp/Playback/Engine/CrossfadeRamp.swift) · [iOS preload resync](../../iosApp/iosApp/Playback/PlaybackService.swift)

EQ applies after the mix on both platforms, with ten bands from 32 Hz to 16 kHz. For example, boosting 125 Hz affects the mixed signal throughout a crossfade. Source normalization is applied separately from EQ. Playback settings persist locally and can be changed while the player is idle. On Android, writing a preference with an empty queue must leave foreground service startup to a playback action. [Android EQ](../../androidApp/src/main/kotlin/me/misa198/airmedy/player/EqualizerPreferences.kt) · [iOS EQ](../../iosApp/iosApp/Playback/Engine/AudioEngineGraph.swift) · [Settings](../settings/README.md)

## Android

- FFmpeg decodes and resamples local files to stereo float PCM. Its two sources have independent workers and share one AAudio stream. This is the sole decoder path. The render callback uses preallocated PCM and atomic state. JNI, locks, allocation, and file I/O stay outside the callback. [Native player](../../androidApp/src/main/cpp/ffmpeg_player.cpp)
- The service promotes itself to a `mediaPlayback` foreground service before taking audio focus and starting native playback. Permanent focus loss and an unplug pause playback. Transient focus loss can resume playback on focus gain, while a duck request lowers output gain. If a manual output change disconnects AAudio, the service reloads at the rendered position. [PlaybackService](../../androidApp/src/main/kotlin/me/misa198/airmedy/player/PlaybackService.kt)
- The service publishes metadata, position, queue, and transport callbacks through `MediaSession` and its media notification. For example, lock-screen Next enters the same serialized path as Next in the app. The app uses the service's session token to open the system Output Switcher on supported versions. [MediaSession token](../../androidApp/src/main/kotlin/me/misa198/airmedy/player/AndroidPlaybackSession.kt) · [Output Switcher](../../androidApp/src/main/kotlin/me/misa198/airmedy/MainActivity.kt)

## iOS

- SFBAudioEngine 0.14.0 detects the format from content because downloaded audio files have hash names without extensions. The DSD fallback converts DSD to PCM via `DSDPCMDecoder`. For example, an extensionless FLAC opens through the same path as a named FLAC. [AudioDeck](../../iosApp/iosApp/Playback/Engine/AudioDeck.swift) · [Package pin](../../iosApp/iosApp.xcodeproj/project.pbxproj)
- `AVAudioSession` activates for playback with the `.playback` category and long-form policy. Losing the active route pauses playback. On interruption end, playback resumes only if the service had paused for the interruption and the system allows resume. A media-services reset rebuilds at the current position. A hardware configuration change reconnects the graph at the new rate and restarts rendering if it was running. [Audio session](../../iosApp/iosApp/Playback/System/PlaybackAudioSession.swift) · [Audio graph](../../iosApp/iosApp/Playback/Engine/AudioEngineGraph.swift) · [PlaybackService](../../iosApp/iosApp/Playback/PlaybackService.swift)
- On AirPlay and Bluetooth routes, the published position trails the render clock by the session's output latency plus I/O buffer, so timed lyrics, elapsed time, and Now Playing follow what is heard. Built-in, wired, and mixed routes, and wireless delays under 100 ms, use the render clock unchanged. After a seek or track change the position holds at its start until those frames are heard. Pause restarts the deck at the heard position so resuming does not skip the buffered audio. Crossfade timing and stall detection keep using the render clock. For example, with 2 s of AirPlay latency, the lyric line at 1:00 highlights 2 s after the deck renders it. [Output latency](../../iosApp/iosApp/Playback/Engine/OutputLatency.swift) · [Audio graph](../../iosApp/iosApp/Playback/Engine/AudioEngineGraph.swift)
- If rendered position stays still for two seconds during playback, the stall monitor can rebuild once and resume at that position. A second stall without progress or a suspended tick reloads paused. For example, Play from Control Center during a stall requests a rebuild and resume. The silence after the last rendered frame is excluded from listening time. [Stall monitor](../../iosApp/iosApp/Playback/PlaybackStallMonitor.swift) · [PlaybackService](../../iosApp/iosApp/Playback/PlaybackService.swift)
- `MPRemoteCommandCenter` handles play, pause, toggle, next, previous, and scrubbing. Now Playing publishes track metadata, artwork, duration, elapsed time, and queue position. When iOS exposes Favorites feedback, tapping it uses the same local membership flow as the player star. System volume and AirPlay use `MPVolumeView` and `AVRoutePickerView`. [Now Playing controls](../../iosApp/iosApp/Playback/System/NowPlayingControls.swift) · [Favorites](../playlists/README.md) · [System volume](../../iosApp/iosApp/Playback/Views/SystemVolumeSlider.swift) · [AirPlay](../../iosApp/iosApp/Playback/Views/FullScreenPlayerView.swift)

## Persistence and lifecycle

The session stores the queue snapshot and position in milliseconds on the current device. Restore filters IDs through the active mirror, resolves the selected file, and restores paused. For example, reopening a valid session saved at 42 seconds shows the item paused near 42 seconds. If the selected ID has been removed, the first available entry can become selected. Unreadable persisted data or an unloadable restored selection is discarded. [Android session store](../../androidApp/src/main/kotlin/me/misa198/airmedy/player/PlaybackSessionStore.kt) · [iOS restoration](../../iosApp/iosApp/Playback/PlaybackService.swift)

| Platform | Save and cleanup |
| --- | --- |
| Android | Saves to DataStore when publishing queue and command changes and on service teardown. A legacy queue-only payload starts at zero. Explicit Play or Shuffle cancels pending restoration. Service destruction closes the decoder, ends listening writes with a bounded drain, releases audio focus and MediaSession, unregisters the route-loss receiver, and cancels service jobs. |
| iOS | Saves JSON in UserDefaults after queue and transport changes, about every ten seconds during playback, and when the app enters the background. An empty queue clears the stored session. The service actor owns the ticker and graph independently of the view presenting playback. |

[Android lifecycle](../../androidApp/src/main/kotlin/me/misa198/airmedy/player/PlaybackService.kt) · [iOS lifecycle](../../iosApp/iosApp/Playback/PlaybackService.swift) · [iOS scene phase](../../iosApp/iosApp/iOSApp.swift)

On startup, the playback services recover listening history alongside transport restoration. [Listening persistence and lifecycle](../listening/README.md#persistence-and-lifecycle)

## Desktop interop

The Mac supplies track IDs, asset references, and available analysis through library sync. Mobile resolves assets against its own mirror and retains its own playback session. If a new scope removes the current track, both clients stop and clear the queue. When the current ID survives, both clients remove other unavailable IDs immediately and refresh the preload. Unpair empties the mirror and so clears the queue and Now Playing. Android's playback service observes the active mirror while it runs and applies the shared `PlaybackQueue.retainAvailable` rule. A session saved while the service was stopped is filtered at restoration. [Android playback service](../../androidApp/src/main/kotlin/me/misa198/airmedy/player/PlaybackService.kt) · [Shared queue](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/player/PlaybackQueue.kt) [Mobile library activation](../library-sync/README.md) · [Desktop sync contract](../../../catalog/mobile-sync/README.md)

## Invariants

- Keep queue mutations in the playback service through the shared queue. A reorder of upcoming tracks must preserve the current ID and replace any obsolete preload.
- Keep the render callback independent of UI, library I/O, and session writes. Publish transport from rendered position and advance the cursor once per handoff.
- Restore silently. Only a user command or an allowed system resume can start audio from a paused or idle state.

## Verification

Use the focused checks for the affected behavior from the repository root. Prepare native dependencies as needed. [Mobile build setup](../build-and-release/README.md)

```sh
rtk proxy ./mobile/gradlew -p mobile :sharedLogic:testAndroidHostTest --tests 'me.misa198.airmedy.player.*'
rtk proxy ./mobile/gradlew -p mobile :androidApp:testDevDebugUnitTest --tests 'me.misa198.airmedy.player.*'
rtk proxy xcodebuild test -project mobile/iosApp/iosApp.xcodeproj -scheme Airmedy \
  -destination 'id=<simulator-udid>' -only-testing:iosAppTests/AudioDeckDecodingTests \
  -only-testing:iosAppTests/PlaybackPersistenceTests -only-testing:iosAppTests/PlaybackStallMonitorTests
```

- Shared tests cover queue transitions and restoration, gain calculation, and listening thresholds. Android host tests cover fade eligibility, focus mapping, session filtering, and local asset resolution. [Shared playback tests](../../sharedLogic/src/commonTest/kotlin/me/misa198/airmedy/player) · [Android playback tests](../../androidApp/src/test/kotlin/me/misa198/airmedy/player)
- iOS tests cover extensionless decoding, gapless boundaries and seek in an offline engine, session persistence, and stall decisions. `LibraryPlaybackTests` covers asset resolution and listening writes against a temporary mirror. [Decoding](../../iosApp/iosAppTests/AudioDeckDecodingTests.swift) · [Persistence](../../iosApp/iosAppTests/PlaybackPersistenceTests.swift) · [Stall recovery](../../iosApp/iosAppTests/PlaybackStallMonitorTests.swift) · [Library playback](../../iosApp/iosAppTests/LibraryPlaybackTests.swift)
- For native audio changes, use authorized device checks for audible gapless and crossfade transitions, changes to the queue during a fade, output loss and recovery, interruptions, lock-screen commands, and silent restore. Offline renders and host tests cover parts of the path before the hardware output.
