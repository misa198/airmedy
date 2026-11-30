# Library audio analysis

Library analysis reads local audio to measure loudness, spectral characteristics, and
rhythm. The app-scoped `AnalysisService` owns workers, progress, and mood
recomputation. SQLite stores results by library track ID. Playback uses those
results for normalization and Mood Radio, and smart playlists can filter by mood.
Analysis leaves source audio files untouched.
[AppBootstrap](../../Airmedy/App/AppBootstrap.swift) ·
[AnalysisService](../../Airmedy/Application/Analysis/AnalysisService.swift) ·
[SQLite analysis adapter](../../Airmedy/Infrastructure/SQLite/SQLiteAnalysis.swift)

## From library import to playback

A library import commits a track with both analysis components pending. After
the library change notification, the service advances the analysis generation,
schedules a mood refresh, and publishes progress. Enabled workers poll for
pending tracks in creation order with track ID as the tie-breaker. The
repository resolves the most specific watched folder containing the track so
the worker can open the file under that folder's authorized access. The native
adapter decodes off the main actor and runs the measurements requested by the
pending mask. Once SQLite accepts the result, the service publishes updated
progress. Settings counts a track as complete when both components have
completed at the current component version and its pending mask is clear.
[Library catalog](../library/README.md) ·
[AnalysisService](../../Airmedy/Application/Analysis/AnalysisService.swift) ·
[FFmpegAudioAnalyzer](../../Airmedy/Infrastructure/Analysis/FFmpegAudioAnalyzer.swift) ·
[SQLite analysis adapter](../../Airmedy/Infrastructure/SQLite/SQLiteAnalysis.swift)

```mermaid
flowchart LR
    A["SQLite pending tracks"] --> B["AnalysisService workers"]
    B -->|Authorized file and pending mask| C["Native FFmpeg and aubio"]
    C -->|Raw metrics| D["SQLite track features"]
    D -->|Track LUFS, album mean LUFS, true peak| E["Playback normalization"]
    D -->|Both components complete| F["Library percentiles and mood derivation"]
    F -->|Energy, danceability, brightness| D
    D -->|Energy, danceability, brightness, tempo| G["Mood Radio"]
    D -->|Energy, danceability, brightness| H["Mood smart playlists"]
```

| Component | Stored measurements | Inputs used downstream |
| --- | --- | --- |
| FFmpeg | Integrated loudness, loudness range, true peak, RMS, crest factor, spectral centroid, rolloff, flatness, flux, and zero-crossing rate | Normalization uses integrated loudness in LUFS and true peak in dBFS. Mood derivation uses loudness range, RMS, crest factor, spectral centroid, and flux. |
| aubio | Estimated tempo in BPM and inter-onset interval variance | Mood derivation uses both. Mood Radio also uses raw tempo when ranking tracks. |

The playback repository can read loudness and peak as soon as FFmpeg
metrics are stored, while aubio is pending or failed. It computes album
loudness from the mean of available track LUFS values for that album. Playback
owns gain application and clipping policy.
[Native measurements](../../Packages/NativeAnalysis/Sources/NativeAnalysis/ffmpeg_analyzer.h) ·
[SQLite playback adapter](../../Airmedy/Infrastructure/SQLite/SQLitePlayback.swift) ·
[Playback normalization catalog](../normalization/README.md)

In the component persistence fixture, FFmpeg saves −14 LUFS for `one.wav`
while aubio remains pending. Playback can already use that loudness for
normalization. Once aubio also completes, mood recomputation can use the
track if the required metrics are present.
[AnalysisTests](../../AirmedyTests/AnalysisTests.swift) ·
[SQLite analysis adapter](../../Airmedy/Infrastructure/SQLite/SQLiteAnalysis.swift)

## Pending work, cancellation, and file changes

- Library Analysis starts disabled with a stored default of two workers. The
  effective count ranges from one to half the active logical processors,
  rounded down with a minimum of one. The settings model observes the
  service's progress and invokes enable, worker-count, and retry commands.
  Changing the worker count restarts enabled workers. Disabling analysis
  cancels and joins workers, turns off saved normalization, clears applied
  gain, and ends Mood Radio. Committed results and pending work survive
  disablement. On quit, bootstrap shuts down the service before closing
  SQLite.
  [Analysis settings model](../../Airmedy/Presentation/Library/AnalysisSettingsModel.swift) ·
  [AnalysisService](../../Airmedy/Application/Analysis/AnalysisService.swift) ·
  [PlaybackService](../../Airmedy/Application/Playback/PlaybackService.swift) ·
  [AppBootstrap](../../Airmedy/App/AppBootstrap.swift)
