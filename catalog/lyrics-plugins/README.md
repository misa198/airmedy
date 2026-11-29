# Lyrics plugins

Airmedy uses Lua lyrics providers to fetch lyrics automatically during playback and to supply candidates in Find Lyrics. [AppBootstrap](../../Airmedy/App/AppBootstrap.swift) gives both paths the same plugin store and preferences. [LyricsPluginService](../../Airmedy/Application/Lyrics/LyricsPluginService.swift) owns installation and preference changes, [LyricsProviderLookup](../../Airmedy/Application/Lyrics/LyricsProviderLookup.swift) schedules and ranks provider calls, and [LyricsService](../../Airmedy/Application/Lyrics/LyricsService.swift) decides when to look up lyrics and when to save a result.

## Provider lookup architecture

```mermaid
flowchart LR
    Playback["Automatic playback lookup"] -->|"resolve"| Lyrics["LyricsService"]
    Search["Find Lyrics"] -->|"search"| Lyrics
    Lyrics -->|"Fetch or search"| Lookup["LyricsProviderLookup"]
    Lookup -->|"Read provider and format order"| Settings["LyricsPluginService"]
    Lookup -->|"Inspect enabled providers"| Store["FileLyricsPluginStore"]
    Settings -->|"Install or remove"| Store
    Lookup -->|"Call validated provider"| Lua["LuaLyricsProvider"]
```

Automatic lookup can use the highest-ranked variant for the track. For example, if a plugin returns malformed TTML and usable LRC in the same call, only the LRC reaches ranking and caching. If every timed variant is skipped, the provider reports a clean miss. Find Lyrics
shows ranked candidates so the user can choose. With the default provider
order, lrc.red ranks ahead of LRCLIB when both return LRC. If lrc.red fails and
LRCLIB returns usable LRC, the result remains available.
[LyricsService](../../Airmedy/Application/Lyrics/LyricsService.swift) ·
[LyricsProviderLookup](../../Airmedy/Application/Lyrics/LyricsProviderLookup.swift) ·
[LyricsPluginTests](../../AirmedyTests/LyricsPluginTests.swift)

## ZIP layout and API v1

Put `plugin.json` and `main.lua` at the ZIP root or together in a single top-level folder. The root pair takes precedence. Files under the selected root are retained and macOS metadata is skipped. The manifest ID determines the installed directory name even when the ZIP wrapper has a different name. [LyricsPluginArchive](../../Airmedy/Infrastructure/Lyrics/LyricsPluginArchive.swift) and [FileLyricsPluginStore](../../Airmedy/Infrastructure/Lyrics/FileLyricsPluginStore.swift) enforce the layout.

The ZIP reader accepts stored and deflated files, with limits of 2 MiB for the archive, 256 entries, 1 MiB per expanded file and 8 MiB of expanded files in total. It rejects unsafe paths, symlinks, case-insensitive duplicate file paths, file and directory collisions within the plugin root, encrypted files, ZIP64 and invalid checksums. The manifest is capped at 16 KiB.

| Surface | Contract |
| --- | --- |
| `api_version`, `type`, `entry` | Required values are the integer `1`, the string `lyrics_provider` and the string `main.lua`. |
| `id`, `name` | The ID matches `[a-z0-9][a-z0-9_-]{0,63}` and must match the directory when loaded. The display name is a nonempty string. `lrc-red` and `lrclib` are reserved for the bundled providers. |
| `version` | Optional nonblank release string displayed after the provider type in Settings. Omission or `null` leaves the version hidden. |
| `homepage` | Optional web URL shown as an external link in Settings on macOS and Android. Only HTTP(S) URLs with a host and no credentials are shown; invalid URLs do not disable the plugin. It does not grant Lua network access. |
| `allowed_hosts` | Nonempty array of lowercase host strings. Requests and redirects match a listed host exactly. |
| `formats` | Nonempty array of distinct values from `TTML`, `LQE`, `LYS`, `YRC`, `QRC`, `SPL`, `LRC`, `LYL`, and `PLAIN_TEXT`. Every returned variant must use a declared format. |
| `main.lua` | A text chunk that returns a table with callable `fetch` and `search` fields. Module initialization must succeed offline. Put network work inside the entry points. |
| `fetch(track)` | Receives `title`, `artist`, `album`, `isrc` and integer `duration_seconds`. The artist is the first credited artist, falling back to the raw artist tag. Returns a dense array of up to nine variants of one song, at most one per format. |
| `search(query)` | Receives `title`, `artist`, `isrc` and integer `duration_seconds`. Find Lyrics supplies the entered title and artist and the selected track's ISRC and duration. Returns a dense array of up to 50 candidates. |
| Result fields | Each row requires strings `title`, `artist`, `format` and `content`, plus a nonnegative number `duration_seconds`. Optional strings `id` and `credit` are the candidate ID and attribution. Content must contain non-whitespace text and fit within 1 MiB. |
| Miss and failure | Return an empty Lua table `{}` for a clean miss. A raised Lua error, malformed array, or structurally invalid row fails the provider call. A timed variant with mismatched syntax or without a nonblank playable span is skipped individually. |

