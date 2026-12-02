# iOS Player

This page maps iOS playback ownership, command flow and invariants. The
[Android player](../player/README.md) and the macOS player in
`Airmedy/Infrastructure/Audio` remain the behavioral references.

## Architecture boundary

```text
SwiftUI (MiniPlayerView, FullScreenPlayerView, PlayerQueuePanel, Settings)
        │  intents; observes PlaybackSnapshot
        ▼
PlaybackModel (@MainActor @Observable)
        │  async calls
        ▼
PlaybackService (actor) ── SharedLogic: PlaybackQueue, ListeningTracker, normalizationGainDb
        │
        ├── PlaybackLibrary port ── IOSLibrarySyncStore (SQLite mirror, synced assets, listening tables)
        ├── PlaybackAudioSession (AVAudioSession, interruptions, route loss, media reset)
        ├── NowPlayingControls (MPRemoteCommandCenter, MPNowPlayingInfoCenter)
        └── AudioEngineGraph → AudioDeck ×2 → SFBAudioEngine decoders + AVAudioSourceNode
```

| Component | Responsibility |
| --- | --- |
| `PlaybackService` | Sole owner of the queue, transport, pre-load, crossfade, listening history and the resumable session. Commands are serialized by the actor. |
| `PlaybackModel` | Renders snapshots and forwards intents. It holds no queue rules. |
| `PlaybackLibrary` | Resolves a track ID to its downloaded asset immediately before loading, supplies loudness analysis and records listening writes. |
| `AudioEngineGraph` | One `AVAudioEngine`: two decks → bus mixer → 10-band `AVAudioUnitEQ` → main mixer. Ported from the macOS graph without HAL buffer sizing, metering or stereo width. |
| `AudioDeck` | SFBAudioEngine `AudioDecoder` (or `DSDPCMDecoder`) on a decode thread, a lock-free PCM ring, and an `AVAudioSourceNode`. `PCMRingBuffer`, `DeckTimeline` and `CrossfadeRamp` are copies of the macOS files. |
| `PlaybackPreferences` | `UserDefaults` options: crossfade, artwork blending, EQ, normalization and the fullscreen display toggles. Each change is pushed to the service. |
| `PlaybackSessionStore` | Private `UserDefaults` JSON of the queue snapshot and position. It never leaves the device. |

SFBAudioEngine 0.14.0 is an exact-version Swift package dependency of the iOS
target (the same release the macOS app builds from source). Synced audio files
are stored by SHA-256 without an extension, so decoders are chosen by content
detection; DSD falls back to `DSDPCMDecoder`.

## Contract

- Queue semantics come from the shared `PlaybackQueue`; see the Android catalog
  for the invariants. iOS does not duplicate them.
- After a load or queue change the immediate successor (`peekNext`) is
  pre-loaded. With crossfade off it decodes into the active deck's ring, so the
  join is gapless. With crossfade on it loads the idle deck; a fade starts when
  the remaining time is between 0.4 s and `min(crossfade, duration / 2)`.
  Queue edits during a fade snap it before pre-loading the new successor.
- A natural end advances with the `completed` reason; Next, Previous and
  selection use `skipped`. Previous restarts the track after 3 seconds.
  Repeat-off playback stops on the last track, retains it paused at its end, and
  Play then restarts the queue.
- Position comes from rendered frames, not decoded frames. Seek clamps to the
  decoder's duration.
- Normalization uses the shared `normalizationGainDb` per deck. Album mode
  applies only when the next queued track is on the same album. Without any
  analysis documents in the active snapshot, normalization turns itself off.
- Listening history uses the shared `ListeningTracker` with the pairing mobile
  ID as source device. Raw sessions and attempts are written once with their
  daily aggregates in one transaction, so repeated writes do not double count.
  Open attempts left by a terminated process close as `stopped` at launch, and
  raw history older than 180 days is removed.
- Launch restores the saved queue and position paused and never starts audio.
  Unavailable tracks are dropped; an unloadable selected track clears the
  session. The session is saved after queue and transport changes, every
  10 seconds while playing, and when the app enters the background.
- When a sync activates a snapshot or the user unpairs, tracks no longer
  available leave the queue. If the current track is gone, playback stops and
  the queue clears.

## iOS system integration

- The audio session uses `.playback` with the long-form audio policy and the
  `audio` background mode. It activates only when playback starts.
- An interruption pauses playback and resumes it when the system ends the
  interruption with `shouldResume`. Losing the current output route
  (`oldDeviceUnavailable`) pauses. A media-services reset rebuilds the engine
  and reloads the current track at its position.
- `AVAudioEngineConfigurationChange` reconnects the master chain at the new
  hardware rate and restarts rendering if a deck was running.
- Remote commands cover play, pause, toggle, next, previous and scrubbing.
  Now Playing shows title, artist, album, artwork, duration, elapsed time and
  queue position.
