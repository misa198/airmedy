# macOS Player

One app-scoped `PlaybackService` owns the live queue and transport for the main
window, mini player, tray, and macOS media controls. `PlaybackQueue` owns order,
selection, shuffle, and repeat rules. The service calls `PlaybackAudio` for
file loading and transport and `PlaybackRepository` for library ID resolution
and session persistence. `SFBAudioOutput` owns the native graph and the security
scopes for active, queued, and outgoing files.
[PlaybackService](../../Airmedy/Application/Playback/PlaybackService.swift) ·
[Playback ports](../../Airmedy/Application/Playback/PlaybackPorts.swift) ·
[SFBAudioOutput](../../Airmedy/Infrastructure/Audio/SFBAudioOutput.swift) ·
[App and window ownership](../architecture/README.md#app-and-window-ownership)

## Audio node architecture

`AudioEngineGraph` owns one `AVAudioEngine` and two `AudioDeck` instances.
Each deck decodes with SFBAudioEngine into its own PCM ring buffer. Its
`AVAudioSourceNode` reads that buffer and multiplies each sample by the deck's
linear normalization gain and the fade multiplier for that frame. The graph
serializes transport and node changes on its control queue. The deck's decode
worker fills the ring, and the render callback reads it without waiting for
decoding. It fills any underrun with silence.

```mermaid
flowchart LR
    Deck1["Deck 1 · AVAudioSourceNode<br/>Normalization × fade gain"] -->|"Bus input 0"| Bus["Bus mixer<br/>Sums both decks"]
    Deck2["Deck 2 · AVAudioSourceNode<br/>Normalization × fade gain"] -->|"Bus input 1"| Bus
    Bus --> EQ["AVAudioUnitEQ<br/>10 bands and shared preamp"]
    EQ -->|"Widener available"| Width["Stereo widener"]
    Width --> Master["Master mixer"]
    EQ -->|"Widener unavailable"| Master
    Master --> Main["Main mixer<br/>User volume and mute"]
    Main --> Output["Output node"]
    Master -.->|"Tap when metering is enabled"| Meter["OutputMeter"]
    Meter --> Spectrum["SFBOutputSpectrum"]
```

For example, while Deck 1 plays A, a compatible gapless successor B follows on
Deck 1. With crossfade enabled, the engine can preload B on Deck 2 and mix both
decks during the overlap. The deck swap changes which deck is active while both
decks retain their assigned mixer inputs. A change in source format can replace
a deck's source node on that same input. See [Gapless advance](#gapless-advance)
and [Crossfade handoff](#crossfade-handoff) for when the queue advances.
[AudioDeck](../../Airmedy/Infrastructure/Audio/AudioDeck.swift) ·
[AudioEngineGraph](../../Airmedy/Infrastructure/Audio/AudioEngineGraph.swift) ·
[SFBAudioOutput](../../Airmedy/Infrastructure/Audio/SFBAudioOutput.swift)

### Audio menu

The Audio menu follows Playback in the macOS menu bar. Its checkmarks for
Prevent Sleep While Playing, Crossfade, and Volume Normalization reflect
the same saved playback settings used by Playback settings. Prevent Sleep
While Playing blocks idle system sleep while playback is active. Turning on
Crossfade from the menu uses four seconds, and turning it off restores
gapless playback for compatible tracks. Volume Normalization is available
after enabling Library Analysis in Library settings.
[AirmedyApp](../../Airmedy/AirmedyApp.swift) ·
[PlaybackService](../../Airmedy/Application/Playback/PlaybackService.swift) ·
[MacSleepInhibitor](../../Airmedy/Infrastructure/Audio/MacSleepInhibitor.swift) ·
[Volume Normalization](../normalization/README.md)

### Equalizer and stereo width

Choose **Audio → Equalizer** to open the Equalizer window or bring it
forward. For example, you can change the preamp while a track plays, close the Equalizer
window, and reopen it with the new gain still applied. The window uses the
app-scoped playback model shared with the mini player and tray.
[AirmedyApp](../../Airmedy/AirmedyApp.swift)

The Equalizer window sends changes through `PlaybackModel` to
`PlaybackService`, which applies them through `PlaybackAudio`, publishes the
snapshot, and saves them with the playback session. `SFBAudioOutput` applies
the active profile to ten one-octave parametric bands centered at 32, 64, 125,
250, 500, 1,000, 2,000, 4,000, 8,000, and 16,000 Hz. Band edits round to
0.5 dB and clamp to −12 through +12 dB. The shared preamp also clamps to −12
through +12 dB. Profile gains are stored as built-in overrides or custom
profiles, with the preamp and width saved as shared settings.
[Equalizer controls](../../Airmedy/Presentation/Playback/PlaybackEqualizerSection.swift) ·
[PlaybackService](../../Airmedy/Application/Playback/PlaybackService.swift) ·
[EQPreset](../../Airmedy/Domain/Playback/EQPreset.swift) ·
[SFBAudioOutput](../../Airmedy/Infrastructure/Audio/SFBAudioOutput.swift)

The widener scales the stereo side signal from 0% (mono) through 100%
(unchanged stereo) to 200% (twice the side level). For example, a left sample
of 0.6 and right sample of 0.2 become 0.4 on both channels at 0% width. If the
effect cannot initialize, the graph connects EQ directly to the master mixer
and the width control is unavailable.
[StereoWidener](../../Airmedy/Infrastructure/Audio/StereoWidener.swift) ·
[AudioEngineGraph](../../Airmedy/Infrastructure/Audio/AudioEngineGraph.swift)

Turning EQ off bypasses the bands and applies 0 dB preamp and 100% width.
For example, turning EQ off with a saved +3 dB preamp and 150% width leaves
those settings available when EQ is turned back on. The deck's normalization
gain still applies throughout.
[PlaybackService](../../Airmedy/Application/Playback/PlaybackService.swift) ·
[SFBAudioOutput](../../Airmedy/Infrastructure/Audio/SFBAudioOutput.swift) ·
[Normalization](../normalization/README.md)

### Metering and output volume

The tray visualizer requests metering during playback with Reduce Motion off.
The master mixer tap averages the processed channels to mono, and
`SFBOutputSpectrum` converts recent samples into frequency-band levels. It
returns no levels until enough recent PCM is available. User volume and mute
apply at the downstream main mixer, so with metering active a track can still
animate the tray when muted. The adapter detaches the spectrum reader before
closing the graph.
[TrayPill](../../Airmedy/Presentation/Tray/TrayPill.swift) ·
[OutputSpectrum](../../Airmedy/Infrastructure/Audio/OutputSpectrum.swift) ·
[SFBAudioOutput](../../Airmedy/Infrastructure/Audio/SFBAudioOutput.swift)

## Queue commands and shared state

Pressing Next in the mini player calls `PlaybackModel.next()`, which invokes
`PlaybackService.next()`. If A is playing and B follows, the service advances
the queue, finishes any overlap, and loads B at zero while preserving the
transport state. Manual Next uses a fresh load even when B was preloaded and
ends the outgoing [listening attempt](#listening-history) as skipped. With
Repeat Off at the last track, Next stops at zero and retains the selection, so
Play starts that track again. Repeat All wraps to the first track and Repeat
One reloads the current track. Previous seeks to zero when the position
exceeds three seconds. At three seconds or less it steps back, wrapping with
Repeat All or stopping at the first track with Repeat Off.
[Playback buttons](../../Airmedy/Presentation/Shared/PlaybackButtons.swift) ·
[PlaybackModel](../../Airmedy/Presentation/Playback/PlaybackModel.swift) ·
[PlaybackService](../../Airmedy/Application/Playback/PlaybackService.swift) ·
[PlaybackQueue](../../Airmedy/Domain/Playback/PlaybackQueue.swift)

Each subscriber receives the current `PlaybackSnapshot` on subscription, then
updates from the same service. In the example, the main window and tray both
show B even though the request came from the mini player. The service also
forwards the snapshot's track, position, and state to macOS Now Playing.
Closing the main window ends its subscription while playback continues. A
failed command reaches the initiating model, and a published snapshot can
precede its SQLite save.
[Mini-player controls](../../Airmedy/Presentation/MiniPlayer/MiniPlayerPlaybackControls.swift) ·
[PlaybackModel](../../Airmedy/Presentation/Playback/PlaybackModel.swift) ·
[PlaybackService](../../Airmedy/Application/Playback/PlaybackService.swift) ·
[Closing a window and quitting](../architecture/README.md#closing-a-window-and-quitting)

The queue stores unique library track IDs in original and active order.
Enabling shuffle keeps the current track and its history in place and shuffles
the remaining tracks. Disabling it restores original order and finds the
selection by ID. For example, with original order A, B, C, D and B current,
shuffle can yield A, B, D, C. Unshuffle restores A, B, C, D with B still
selected. Play Next moves an existing ID immediately after the selection,
while Append skips IDs already present. Reordering requires a complete
permutation and updates original order when shuffle is off.
[PlaybackQueue](../../Airmedy/Domain/Playback/PlaybackQueue.swift) ·
[PlaybackQueueTests](../../AirmedyTests/PlaybackQueueTests.swift)

## Track change notifications

Playback settings enable **Track change notifications** by default.
`PlaybackService` sends one notification when playback automatically moves to
a different library track. This covers a fresh load at natural end, a preloaded
handoff, and the start of a crossfade. Manual navigation and Repeat One are
silent.

For example, when A crossfades into B, the notification appears as B becomes
current. If B is `Evening Mix` by Ada and Bao on `Live`, the title is
`Evening Mix` and the body is `Ada, Bao • Live`. A missing title falls back to
the filename without its extension, then to a localized unknown-track label.
The body uses library artist names when available, then the raw artist tags.
Missing artist and album labels follow the app's language.

`MacTrackNotifier` requests alert permission on the first eligible transition
if macOS has yet to record a decision. Notifications are silent and include
cached cover art when available. The adapter stages the artwork in a temporary
file because macOS can move the attachment. Permission denial and delivery
errors leave playback running. While Airmedy is active, it requests a banner
and a Notification Center entry. Clicking the notification brings the main
window forward or reopens it through the existing window action.
[PlaybackService](../../Airmedy/Application/Playback/PlaybackService.swift) ·
[MacTrackNotifier](../../Airmedy/Infrastructure/Audio/MacTrackNotifier.swift) ·
[AppLifecycle](../../Airmedy/App/AppLifecycle.swift) ·
[PlaybackCrossfadeTests](../../AirmedyTests/PlaybackCrossfadeTests.swift) ·
[TrackNotificationTests](../../AirmedyTests/TrackNotificationTests.swift)

## Gapless advance

After loading a track, the service asks the adapter to enqueue the immediate
successor and records its ID only after enqueue succeeds. A queue change can
replace that preload. For example, moving C before B while A is current
changes the next preload from B to C. The preload request checks its revision
and successor ID after looking up the accessible folder so an obsolete request
cannot supply a different successor to the handoff.
[PlaybackService](../../Airmedy/Application/Playback/PlaybackService.swift) ·
[PlaybackPersistenceTests](../../AirmedyTests/PlaybackPersistenceTests.swift)

With crossfade set to zero, the active deck decodes a compatible successor into
the same ring buffer. Given two same-format tracks A and B, the deck can render
B immediately after A. The adapter promotes B's file access scope when it
reports A's end. The service advances its queue, resets the published position
to zero, attributes A's end as completed, applies B's playback gain, and
preloads the following track before publishing and saving. A format change can
require the deck to drain and start the successor with its new format. With
Repeat Off and no successor, natural end stops at zero and retains the last
selection.
[AudioDeck](../../Airmedy/Infrastructure/Audio/AudioDeck.swift) ·
[AudioEngineGraph](../../Airmedy/Infrastructure/Audio/AudioEngineGraph.swift) ·
[SFBAudioOutput](../../Airmedy/Infrastructure/Audio/SFBAudioOutput.swift) ·
[PlaybackService](../../Airmedy/Application/Playback/PlaybackService.swift)

## Crossfade handoff

Song Transition settings use zero to disable crossfade and offer durations
from 1 to 12 seconds. With a positive setting, the adapter preloads the
successor on the idle deck. The service samples position
every 500 ms while playing. The outgoing track must be at least two seconds
long, and the fade duration is the smaller of the setting and half the outgoing
track's duration. The service can start the fade when the time remaining is at
most that duration and greater than 0.4 seconds. For example, with a
four-second setting and a six-second outgoing track, a sample with 2.5 seconds
remaining requests a three-second fade.
[Song Transition settings](../../Airmedy/Presentation/Playback/PlaybackTransitionSection.swift) ·
[PlaybackService](../../Airmedy/Application/Playback/PlaybackService.swift) ·
[PlaybackSnapshot](../../Airmedy/Application/Playback/PlaybackPorts.swift)

In this sequence A is playing and B is already preloaded. The engine switches
its active deck at fade start. Once the adapter returns successfully and the
transport request is still current, the service advances the queue and makes B
current at position zero while A is still audible. Normalization gain for B
is prepared before the overlap. The snapshot's `crossfade` carries B's ID,
the fade duration, and the start instant.
[PlaybackService](../../Airmedy/Application/Playback/PlaybackService.swift) ·
[SFBAudioOutput](../../Airmedy/Infrastructure/Audio/SFBAudioOutput.swift) ·
[AudioEngineGraph](../../Airmedy/Infrastructure/Audio/AudioEngineGraph.swift) ·
[Normalization](../normalization/README.md)

```mermaid
sequenceDiagram
    autonumber
    participant Player as PlaybackService
    participant Audio as SFBAudioOutput
    participant Engine as AudioEngineGraph
    participant UI as PlaybackModel subscribers
    Player->>Audio: Sample A's position
    Audio-->>Player: Position in the fade window
    Player->>Player: Resolve B's gain and recheck the request
    Player->>Audio: beginCrossfade(duration, B gain)
    Audio->>Engine: Start B's deck and both ramps
    Engine->>Engine: Make B the active deck
    Engine-->>Audio: Fade started
    Audio-->>Player: Return success
    Player->>Player: Advance queue to B and set position to zero
    Player-->>UI: Publish B as current with overlap active
    Note over Player,Engine: The engine can finish the ramps while the service timer is pending
    Player->>Audio: Finish overlap at service timeout
    Audio->>Engine: Finish fade if still active
    Player->>Audio: Preload C
```

### Deck swap and gain

The falling line is outgoing track A on Deck 1 and follows the cosine of a
quarter cycle. The rising line is incoming track B on Deck 2 and follows the
sine. The engine sets each ramp's length in frames from the requested duration
and that deck's sample rate. A one-second fade on a 48 kHz deck uses 48,000
frames. At 50% progress both fade multipliers are about 0.707, or −3 dB per
deck. Their squared gains sum to one at the same progress, independently of
each deck's normalization gain and the downstream user volume.
[CrossfadeRamp](../../Airmedy/Infrastructure/Audio/CrossfadeRamp.swift) ·
[AudioDeck](../../Airmedy/Infrastructure/Audio/AudioDeck.swift) ·
[AudioEngineGraph](../../Airmedy/Infrastructure/Audio/AudioEngineGraph.swift)

```mermaid
xychart-beta
    title "Crossfade gain by deck"
    x-axis "Fade progress (%)" [0, 25, 50, 75, 100]
    y-axis "Linear gain multiplier" 0 --> 1
    line [1, 0.924, 0.707, 0.383, 0]
    line [0, 0.383, 0.707, 0.924, 1]
```

| Point | Deck 1 | Deck 2 | Current track |
| --- | --- | --- | --- |
| Before fade | Active, A at 1.0 | B preloaded and silent | A |
| **0% · deck swap** | Outgoing, A starts fading from 1.0 | **Active**, B starts rising from 0.0 | **B**, at position zero |
| 50% | Outgoing, A at 0.707 | Active, B at 0.707 | B |
| 100% · ramp complete | A reaches 0.0 and the deck can be reused | Active, B at 1.0 | B |

The table shows a full ramp. The engine can finish early if A runs out of
audio, resetting Deck 1 and bringing B to full fade gain.
[AudioEngineGraph](../../Airmedy/Infrastructure/Audio/AudioEngineGraph.swift) ·
[PlaybackService](../../Airmedy/Application/Playback/PlaybackService.swift)

The service saves after publishing the handoff. The graph can complete the
overlap when a ramp finishes or the outgoing deck drains. The service schedules
cleanup for the fade duration plus 0.3 seconds, then clears the overlap, tells
the adapter to release the outgoing file, and prepares C. The outgoing deck's
end during overlap does not advance the queue again. Pause and seek finish the
overlap first. For example, pausing during A → B leaves B selected and paused,
and a seek tagged with A's ID is dropped once B is current. Stop and a fresh
load finish the overlap without preloading another track as part of cleanup.
[PlaybackService](../../Airmedy/Application/Playback/PlaybackService.swift) ·
[SFBAudioOutput](../../Airmedy/Infrastructure/Audio/SFBAudioOutput.swift) ·
[AudioEngineGraph](../../Airmedy/Infrastructure/Audio/AudioEngineGraph.swift)

## When an overlap is skipped

A ticker sample outside the fade window leaves the queue in place. A later
sample can still start a fade if it enters the window. For example, with 0.3
seconds left and B still preloaded, the natural end can start B at full level.
Before requesting an overlap, the service checks that the transport
generation, preload revision, current ID, and next ID still match. A
superseded request is discarded. If the adapter rejects the overlap while the
transport request is current, the service clears its confirmed preload. At
natural end, a missing or mismatched preload, or a rejected full-level start,
falls back to a fresh load of the selected successor. If natural advance
ultimately throws, the service publishes the error and attempts to stop.
[PlaybackService](../../Airmedy/Application/Playback/PlaybackService.swift) ·
[PlaybackCrossfadeTests](../../AirmedyTests/PlaybackCrossfadeTests.swift)

This decision flow starts with a positive crossfade setting and a playing
track with no overlap in progress.

```mermaid
flowchart LR
    Tick{"Fade eligible at this sample?"} -->|"No, window still ahead"| Tick
    Tick -->|"No eligible sample before end"| End["Natural end if playback continues"]
    Tick -->|"Yes"| Valid{"Request still current after gain lookup?"}
    Valid -->|"No"| Discard["Discard request"]
    Valid -->|"Yes"| Start{"Adapter starts overlap?"}
    Start -->|"Yes"| Current{"Transport generation still current?"}
    Current -->|"Yes"| Advance["Make incoming track current"]
    Current -->|"No"| Discard
    Start -->|"Rejected, generation current"| Clear["Clear confirmed preload"]
    Start -->|"Rejected, generation changed"| Discard
    Clear --> End
    End --> Next{"Queue has a successor?"}
    Next -->|"No"| Stop["Stop and keep selection"]
    Next -->|"Yes"| Preload{"Matching preload starts?"}
    Preload -->|"Yes"| Full["Publish successor at full level"]
    Preload -->|"Missing, stale, or rejected"| Load["Load successor from file"]
```

## Listening history

`PlaybackService` owns a `ListeningTracker` and supplies transport boundaries,
wall time, and sampled track positions. A `ListeningSession` holds a span of
listening time for one track. A `PlaybackAttempt` starts when that track begins
playing, keeps its ID and start position across pause and resume, and records
an outcome when it ends. Both clocks measure elapsed time while transport is
playing, independently of volume and playhead position. A restored track
loaded paused starts its first attempt on Play.
[PlaybackService](../../Airmedy/Application/Playback/PlaybackService.swift) ·
[ListeningTracker](../../Airmedy/Domain/Listening/Listening.swift)

### Pause, resume, and skip

In this timeline, A plays for 20 seconds, stays paused for 30 seconds, then
plays for 15 seconds before Next successfully loads and plays B. A contributes
two sessions and one skipped attempt with 35 listened seconds.

```mermaid
sequenceDiagram
    actor User
    participant Player as PlaybackService
    participant Tracker as ListeningTracker
    participant Recorder as ListeningRecorder
    User->>Player: 0 s · Play A
    Player->>Tracker: Start A
    Player->>Recorder: Submit A attempt start
    User->>Player: 20 s · Pause
    Player->>Tracker: Pause A
    Player->>Recorder: Submit A session of 20 s
    User->>Player: 50 s · Resume
    Player->>Tracker: Start a new session and resume A's attempt
    User->>Player: 65 s · Next
    Player->>Tracker: End A as skipped
    Player->>Recorder: Submit A session of 15 s and finish attempt at 35 s
    Player->>Tracker: Start B after playback begins
    Player->>Recorder: Submit B attempt start
```

Ordinary sessions under 10 seconds are dropped. During uninterrupted
playback, the ticker writes a checkpoint at about 60 seconds and starts a
new span without closing the attempt. For example, 75 seconds of uninterrupted
playback followed by Stop produces sessions of about 60 and 15 seconds and one
75-second `stopped` attempt. Natural end records `completed`. Next with a
successor also skips an attempt that is still open while paused. With Repeat
Off and no successor, manual Next uses Stop and records `stopped`.
[ListeningTracker](../../Airmedy/Domain/Listening/Listening.swift) ·
[PlaybackService](../../Airmedy/Application/Playback/PlaybackService.swift) ·
[ListeningTests](../../AirmedyTests/ListeningTests.swift)

### Qualifying a play

The 500 ms ticker checks the current track's confirmed playback position. A
sample below two seconds or an explicit seek confirms the position. Until a
play is counted, the tracker rejects positions more than five seconds ahead
of the time expected from its start reference. While playing, position three
seconds or later triggers the listening Now Playing effect. Tracks at least
30 seconds long qualify at half their duration or 240 seconds, whichever
comes first. Qualification marks the current span and emits separate library
play count and scrobble effects.

For a 200-second track confirmed near its start, position 99 seconds is short
of the threshold and 100 seconds qualifies. Seeking to 120 seconds after
five seconds of playback can also qualify on the next valid sample. The seek
adjusts the scrobble start timestamp to reflect the new position. The session
clock still reflects only elapsed playback time. After qualification, a
sample below one second rearms the play threshold for a restart.
[ListeningTracker](../../Airmedy/Domain/Listening/Listening.swift) ·
[ListeningTests](../../AirmedyTests/ListeningTests.swift)

### Crossfade attribution

At the [crossfade handoff](#crossfade-handoff), A's attempt ends as `completed`
and B's attempt and first session start at position zero. During cleanup the
tracker takes half the elapsed time since handoff, capped by the requested fade
duration before halving and rounded down to whole seconds. It moves that share
from B's session to a separate unqualified session for A, up to the seconds
available in B's current span. The service's cleanup time defines the split
even when the graph finishes its ramp early.

For an eight-second fade interrupted by Pause after four seconds, A receives
a two-second overlap session even though ordinary spans under ten seconds
are dropped. B retains two seconds in its span before Pause flushes it. If
those are B's only seconds, its session is dropped and its attempt stays open
with four seconds accumulated. The split only changes session attribution.
[PlaybackService](../../Airmedy/Application/Playback/PlaybackService.swift) ·
[ListeningTracker](../../Airmedy/Domain/Listening/Listening.swift) ·
[ListeningTests](../../AirmedyTests/ListeningTests.swift)

### Writes and recovery

`ListeningRecorder` processes effects in order through `ListeningRepository`.
Transport submits without waiting for storage. A full queue drops new effects
and reports the loss. A write failure is logged and the worker continues. A
successful quit submits the final span and attempt outcome before the recorder
drains and storage closes. On startup the recorder closes abandoned attempts
as `stopped` with zero seconds, then removes raw history older than 180 days
while retaining daily aggregates.
[ListeningRecorder](../../Airmedy/Application/Listening/ListeningRecorder.swift) ·
[Closing a window and quitting](../architecture/README.md#closing-a-window-and-quitting)

`SQLiteStore` commits each raw record and its daily aggregate changes in the
same transaction. A desktop write uses the paired device ID, or `desktop`
until that identity exists. Session and attempt IDs make repeated writes
idempotent. If an attempt's start write is lost, its finish can insert the row
and count it once. Attempt outcomes roll up by the local day of the attempt's
start. Session seconds split across local midnight, with a qualified play
credited on the end day when that day receives a share. For example, a
qualified 60-second session spanning 30 seconds on each side of midnight
adds 30 seconds to each day and one play to the second day. Repeating its ID
adds zero seconds and zero plays. The library play count is a separate write
from the session and its aggregate.
[SQLiteListening](../../Airmedy/Infrastructure/SQLite/SQLiteListening.swift) ·
[Listening history migration](../../Airmedy/Infrastructure/SQLite/Migrations/SQLiteMigration+V005ListeningHistory.swift) ·
[SQLiteAnalytics](../../Airmedy/Infrastructure/SQLite/SQLiteAnalytics.swift)

## Save and restore

`SQLiteStore` saves `SavedPlayback` as one JSON value in the
`playback_state` row with ID 1. It contains original and active track IDs,
selected ID, position in seconds, and playback settings. Queue and transport
commands save their resulting state, and shutdown samples the current audio
position before saving and closing audio. On startup the service resolves IDs
against the library, omits missing tracks, and keeps a saved shuffled order
when its surviving IDs cover the restored queue. If the selected ID survives
and the file loads successfully, the service seeks to the saved position
bounded by the track duration and publishes the restored track as paused.
[PlaybackService](../../Airmedy/Application/Playback/PlaybackService.swift) ·
[SavedPlayback](../../Airmedy/Application/Playback/PlaybackPorts.swift) ·
[SQLitePlayback](../../Airmedy/Infrastructure/SQLite/SQLitePlayback.swift) ·
[Playback state migration](../../Airmedy/Infrastructure/SQLite/Migrations/SQLiteMigration+V004PlaybackState.swift)

For example, save original order A, B, C, active order B, C, A, selected B,
`shuffle = true`, and position 42.5 seconds. If C is gone on relaunch, the
restored active order is B, A. If B is accessible and at least 42.5 seconds
long, it opens paused at 42.5 seconds and Play resumes it. If B survives in
the library but its folder
access fails, the startup snapshot reports the error and retains the resolved
queue. A failure to read or decode the saved row propagates to app startup.
[PlaybackQueue](../../Airmedy/Domain/Playback/PlaybackQueue.swift) ·
[PlaybackService](../../Airmedy/Application/Playback/PlaybackService.swift) ·
[AppBootstrap](../../Airmedy/App/AppBootstrap.swift)

## Verification

- `PlaybackQueueTests` exercises shuffle, batch queue changes, and capacity.
  `PlaybackPersistenceTests` exercises manual navigation and queue reordering
  with a fake audio port, and checks that the saved row survives reopening
  a temporary SQLite store.
  [PlaybackQueueTests](../../AirmedyTests/PlaybackQueueTests.swift) ·
  [PlaybackPersistenceTests](../../AirmedyTests/PlaybackPersistenceTests.swift)
- `PlaybackCrossfadeTests` uses a fake audio port for rejected handoff
  fallback, track-scoped seek, and the preload after fade cleanup.
  `AudioEngineGraphTests` renders fixture audio offline for same-format gapless
  advance, a sample-rate change, deck swapping, seek before Play, and combined
  normalization and preamp gain. `AudioEngineBuildingBlockTests` checks the
  equal-power ramp at intermediate points and its endpoints.
  [PlaybackCrossfadeTests](../../AirmedyTests/PlaybackCrossfadeTests.swift) ·
  [AudioEngineGraphTests](../../AirmedyTests/AudioEngineTests.swift)
- `OutputSpectrumTests` checks band levels for fixture signals and verifies
  that the native meter has no levels before playback or after the adapter
  closes. `NativeAudioStartupTests` initializes the stereo widener and checks
  that playback advances on the real output device.
  [OutputSpectrumTests](../../AirmedyTests/OutputSpectrumTests.swift) ·
  [NativeAudioStartupTests](../../AirmedyTests/NativeAudioStartupTests.swift)
- `ListeningTests` checks qualification and overlap attribution with a
  controlled clock, pause and skip boundaries with a fake audio port, and
  idempotent writes, daily rollups, and crash recovery with temporary SQLite
  storage.
  [ListeningTests](../../AirmedyTests/ListeningTests.swift)
- For a playback change, exercise both transition modes with local fixture
  tracks through the native engine on supported output hardware. Use Next
  during overlap, then quit and relaunch to check the restored paused position.
  [Verification guide](../../.agents/skills/airmedy-verify/references/VERIFICATION.md#match-checks-to-the-change)