### Example `plugin.json`

This manifest declares a custom provider that can return LRC and plain text. Replace `lyrics.example.com` with the exact hostname your Lua script calls.

```json
{
  "api_version": 1,
  "type": "lyrics_provider",
  "id": "example-lyrics",
  "name": "Example Lyrics",
  "homepage": "https://example.com/plugin",
  "version": "1.0.0",
  "entry": "main.lua",
  "allowed_hosts": ["lyrics.example.com"],
  "formats": ["LRC", "PLAIN_TEXT"]
}
```

The [Swift provider](../../Airmedy/Infrastructure/Lyrics/LuaLyricsProvider.swift) validates manifests and maps Lua rows to explicit formats and source strings such as `<id>-ttml`, `<id>-synced`, `<id>-plain`, and `<id>-qrc`. The [NativeLua bridge](../../Packages/NativeLua/Sources/NativeLua/NativeLua.c) checks the module, builds the input table and reads the result array. See the bundled [lrc.red](../../Airmedy/Resources/LyricsPlugins.bundle/lrc-red/main.lua) and [LRCLIB](../../Airmedy/Resources/LyricsPlugins.bundle/lrclib/main.lua) scripts for examples.

### Lua host and network access

Validation and each call run in a fresh Lua state with a 64 MiB memory limit. Validation has a one-second deadline and disables network access. A provider call has a 12-second deadline. The instruction hook observes deadlines and cancellation, and cancellation also interrupts an active HTTP request. The [NativeLua package](../../Packages/NativeLua/README.md) describes the available libraries and native setup.