- Volume is the system volume (`MPVolumeView`); the AirPlay button is an
  `AVRoutePickerView`.

## UI

The mini player shows the current track with play/pause and, when expanded,
Next. The [fullscreen player](../../iosApp/iosApp/Playback/Views/FullScreenPlayerView.swift)
keeps seek, transport, system volume and AirPlay below the artwork or selected panel
in portrait. Short landscape windows lay the controls beside the media area.
Previous, Play/Pause and Next each have a 44 × 44 pt tap target within the
transport row. A drag across a transport button leaves playback as it was.
Automatic crossfades blend the cover when artwork blending is on. The fullscreen
artwork background setting enables a darkened, blurred version of the current cover.
When the next track has an artwork file, the players keep the last decoded cover
visible until the new file finishes decoding. A missing or unreadable cover shows
the fallback. Pausing shrinks the large cover to 75% around its center.
It stays at that size while loading another track paused and returns to full
size when playback resumes. The compact cover keeps its size. Reduce Motion
applies the size change immediately. The expanded header keeps Favorites and
overflow anchored at its trailing edge during both playback and pause.

Tap Lyrics or Queue to move the artwork into a compact header. The bottom
metadata fades out as it moves slightly up, then the compact metadata fades
in with a short upward motion beside the artwork. Tap the selected button or
compact artwork to restore the large cover and reverse the metadata motion.
Reduce Motion swaps the metadata immediately. Switching directly between
panels keeps the compact header in place. Lyrics is a placeholder. The
[inline Queue panel](../../iosApp/iosApp/Playback/Views/PlayerQueuePanel.swift)
shows the active order, starting at the current track when the panel opens.
Its header exposes shuffle and repeat (off → all → one). Tap a row to play it
or swipe to remove it. Touch and hold a trailing handle to reorder. The
controls slide down during the drag. The row stays at its original size and
moves vertically with a translucent highlight that reaches both edges in
portrait. Holding near the top or bottom scrolls the queue. Dropping a row commits the new order and keeps the same current track. A
cancelled drag or a queue order changed elsewhere discards the move and
restores the controls. VoiceOver offers Move up and Move down actions.
Reduce Motion applies the control layout change immediately.

A horizontal drag across the artwork or metadata moves the title and artist
with the finger, including when it crosses
the starting point. A swipe past the threshold sends Previous or Next and
holds the release position until the track updates. The incoming title and
artist slide from that position back to their resting position. For example,
releasing 60 pt to the left starts Next and the new text slides 60 pt to the
right. Short drags and commands that keep the current track return the current
text to its resting position. With Reduce Motion enabled, the text stays in
place during horizontal drags.
Once a drag is recognized as vertical, the player follows the finger down and
back up to the top edge, even if the finger drifts sideways.
For example, moving back to 4 pt below the start leaves the player 4 pt below
its resting position. On release it returns to the top or dismisses after a long
downward drag or a fast downward flick. A tap on the top grabber leaves the
player open. VoiceOver's escape gesture dismisses the player.

Progress and volume share a relative slider. Touching the track expands it.
Dragging changes the value from its starting position by the distance moved.
The fill animates whenever the displayed value changes, including when the
hardware volume buttons change system volume. With Reduce Motion, the fill
updates immediately.
For example, a drag covering one tenth of the track adds 20 seconds to a
200-second song. Progress previews the new position and seeks on release.
Volume adjusts system output during the drag. VoiceOver can adjust the seek
bar in 10-second steps.

When iOS supplies an AirPlay destination name, the line below the output
button shows it with the source model, for example `iPhone → Thành’s Mac mini`.
Long names truncate on one line while VoiceOver can read the full name. The
output button uses a device symbol when its model appears in the name and
otherwise uses the system icon. If the audio session reports only `AirPlay`,
the line stays hidden and the system picker shows the selected device's name
and icon. Showing or hiding the line keeps the controls and artwork in place.

Long track titles and artist names scroll in both header sizes. With Reduce
Motion enabled, overflowing text truncates visually and VoiceOver can still read
the full metadata. Favorites and overflow actions remain disabled.

## Verification

From `mobile/iosApp`, run the unit tests on a simulator:

```bash
xcodebuild test -project iosApp.xcodeproj -scheme Airmedy \
    -destination 'platform=iOS Simulator,name=iPhone 17'
```

`AudioDeckDecodingTests` decode extensionless WAV, FLAC and AAC files through
SFBAudioEngine with an offline engine and check gapless end events and seeking.
`LibraryPlaybackTests` cover asset resolution and idempotent listening writes
against a temporary SQLite mirror. Preferences and session persistence have
their own tests. Interruptions, route changes, remote commands and audible
gapless or crossfade transitions need a device check.
