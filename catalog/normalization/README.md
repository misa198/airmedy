# Playback normalization

macOS playback normalization adjusts each source's gain toward a loudness
target using measurements from [Library Analysis](../analysis/README.md).
`PlaybackService` owns the settings and decides when to apply gain.
`NormalizationPolicy` selects the loudness measurement and calculates the
gain. The native audio graph applies it during playback, leaving source audio
and file tags untouched.
[PlaybackService](../../Airmedy/Application/Playback/PlaybackService.swift) ·
[NormalizationPolicy](../../Airmedy/Domain/Playback/Normalization.swift) ·
[AudioDeck](../../Airmedy/Infrastructure/Audio/AudioDeck.swift)

## Changing the playback target

In Playback settings, the target slider sends its value through
`PlaybackModel` to `PlaybackService`. The service looks up the selected
track's metrics by library track ID and evaluates the policy using the next
entry in playback order. It checks that the selection and gain request still
match before sending the result to the active deck. The setter then publishes
a snapshot and saves the settings. SQLite stores the enable flag, mode,
target, and clipping preference in the shared `playback_state` record.
Normalization is off by default, with Track mode, a target of −14 LUFS, and
clipping protection on. The slider covers −24 through −6 LUFS in 1 LUFS steps.
The service accepts finite targets from −40 through −5 LUFS.
[Playback settings](../../Airmedy/Presentation/Playback/PlaybackNormalizationSection.swift) ·
[PlaybackModel](../../Airmedy/Presentation/Playback/PlaybackModel.swift) ·
[PlaybackService](../../Airmedy/Application/Playback/PlaybackService.swift) ·
[SavedPlayback](../../Airmedy/Application/Playback/PlaybackPorts.swift) ·
[SQLite playback adapter](../../Airmedy/Infrastructure/SQLite/SQLitePlayback.swift)

Library Analysis must be enabled to turn on normalization. Disabling analysis
clears the saved normalization flag in the same SQLite transaction and tells
playback to reset the active deck to 0 dB. The measurements remain available in
SQLite. After re-enabling analysis, the user must turn normalization on again.
[SQLite analysis adapter](../../Airmedy/Infrastructure/SQLite/SQLiteAnalysis.swift) ·
[AnalysisService](../../Airmedy/Application/Analysis/AnalysisService.swift) ·
[PlaybackService](../../Airmedy/Application/Playback/PlaybackService.swift)

## Track and album gain

Track mode uses the current source's integrated loudness. Album mode uses the
album average only when the next entry in the active queue has the same
non-nil album ID. SQLite calculates the arithmetic mean of the available
track LUFS values for that album. The last track before a different album or
the end of the queue uses its own loudness. A missing album average also
falls back to track loudness. A missing track loudness measurement yields
0 dB even if other tracks on that album have measurements. A SQLite read
error propagates to the playback operation that requested gain.
[NormalizationPolicy](../../Airmedy/Domain/Playback/Normalization.swift) ·
[PlaybackQueue](../../Airmedy/Domain/Playback/PlaybackQueue.swift) ·
[SQLite playback adapter](../../Airmedy/Infrastructure/SQLite/SQLitePlayback.swift)

```mermaid
flowchart LR
    A{"Enabled, with analysis on and track LUFS available?"}
    A -->|No| Z["0 dB"]
    A -->|Yes| B{"Album mode, same album next, average available?"}
    B -->|Yes| C["Use album mean LUFS"]
    B -->|No| D["Use track LUFS"]
    C --> E["Raw gain = target minus chosen loudness"]
    D --> E
    E --> F{"Clipping protection on and peak available?"}
    F -->|Yes| G["Cap gain at negative track peak"]
    F -->|No| H["Keep raw gain"]
    G --> I{"Final gain finite?"}
    H --> I
    I -->|Yes| J["Apply gain"]
    I -->|No| Z
```

Clipping protection caps the raw gain at the negative of the source track's
stored peak in dBFS, even when album loudness determines the raw gain. A
missing peak leaves the raw gain unchanged. A nonfinite final gain becomes
0 dB. This cap applies at the source. The sum during crossfade and downstream
EQ can still raise the output peak.
[NormalizationPolicy](../../Airmedy/Domain/Playback/Normalization.swift) ·
[AudioEngineGraph](../../Airmedy/Infrastructure/Audio/AudioEngineGraph.swift)

With a −14 LUFS target, a track at −20 LUFS, an album mean of −16 LUFS, and
a track peak of −3 dBFS, the source has 3 dB of headroom.

| Playback context                                       | Raw gain            | Gain with clipping protection |
| ------------------------------------------------------ | ------------------- | ----------------------------- |
| Track mode, or Album mode with no same-album successor | −14 − (−20) = +6 dB | +3 dB                         |
| Album mode with a same-album successor                 | −14 − (−16) = +2 dB | +2 dB                         |

## Gain at track handoffs

Playback sets the deck gain on load and restore. With crossfade off, native
gapless playback continues on the active deck and the service updates gain
when it handles the track-end event. For crossfade, playback looks ahead from
the incoming track's position in the queue, calculates its gain, and passes
it to the idle deck before starting the overlap. If the fade window is missed
and the preloaded deck starts at track end, its gain is also set before start.
Each deck multiplies its samples by `10^(gainDB / 20)` and its own fade ramp
before the shared mix.
[PlaybackService](../../Airmedy/Application/Playback/PlaybackService.swift) ·
[SFBAudioOutput](../../Airmedy/Infrastructure/Audio/SFBAudioOutput.swift) ·
[AudioEngineGraph](../../Airmedy/Infrastructure/Audio/AudioEngineGraph.swift) ·
[AudioDeck](../../Airmedy/Infrastructure/Audio/AudioDeck.swift) ·
[Player audio node architecture](../player/README.md#audio-node-architecture)

## Verification

Use the shared Airmedy scheme and the
[native verification guide](../../.agents/skills/airmedy-verify/references/VERIFICATION.md)
when changing this feature.

- `-only-testing:AirmedyTests/PlaybackPolicyTests` covers same-album selection,
  track fallback, and the peak cap.
  [PlaybackPolicyTests](../../AirmedyTests/PlaybackPolicyTests.swift)
- `-only-testing:AirmedyTests/PlaybackPersistenceTests` covers analysis
  disablement with temporary SQLite and a fake audio port, including the
  0 dB command and the flag remaining off after re-enable and reopen.
  [PlaybackPersistenceTests](../../AirmedyTests/PlaybackPersistenceTests.swift)
- `-only-testing:AirmedyTests/AudioEngineGraphTests` exercises gain
  above unity in native offline rendering. For changes to gain timing or
  audible level, also listen on a supported output device across gapless and
  crossfade handoffs using tracks with different loudness.
  [AudioEngineTests](../../AirmedyTests/AudioEngineTests.swift)