- `host.request(method, url, body?, headers?)` returns the HTTP status and response body. The host accepts uppercase GET, POST, PUT, PATCH and DELETE. GET requires an omitted or nil body. The other methods accept a Lua string of up to 1 MiB. The allowed headers are `User-Agent`, `X-Client-Id` and `Content-Type`. A supplied body defaults to `application/octet-stream` if no type is set. Validation, transport and policy failures raise Lua errors. [Plugin API example](../../docs/plugins/plugin.md#lua-runtime-and-network-access)
- The [HTTP adapter](../../Airmedy/Infrastructure/Lyrics/LyricsPluginHTTP.swift) allows HTTP and HTTPS with no URL credentials or explicit port. Each request has a 10-second transport budget and a 1 MiB response cap. GET follows at most four redirects and checks each destination against the same allowlist. Other methods return 3xx responses directly, so a POST that receives 307 makes one request and returns 307 to Lua.
- The host also supplies `json_decode`, `urlencode`, `base64_decode`, `html_unescape`, `normalize`, `clean_title` and `score`. `host.installation_id` is a random UUID shared by plugins and persisted under the plugin root. Offline validation uses a placeholder UUID.

## Installation and preferences

Settings › Integrations › Lyrics sends install, remove, enablement and priority changes through [LyricsPluginsSettingsModel](../../Airmedy/Presentation/Settings/LyricsPluginsSettingsModel.swift). The model reloads the saved preferences and plugin status after an operation and surfaces failures. The service serializes management operations. [SQLiteLyricsPlugins](../../Airmedy/Infrastructure/SQLite/SQLiteLyricsPlugins.swift) saves ordered provider IDs with enablement and the global format order together in the app settings row.

- The store validates a staged copy offline and publishes it by renaming the directory into `<data directory>/plugins/lyrics/<id>/`. Installation fails if the destination already exists. A new ID is appended enabled. Installing files for an ID still present in preferences preserves its position and enablement.
- File publication and the SQLite write are separate. If saving a new preference fails, the service attempts to remove the newly installed files and reports any cleanup error with the save failure. Removal deletes files before saving preferences, so a failed save can leave a missing entry. Cached track lyrics survive removal.
- Both bundled IDs must stay in preferences and can be reordered or disabled. Settings lists configured entries as ready, missing or invalid. The store revalidates files at inspection and returns a manifest and script snapshot for the call. An edit or removal on disk affects subsequent inspections.
- The default provider order is lrc.red then LRCLIB, both enabled. Format priority wins before provider priority and ranks local sidecars within each location. For example, a TTML result from LRCLIB wins over an LRC result from lrc.red. [Lyrics](../lyrics/README.md)
- Format Priority shows one list in default order: TTML, LQE, LYS, YRC, QRC, SPL, LRC, LYL, and plain text. Every format can move to any position by drag or keyboard. Saved priorities keep their order, and missing formats are appended in default order. An untouched preference from the original three-format release loads the full default list. For example, moving LRC above TTML lets an LRC result beat a TTML result. Built-in providers declare their own subsets of the API formats.

## Automatic provider lookup

This sequence starts when playback needs lyrics and the current local and cached sources do not satisfy the request. An explicit refresh also reaches the providers. The Lua and HTTP lanes show one of the calls that can run concurrently. The application saves only the highest-ranked result by library track ID. [PlaybackService](../../Airmedy/Application/Playback/PlaybackService.swift) publishes the outcome to playback subscribers. [SQLiteLyrics](../../Airmedy/Infrastructure/SQLite/SQLiteLyrics.swift) updates provider content, source, explicit format and credit while preserving the embedded lyric.

```mermaid
sequenceDiagram
    participant P as PlaybackService
    participant L as LyricsService
    participant D as SQLiteStore
    participant F as LocalLyricsFiles
    participant Q as LyricsProviderLookup
    participant M as LyricsPluginService
    participant S as FileLyricsPluginStore
    participant U as Lua provider
    participant H as HTTP adapter
    P->>L: Resolve current track
    L->>D: Read local preferences and stored lyrics
    D-->>L: Preferences and lyrics
    L->>F: Read local sidecar
    F-->>L: Sidecar or miss
    Note over L: Continue to providers when resolution needs a lookup
    L->>Q: Fetch lyrics for the track
    Q->>M: Read provider and format order
    M->>D: Load plugin preferences
    D-->>M: Saved preferences
    M-->>Q: Preferences for lookup
    Q->>S: Inspect enabled providers
    S-->>Q: Validated snapshots or inspection failures
    Q->>U: Invoke fetch(track)
    opt Plugin requests lyrics
        U->>H: Request declared host
        H-->>U: Status and body or error
    end
    U-->>Q: Variants, empty array or error
    alt Ranked result available
        Q-->>L: Variants, best first
        L->>D: Save best variant for track ID
        D-->>L: Saved
        L-->>P: Lyric in effective source order
    else No usable result
        Q-->>L: Empty array or lookup error
        L-->>P: Existing lyric, no lyric on a clean miss, or failure
    end
```

The lookup runs up to three provider calls at once. After inspection, it gives the calls a 34-second shared budget and a 12-second deadline per call. Fetch can finish as soon as the remaining providers' declared formats and priority cannot beat the best result. Find Lyrics uses the same scheduling, gathers candidates within the budget, and tries to reread preference order before sorting. When the user selects a result, [FindLyricsModal](../../Airmedy/Presentation/Playback/FindLyricsModal.swift) sends it through playback to save it.

A usable result survives another provider's failure or the lookup deadline. With no result, clean misses return an empty array and any recorded failure throws, including an enabled provider that was missing or invalid. Lookup cancels outstanding calls on exit and discards results on caller cancellation. Playback cancels superseded resolution when the track changes, a refresh replaces the request, or the user selects lyrics for the current track. A failed automatic lookup or cache write can fall back to an existing local or cached lyric. Without one, playback reports the failure.

## Verification

[LyricsPluginTests](../../AirmedyTests/LyricsPluginTests.swift) covers ZIP validation, installation and rollback, Lua inputs and results, HTTP policy, ranking, fallback, and cancellation. The same file's `LyricsPlaybackTests` covers provider cache persistence and manual selection during an automatic fetch. For changes to the provider contract, use the focused `AirmedyTests/LyricsPluginTests` and relevant `AirmedyTests/LyricsPlaybackTests` cases. Live provider availability and results require a separate lookup with the native app because the scripted provider tests use controlled HTTP responses. [Verification guide](../../.agents/skills/airmedy-verify/references/VERIFICATION.md)
