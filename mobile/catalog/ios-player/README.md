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

## Mood Radio

Start Mood Radio appears in eligible track menus on Home, in Library and
Search, on a long press of the mini player, in the fullscreen overflow menu,
and on queue rows. The queue header shows the radio indicator while active.
Eligibility requires an active snapshot with `library_analysis_enabled`, local
audio, and numeric energy, danceability, brightness, and tempo.

[PlaybackService](../../iosApp/iosApp/Playback/PlaybackService.swift) owns the
radio seed and calls the [shared selector](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/mood/MoodRadio.kt).
Starting from the current song replaces its queue and keeps its position and
playback state. Starting from another song plays it first. For example, a seed
with 20 eligible neighbors starts a 16-track queue. When only two successors
remain, the five unused tracks can be appended, without changing the order of
the current queue. A seed with no other candidates leaves playback alone.

Replacing or editing the queue manually ends radio. A replacement snapshot
with analysis disabled also ends radio, while the normal library reconciliation
continues to remove unavailable tracks. Session restore keeps the queue and
position with radio inactive.

[LibraryPlaybackTests](../../iosApp/iosAppTests/LibraryPlaybackTests.swift)
cover eligibility, starting from a paused track, refill, and disabling analysis.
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
- While playing, a rendered position that stays still for 2 seconds counts as
  a stall, for example when iOS stopped audio output in the background. The
  service rebuilds the engine at that position and plays again. If the rebuilt
  engine stalls too, or the process was suspended in silence, the track is
  reloaded paused, so Play, Pause and seek work on return. Play from Control
  Center during a stall rebuilds and plays. The silence is not counted as
  listening time. [Stall monitor](../../iosApp/iosApp/Playback/PlaybackStallMonitor.swift)
- Remote commands cover play, pause, toggle, next, previous and scrubbing.
  Now Playing shows title, artist, album, artwork, duration, elapsed time and
  queue position.
- When iOS presents the Favorites feedback command, using it adds or removes
  the Now Playing track through the same offline membership flow as the
  fullscreen star. For example, adding an unfavorited track while locked
  fills its star in the app and queues the change for the next library sync.
  The feedback state follows the current track and effective library
  membership. iOS determines where and when the control appears.
  [Now Playing controls](../../iosApp/iosApp/Playback/System/NowPlayingControls.swift)
- Volume is the system volume (`MPVolumeView`); the AirPlay button is an
  `AVRoutePickerView`.

## UI

The [iOS app target](../../iosApp/iosApp.xcodeproj/project.pbxproj) declares
portrait orientations throughout the app, including fullscreen playback. For
example, turning an iPhone sideways during playback keeps the player upright.
iPad also supports upside-down portrait.

The mini player shows the current track alongside Previous, Play/Pause and Next
when expanded. When it sits inline beside the minimized tab bar, it shows
Play/Pause and Next. Both placements keep the same icon sizes and adjacent
38 × 44 pt tap targets. They use the same transport
animations as the [fullscreen player](../../iosApp/iosApp/Playback/Views/FullScreenPlayerView.swift),
which keeps seek, transport, system volume and AirPlay below the artwork or selected panel
in portrait. A resized iPad window with short, wide bounds lays the controls
beside the media area.
Previous, Play/Pause and Next each have a 44 × 44 pt tap target within the
transport row. Each icon shrinks on touch-down and a circular ripple expands
and fades on release. For example, tapping Next fades the outgoing icon while
its replacement slides in from the left. Previous mirrors the direction.
Play and Pause crossfade and scale as playback changes. A drag across a
transport button leaves playback as it was. With Reduce Motion, the pressed
highlight stays static and the playback icon updates immediately.
UIKit displays the cover, and Core Animation blends in the next cover during
an automatic crossfade when artwork blending is on. Opening fullscreen halfway
through a four-second blend starts at the current mix and runs the remaining
two seconds if both covers are ready at that point. If the outgoing cover is
unavailable or the blend ends during loading, fullscreen opens on the incoming
cover. [Fullscreen cover](../../iosApp/iosApp/Playback/Views/FullScreenPlayerArtwork.swift)

In either mini player placement, swiping left across the title or artist sends
Next and swiping right sends Previous with a selection haptic. The text
follows the swipe, holds at the release offset until the track updates, and
slides the incoming title and artist back into place with the fullscreen
player's timing. For example, releasing 36 pt to the left starts Next and the
new text slides 36 pt to the right. Short swipes and commands that keep the
same track slide the current text back. Tap the track area to open the
fullscreen player. Reduce Motion skips the drag and return motion. VoiceOver
exposes Previous on the inline track area.

The fullscreen player centers the audio quality badge below the seek slider
when Show audio quality badge is enabled in Playback Settings. It uses the
current track's synced format, codec, bit depth and sample rate to show Lossless,
Hi-Res or DSD using the Android thresholds. For example, 16-bit FLAC at 48 kHz
shows Lossless, and 24-bit FLAC at the same rate shows Hi-Res. Lossy and unknown
formats hide the badge. Tapping the badge opens an iOS alert with the available
sample rate, bit depth and codec. [Fullscreen player](../../iosApp/iosApp/Playback/Views/FullScreenPlayerView.swift)

