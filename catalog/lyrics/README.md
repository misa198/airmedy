# Lyrics

Airmedy resolves lyrics for the current library track from local files, embedded tags, and providers. `LyricsService` owns source selection and content preparation. `PlaybackService` owns the current lyric and its loading or failure state. The main window, mini player, and fullscreen player use the shared playback snapshot and compute timed focus from playback position. [AppBootstrap](../../Airmedy/App/AppBootstrap.swift) · [PlaybackService](../../Airmedy/Application/Playback/PlaybackService.swift) · [LyricsPlaybackPanel](../../Airmedy/Presentation/Playback/LyricsPlaybackPanel.swift)

## Ownership and data flow

```mermaid
flowchart LR
    Playback[PlaybackService] -->|Resolve current track| Lyrics[LyricsService]
    Lyrics -->|Read settings and lyrics, save provider result| DB[SQLiteStore]
    Lyrics -->|Read same-basename sidecars| Files[FileLocalLyricsStore]
    Lyrics -->|Fetch or search| Providers[LyricsProviderLookup]
    Playback -->|Publish lyric and position| Model[PlaybackModel]
    Model -->|Playback snapshot| Panel[LyricsPlaybackPanel]
    Panel -->|Prepare selected lyric| Lyrics
    Lyrics -->|Parse timed content| Parser[NativeLyricsContentParser]
```

When playback changes from track A to B, `PlaybackService` cancels A's resolution, clears A's lyric, and publishes the loading state for B. It looks up the track's authorized library folder and publishes the resolved lyric or failure. A late result from the cancelled request is discarded. A new request for the same track can keep its previous lyric while loading and on a resolution failure. `PlaybackLyricsPreparation` keys its result by both track ID and lyric, so replacing the lyric on the same track also replaces the parsed content. [PlaybackService](../../Airmedy/Application/Playback/PlaybackService.swift) · [PlaybackLyricsPreparation](../../Airmedy/Presentation/Playback/LyricsPlaybackPanel.swift)

## Source selection

`LyricsService.resolve` reads the current settings and the two SQLite values for the track. **Local** means the first usable sidecar, falling back to the embedded tag. **Stored provider** means the last provider variant successfully saved for that library track ID, including a manual selection. Prefer Local Lyrics is on by default. [LyricsService](../../Airmedy/Application/Lyrics/LyricsService.swift) · [SQLiteLyrics](../../Airmedy/Infrastructure/SQLite/SQLiteLyrics.swift) · [Local lyrics settings](../../Airmedy/Presentation/Settings/LocalLyricsSettingsSection.swift)

```mermaid
flowchart LR
    Start[Read preferences and stored lyrics] --> Check{"Normal lookup, prefer provider, cache exists?"}
    Check -->|Yes| Cache[Return stored provider lyric]
    Check -->|No| Local["Resolve local: sidecar, then embedded tag"]
    Local --> Force{Explicit refresh?}
    Force -->|Yes| Fetch[Fetch from enabled providers]
    Force -->|No| Prefer{Prefer local and local exists?}
    Prefer -->|Yes| ReturnLocal[Return local lyric]
    Prefer -->|No| Cached{Stored provider exists?}
    Cached -->|Yes| Cache
    Cached -->|No| Fetch
    Fetch --> Save{Best result saved?}
    Save -->|Yes| Rank[Choose local or new provider by preference]
    Save -->|No| Fallback[Keep stored provider and local candidates]
    Fallback --> Available{Any candidate?}
    Available -->|Yes| Retain[Choose among existing candidates by preference]
    Available -->|No| Empty["Return no lyric on a clean miss; report on error"]
```