- SQLite checks the track ID, file size, and modification time before recording
  a success or failure. A successful transaction writes only the requested
  component's columns, clears derived mood values, marks the requested bits
  complete, clears those pending bits, and advances the analysis generation.
  A rescan or metadata save that changes the file stamp clears both component
  records and the feature row and queues both components in the same library
  write. Deleting a track cascades to its component and feature rows.
  [SQLite analysis adapter](../../Airmedy/Infrastructure/SQLite/SQLiteAnalysis.swift) ·
  [Library persistence](../../Airmedy/Infrastructure/SQLite/SQLiteStore.swift) ·
  [Analysis migration](../../Airmedy/Infrastructure/SQLite/Migrations/SQLiteMigration+V003LibraryAnalysis.swift) ·
  [Metadata catalog](../metadata/README.md#explicit-metadata-editing)
- Worker cancellation leaves uncommitted work pending. The native adapter
  signals the decoder on cancellation and treats a native abort caused by its
  180-second timeout as a failure. For a failed attempt on a matching file
  stamp, the service records failure for the requested components and clears
  their pending bits. Retry restores those bits and removes failed records
  while preserving completed components.
  [FFmpegAudioAnalyzer](../../Airmedy/Infrastructure/Analysis/FFmpegAudioAnalyzer.swift) ·
  [AnalysisService](../../Airmedy/Application/Analysis/AnalysisService.swift) ·
  [SQLite analysis adapter](../../Airmedy/Infrastructure/SQLite/SQLiteAnalysis.swift)

## Mood scores follow the library

Mood values depend on the library's fully analyzed tracks. The service schedules
recomputation after 30 seconds without another change or when the change
counter reaches 100. At startup it also schedules recomputation if percentiles
are missing, more than 24 hours old, or from a different analysis generation.
These schedules are independent of whether audio analysis workers are enabled.
`AnalysisMood` derives energy from RMS, centroid, flux, tempo, and crest
factor. Danceability combines tempo with onset variance, crest factor, and
loudness range. Brightness follows spectral centroid. The policy uses library
percentiles to scale these inputs, so changing the library can change the
scores of otherwise unchanged tracks.
[AnalysisService](../../Airmedy/Application/Analysis/AnalysisService.swift) ·
[AnalysisMood](../../Airmedy/Domain/Analysis/AnalysisMood.swift)

Percentiles commit first. Mood scores commit in separate batches of 256 with a
generation check inside each transaction. If the generation has changed, SQLite
rejects the batch and the service requests another recomputation. Readers can
see previously committed values while the refresh is in progress. The Mood tab
in the smart playlist editor uses stored energy and danceability for its
density grid and can use all three mood scores in the saved rules.
[SQLite analysis adapter](../../Airmedy/Infrastructure/SQLite/SQLiteAnalysis.swift) ·
[Smart playlist editor](../../Airmedy/Presentation/Playlists/SmartPlaylistCreationView.swift) ·
[Smart playlist rules](../../Airmedy/Domain/Playlists/SmartPlaylistCreation.swift)

## Mood Radio queue ownership

Playback starts a station from a selected library track when analysis is enabled.
The repository requires energy, danceability, brightness, and tempo for both seed
and candidate. It ranks by the sum of squared differences across those values
after scaling the tempo difference by 200 BPM. A seed with missing metrics can
still start a seed-only station. Playback asks for up to 80 candidates and
selects up to 15, favoring closer matches and preferring album and artist
variety. If the seed is already loaded and no crossfade is starting, playback
keeps its position and transport state.
[SQLite playback adapter](../../Airmedy/Infrastructure/SQLite/SQLitePlayback.swift) ·
[MoodRadio selection policy](../../Airmedy/Domain/Playback/MoodRadio.swift) ·
[PlaybackService](../../Airmedy/Application/Playback/PlaybackService.swift)

When fewer than three tracks remain ahead, playback requests a refill using the
current track as the seed and excludes the existing queue before ranking.
Playback checks that the station, queue context, and library deletion revision
still match before appending the result. The generated queue can survive app
restart as an ordinary queue. Active station state and automatic refill belong
to the running playback service.
[PlaybackService](../../Airmedy/Application/Playback/PlaybackService.swift) ·
[MoodRadioTests](../../AirmedyTests/MoodRadioTests.swift)

## Verification

Use the [native setup and verification guide](../../.agents/skills/airmedy-verify/references/VERIFICATION.md)
to prepare the generated FFmpeg, aubio, and FFTW dependencies for `NativeAnalysis`.
The [macOS CI setup](../../.github/actions/setup-macos/action.yml) pins the NASM
bottle used to assemble FFmpeg for x86_64. The bottle checksum is part of the
audio dependency cache key, so updating NASM triggers a rebuild.
Run the focused suites using the shared Airmedy scheme when changing the
pipeline or its consumers.

- `-only-testing:AirmedyTests/AnalysisTests` covers file-stamp invalidation,
  component persistence and retry in temporary SQLite, cancellation with a
  fake analyzer, mood formulas, and native decoder fixtures for WAV, MP3, FLAC,
  M4A, Ogg, and Opus.
  [AnalysisTests](../../AirmedyTests/AnalysisTests.swift)
- `-only-testing:AirmedyTests/MoodRadioTests` covers ranking and exclusion in
  SQLite, queue and refill behavior with a fake audio port, and a native audio
  test for playback through a refill. For changes affecting audible gain or
  station transitions, also listen on a supported output device.
  [MoodRadioTests](../../AirmedyTests/MoodRadioTests.swift)