Settings → Playback → Fullscreen background offers Solid and Living Artwork.
Solid uses a single dark color tinted by the current cover. Living Artwork
defaults to Mesh Gradient, which animates a cover-derived mesh. Blurred
animates layered, blurred copies of the cover. The iOS target owns the Metal
renderers and shaders for both modes. [iOS backdrop renderers](../../iosApp/iosApp/Playback/Views/ArtworkBackdrop)
The choice and the last Living Artwork style persist locally. For example,
selecting Blurred, switching to Solid and returning to Living Artwork restores
Blurred. The background keeps the outgoing artwork while a new file loads
and falls back to the dark player surface if the cover is missing or
unreadable. Reduce Motion lets a cover transition settle and then stops the
animation. The renderer pauses when the scene becomes inactive.
[Backdrop](../../iosApp/iosApp/Playback/Views/FullScreenPlayerBackdrop.swift) ·
[Settings](../../iosApp/iosApp/Features/Settings/PlaybackSettingsView.swift)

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
panels keeps the compact header in place. The [Lyrics panel](#lyrics) is
described below. The
[inline Queue panel](../../iosApp/iosApp/Playback/Views/PlayerQueuePanel.swift)
shows the active order, starting at the current track when the panel opens.
Three animated bars overlay the current track's artwork. The bars settle when
playback pauses and stay still when Reduce Motion is enabled.
Its header exposes shuffle and repeat (off → all → one). Tap a row to play it
or swipe to remove it. Touch and hold the artwork or title of a track with
synced metadata to open the [Library track menu](../ios-library/README.md#track-menus).
The full row lifts into the same rounded preview used in Tracks, with artwork,
title and artist. The preview uses the app theme and the menu uses the
system label tint for standard actions. The row lift and return are transparent.
For example, an upcoming track offers Play Next and Remove from Queue, while
the current track omits both. All queue row menus omit Add to Queue.
The menu opens track sheets over the player and closes it when navigating to
a linked album or artist. Touch and hold a trailing handle to reorder. The
controls slide down during the drag. The row stays at its original size and
moves vertically with a translucent highlight that reaches both edges in
portrait. Holding near the top or bottom scrolls the queue. Dropping a row commits the new order and keeps the same current track. A
cancelled drag or a queue order changed elsewhere discards the move and
restores the controls. VoiceOver offers Move up and Move down actions.
Reduce Motion applies the control layout change immediately.

The Queue button shows one status icon when the Queue panel is closed.
Shuffle takes precedence over Repeat All or Repeat One. For example, enabling
Shuffle and Repeat One shows the Shuffle icon. When both modes are off, the
button has no status icon. Opening Queue hides the icon immediately. Closing
Queue restores it after the selected background fades out, or immediately
with Reduce Motion enabled.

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

The output button uses the accent color only when the current audio session
route contains an AirPlay output. Bluetooth, wired headphones and the built-in
speaker use the default appearance. When iOS supplies an AirPlay destination
name, the line below the output button shows it with the source model, for
example `iPhone → Thành’s Mac mini`.
Long names truncate on one line while VoiceOver can read the full name. The
output button uses a device symbol when its model appears in the name and
otherwise uses the system icon. If the audio session reports only `AirPlay`,
the line stays hidden and the system picker shows the selected device's name
and icon. Showing or hiding the line keeps the controls and artwork in place.

Long track titles and artist names scroll in both fullscreen header sizes and
in both mini player placements. They keep scrolling when Control Center
partially covers the player and pause frame updates when the scene enters the
background. The mini player gives the title and artist
one line each. With Reduce Motion enabled, overflowing text truncates
visually and VoiceOver can still read the full metadata.

The fullscreen overflow uses the [Library track menu](../ios-library/README.md#track-menus)
for the current track in the active snapshot. Track Info, Find Lyrics, and Add
to Playlist open over the player. The current track omits queue actions, and
album and artist destinations appear only when linked metadata is available.
Selecting a destination closes the player and opens it in the Library tab.

The star in the expanded header and the Favorites item in the menu both edit
the track's Favorites membership through `SyncModel`. For example, tapping an
empty star adds the track offline, fills the star, and changes the menu item to
Remove from Favorites. Both controls reload the effective membership when the
track or a library or playlist revision changes. Failed writes show the shared
membership alert.

## Lyrics

Lyrics selection follows Android. [PlayerLyricsModel](../../iosApp/iosApp/Lyrics/PlayerLyricsModel.swift)
is app-scoped and follows the loaded track, the library revision and the
preferred source in Lyrics Settings:

| Concern | Owner |
| --- | --- |
| Desktop lyric (synced `lyric` document) and provider lyric (`provider_lyrics`, schema 2) | `IOSLibrarySyncStore` through the `LyricsLibrary` port in [TrackLyricsService](../../iosApp/iosApp/Lyrics/TrackLyricsService.swift) |
| Automatic lookup, Find Lyrics search and selection | `TrackLyricsService` over the shared `LyricsPluginService` |
| Parsing, timeline frames, interlude dots, auxiliary tracks | Shared `PrepareLyrics`, `LyricsTimeline` and `LyricsAuxiliaryTracks`, copied once into Swift values by [PreparedLyrics](../../iosApp/iosApp/Lyrics/PreparedLyrics.swift) |
| Rendering | [Lyrics views](../../iosApp/iosApp/Playback/Views/Lyrics), ported from the macOS fullscreen lyrics |

- Desktop preference shows the desktop lyric, then the provider lyric. Auto
  Fetch reverses the order. A Find Lyrics choice wins for the current track.
- With no provider lyric, lookup runs once per track when Auto Fetch is
  preferred or the desktop lyric is missing or blank. The panel shows the
  loading placeholder meanwhile. A result is stored only if no provider lyric
  exists yet and the track is still in the active library. Failures keep the
  current lyric and log no lyric text or metadata.
- Selecting a Find Lyrics candidate replaces the provider lyric with its
  explicit format and credit. Choosing for a track that left the library fails
  with a message. Provider lyrics leave with their track when a snapshot
  activates and are cleared on unpair.
- The panel shows Loading, "not available", "Invalid lyrics", plain text at
  70% opacity, or synced lyrics. Synced rows follow playback near the top of
  the panel and fade and blur with distance from the focused row. Word-timed
  lyrics fill left to right, with an optional glow from Settings › Playback.
  Instrumental gaps of seven seconds or more show three countdown dots.
  Scrolling switches to browsing, which shows every row at full emphasis
  until three idle seconds pass. Tapping a row seeks to it. Follow scrolls
  move rows with a staggered critically damped spring; Reduce Motion jumps.
  The player keeps timed lyrics updating through temporary foreground
  inactivity, such as when Control Center partially covers the player, and
  pauses frame updates when the scene enters the background.
- The Lyrics panel has no header. Rows run to the content edges: a duet's
  trailing singer aligns to the trailing edge, and only line-synced rows keep
  room for the active row's scale. When the lyric has translations or
  romanizations, a 48 pt translucent circle like the overflow button, in the panel's bottom-trailing corner
  opens a language menu. Selecting the checked option clears it. The
  selection lasts for the player presentation.
- Settings → Playback → Keep screen on while viewing lyrics defaults to off
  and persists locally. When enabled, the fullscreen player disables the
  system idle timer while playback is active and the Lyrics panel is open
  in the foreground. For example, pausing, switching to Queue, opening a track
  sheet or dismissing the player restores normal auto-lock. Returning
  to the foreground reapplies the setting if Lyrics is still open and playing.
- In the stacked layout, an open Lyrics panel collapses the progress, transport, volume
  and panel controls after five seconds without a touch on them
  ([LyricsControlsAutoHide](../../iosApp/iosApp/Playback/Views/LyricsControlsAutoHide.swift)).
  Holding a control pauses the timer and releasing it restarts the timer. Scrolling the panel
  does not count as a touch on the controls. A chevron below the language
  button brings them back. Closing Lyrics, switching to the side-by-side layout, queue reordering,
  leaving the foreground and VoiceOver keep the controls shown.
- Synced lyrics and the queue list lay out at the player's height and the
  panel reveals only its part. When the controls collapse, rows stay in place
  and more appear below. A queue reorder keeps the scroll range of the panel
  with the controls shown, so a drag near the end does not shift the list. A
  row dropped below that range scrolls back into view as the controls return.
  The range stays until the panel has shrunk back, so the drop never clamps
  the scroll position.
- Find Lyrics searches with the title and first artist, which can be edited.
  The ISRC is sent only while both terms are unchanged. A candidate opens a
  preview with numbered source lines or rendered lines. Select is enabled only
  when the shared parser accepts the candidate.
- While a panel is open, only the grabber and header drag the player down, so
  vertical drags scroll the panel.

## Verification

From `mobile/iosApp`, run the unit tests on a simulator:

```bash
xcodebuild test -project iosApp.xcodeproj -scheme Airmedy \
    -destination 'platform=iOS Simulator,name=iPhone 17'
```

`AudioDeckDecodingTests` decode extensionless WAV, FLAC and AAC files through
SFBAudioEngine with an offline engine and check gapless end events and seeking.
`LibraryPlaybackTests` cover asset resolution, synced audio quality and idempotent listening writes
against a temporary SQLite mirror. They also check that the fullscreen menu
reads linked metadata and local Favorites edits from the active snapshot.
`LyricsPlaybackTests` cover source
selection, automatic lookup, provider lyric persistence and migration, the
Swift timeline snapshot and row styling. `LyricsControlsAutoHideTests` cover
the idle delay, held touches, cancellation and reveal. `FullScreenPlayerTests`
covers queue menu command visibility and when the Lyrics panel requests the
screen to stay on. Check actual auto-lock on a device. Preferences and session persistence have
their own tests. Interruptions, route changes, remote commands and audible
gapless or crossfade transitions need a device check.