- **Sidecar order.** Locations are checked in a fixed order: beside the track, then the enabled album subfolder, then the enabled dedicated folder. Within each location, sidecars follow the saved order in [Format Priority](../lyrics-plugins/README.md#installation-and-preferences). The default file order is `.ttml`, `.lqe`, `.lys`, `.yrc`, `.qrc`, `.spl`, `.lrc`, `.lyl`, then `.txt`. For example, `Song.ttml` wins over `Song.lrc` by default. Moving LRC to the top makes `Song.lrc` win. If preferences cannot be loaded, local reads use the default order and report the failure. Mobile sync reads the order once per snapshot and considers all formats for clients that advertise extended lyrics support. Older clients receive TTML, LRC, and plain text, with SPL sent as LRC. If a track has only `Song.lyl` and `Song.txt`, the first supported sidecar in the default order is `Song.lyl` for an updated Android client and `Song.txt` for an older client. Locations still take precedence over format rank. A sibling `Album/Song.txt` beats `Dedicated/Song.ttml`. The album locations use library folder access. The dedicated folder uses its own saved bookmark. The subfolder name defaults to `lyrics` and accepts a case-insensitive directory match if there is no exact directory. Both optional locations default to disabled. For example, a blank sibling `Song.lrc` lets a sibling `Song.txt` win even when the dedicated folder has a valid `Song.lrc`. An inaccessible folder or an unusable file is skipped. Reads require a regular, non-symlink file with nonblank content within 1 MiB. Sidecars retain their explicit format. Snapshots follow the same compatibility rules for cached provider lyrics and retain the selected source. Older clients fall back to a compatible local source when the cached provider format is unsupported. [FileLocalLyricsStore](../../Airmedy/Infrastructure/Lyrics/FileLocalLyricsStore.swift) · [Sidecar priority test](../../AirmedyTests/LyricsPluginTests.swift)
- **Refresh and fallback.** With an embedded lyric and no sidecar, normal playback returns the embedded lyric immediately when Prefer Local Lyrics is on. Turning it off lets a stored provider lyric win, or triggers a lookup when the cache is empty. Refresh reaches the providers even when an existing lyric would satisfy normal playback. With the preference on, a successful refresh can update SQLite while the embedded lyric remains visible. If provider lookup or saving fails, resolution can still return an existing candidate. With no candidate, a clean miss produces no lyric and an error produces a playback failure. Caller cancellation discards the superseded result. [LyricsService](../../Airmedy/Application/Lyrics/LyricsService.swift) · [Provider scheduling and ranking](../lyrics-plugins/README.md#automatic-provider-lookup)
- **Persistence.** Library import writes embedded text to `lyrics.meta_content`. Provider fetch and manual selection save content, source, format, and credit in the same row by track ID while preserving the embedded text. For example, a version 8 row with `[00:01]embedded` keeps that text through the version 9 migration and a later provider cache write. Mobile sync uses the same local preference among stored and sidecar candidates. With only an embedded lyric available, the snapshot includes that lyric without starting a provider fetch. [Library import](../../Airmedy/Infrastructure/SQLite/SQLiteStore.swift) · [Version 9 migration](../../Airmedy/Infrastructure/SQLite/Migrations/SQLiteMigration+V009Lyrics.swift) · [SQLiteLyrics](../../Airmedy/Infrastructure/SQLite/SQLiteLyrics.swift) · [Mobile sync](../mobile-sync/README.md)

## Find Lyrics and sidecar export

Find Lyrics searches providers using the entered title and artist along with the selected track's duration and ISRC. Preview can show raw content or render a timed candidate. Select saves the candidate and, if the track is still current, cancels automatic resolution and publishes the selection immediately. The next normal resolution uses the source preference again. For example, selecting an LRC variant for the playing track shows it immediately. A later play can choose the embedded lyric with Prefer Local Lyrics enabled. [FindLyricsModal](../../Airmedy/Presentation/Playback/FindLyricsModal.swift) · [PlaybackService](../../Airmedy/Application/Playback/PlaybackService.swift) · [LyricsService](../../Airmedy/Application/Lyrics/LyricsService.swift)

The optional file export runs after the database save. It writes the selected format beside the authorized audio file with its matching extension. For example, a QRC result exports as `Song.qrc`, and a plain-text result exports as `Song.txt`. A destination that already exists produces an export error and the database selection remains saved. For example, selecting LRC with export enabled beside an existing `Song.lrc` keeps that file's bytes. Discovery ranks each supported sidecar by its own format priority. [FindLyricsModal](../../Airmedy/Presentation/Playback/FindLyricsModal.swift) · [FileLocalLyricsStore](../../Airmedy/Infrastructure/Lyrics/FileLocalLyricsStore.swift)

## Timed focus after a seek

Preparation uses an explicit stored format when available. Untagged embedded text with a TTML root goes to the TTML parser. For other untagged lyrics, macOS uses the Quick Export or Lyricify Lines header when present. In headerless content, it distinguishes YRC, QRC, Lyricify Lines, and Lyricify Syllable by their numeric line and word timestamps. For example, `[1000,2000]Hello` renders a line from 1 to 2 seconds, while `[1000,1000]Hello(1000,1000)` uses QRC word timing. Other untagged lyrics go to the common LRC, Enhanced LRC, and SPL parser. Word-timed embedded LRC-family lyrics use karaoke, and untagged content without usable timing displays as plain text. For example, untagged `First phrase` displays as text, while those same bytes with an explicit LRC format fail timed preparation. A malformed TTML lyric likewise produces an invalid-lyrics state. A TTML `<p>` line without `itunes:key` is kept when it or its spans carry timing, but head translations and romanizations attach only to keyed lines. For example, a generic `Song.ttml` with `<p begin="1s" end="2s">` displays as timed lyrics, while an untimed keyless `<p>` is skipped. Parsing happens after selection, so that state does not trigger another source lookup. [LyricsService](../../Airmedy/Application/Lyrics/LyricsService.swift) · [LyricsPlaybackPanel](../../Airmedy/Presentation/Playback/LyricsPlaybackPanel.swift) · [LyricsPlaybackTests](../../AirmedyTests/LyricsPluginTests.swift)

SPL sidecars use the same parser as Enhanced LRC. For example, `[00:01.00]One [00:02.00]two <00:03.00>three[00:04.00]` produces three timed segments and an explicit line end at 4 seconds. On macOS, SPL sidecars with word timing use the karaoke sweep. Line-timed SPL sidecars and line-timed LRC highlight by line. [LRC family parser](../../Airmedy/Infrastructure/Lyrics/LrcLyricsParser.swift) · [LyricsService](../../Airmedy/Application/Lyrics/LyricsService.swift) · [SPL sidecar test](../../AirmedyTests/LyricsPluginTests.swift)

YRC and plain-text QRC use absolute start times and durations in milliseconds for lines and words. In YRC, `[1000,1000](1000,500,0)Hello (1500,500,0)world` places each timestamp before its word. In QRC, `[1000,1000]Hello (1000,500)world(1500,500)` places it after the word. Both play from 1 to 2 seconds, with the karaoke sweep reaching the second word at 1.5 seconds. The parser preserves spaces within the line and treats fully parenthesized lines as background vocals. [YRC and QRC parser](../../Airmedy/Infrastructure/Lyrics/DurationLyricsParser.swift) · [Playback tests](../../AirmedyTests/LyricsPluginTests.swift)

Lyricify Lines uses absolute start and end times in milliseconds and highlights whole lines. For example, `[1000,2000]Hello world` plays from 1 to 2 seconds. The parser accepts the optional `[type:LyricifyLines]` header, treats fully parenthesized text as background vocals, and skips empty text or invalid time spans. [Lyricify Lines parser](../../Airmedy/Infrastructure/Lyrics/LyricifyLinesParser.swift) · [Parser tests](../../AirmedyTests/LyricsParserTests.swift)

Lyricify Syllable and Quick Export use timed syllables and support background and duet flags. For example, `[5]Hello (1000,500)world(1500,500)` renders a duet line from 1 to 2 seconds with the second word starting at 1.5 seconds. Quick Export takes these lines from its lyrics section and matches translation and pronunciation timestamps to the start of each lyric line. For example, a translation at `[00:01.000]` is available in the lyrics menu for that line. Repeated timestamps match in source order within each auxiliary section, and unmatched timestamps are skipped. [Lyricify Syllable and Quick Export parser](../../Airmedy/Infrastructure/Lyrics/LyricifySyllableParser.swift) · [Playback tests](../../AirmedyTests/LyricsPluginTests.swift)

The views project a playing position between playback samples and use the published position while paused. They convert seconds to milliseconds and ask `LyricsTimeline` for the playing groups, highlighted groups, and scroll focus. For a single group, the start is inclusive and the end is exclusive for playing. During a short gap, the previous group stays highlighted. A gap of at least seven seconds before another group gets an interlude row, measured from the latest end of overlapping vocals. For example, vocals at 7–12 s and 8–9 s both play at 8.999 s, only the first plays at 9 s, and an interlude takes focus at 12 s if the next group starts at 19 s. The presentation clock holds small backward corrections of up to 250 ms. In the clock test, a sample of 9,980 ms after 10,020 ms holds at 10,020 ms, whereas a jump back to 4,000 ms takes effect immediately. [Playback position](../../Airmedy/Application/Playback/PlaybackPorts.swift) · [LyricsTimeline](../../Airmedy/Application/Lyrics/LyricsTimeline.swift) · [LyricsTimelineTests](../../AirmedyTests/LyricsTimelineTests.swift)

The paused-seek fixture starts lines at 0, 12, 16, and 20 seconds. Clicking **Second phrase** requests 12 seconds for the displayed track ID. The panel scrolls to the clicked row immediately. `PlaybackService` checks the track ID, seeks the audio output, and publishes the new position. Playback stays paused. The view acknowledges the actual focus returned by the seek and resumes automatic scrolling only when a sample at or after the acknowledgement has a different focus. This also handles a seek to a line that overlaps the current focus. [Lyrics fixture](../../Airmedy/App/AppBootstrap.swift) · [PlaybackLyricsView](../../Airmedy/Presentation/Playback/PlaybackLyricsView.swift) · [FullscreenLyricsView](../../Airmedy/Presentation/Playback/FullscreenLyricsView.swift) · [LyricsFollowState](../../Airmedy/Presentation/Playback/LyricsFollowState.swift) · [PlaybackService](../../Airmedy/Application/Playback/PlaybackService.swift)

```mermaid
timeline
    title Playback position and timed focus in the paused-seek fixture
    0 s : First phrase begins
    12 s : Click Second phrase to seek here : The 12000 ms frame selects Second phrase : Playback stays paused at 0 min 12 s
    16 s : After resuming, playback reaches Third phrase : Focus changes and automatic scrolling resumes
    20 s : Last phrase begins and takes focus
```

## Verification

Use `AirmedyTests/LyricsPlaybackTests` for source priority, migration, cache, export failures, and cancellation. Use `AirmedyTests/LrcLyricsParserTests`, `AirmedyTests/TTMLLyricsParserTests`, `AirmedyTests/YRCLyricsParserTests`, `AirmedyTests/QRCLyricsParserTests`, `AirmedyTests/LyricifyLinesParserTests`, `AirmedyTests/LyricifySyllableParserTests`, and `AirmedyTests/LyricsTimelineTests` for format and timing rules. The UI journeys `testLyricsDrawerRendersTimedLinesAndSeeksWhilePaused` and `testLyricsDrawerAndFullscreenShareLanguagesAndSeek` exercise the native drawer and fullscreen behavior using seeded tracks and isolated preferences. Live provider behavior requires a native lookup with a configured provider. [Playback tests](../../AirmedyTests/LyricsPluginTests.swift) · [Parser tests](../../AirmedyTests/LyricsParserTests.swift) · [Timeline tests](../../AirmedyTests/LyricsTimelineTests.swift) · [UI tests](../../AirmedyUITests/AirmedyUITests.swift) · [Verification guide](../../.agents/skills/airmedy-verify/references/VERIFICATION.md)
