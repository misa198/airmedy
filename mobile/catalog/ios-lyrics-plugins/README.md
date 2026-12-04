# iOS Lyrics Plugins

iOS runs desktop API v1 lyrics provider plugins through the shared
`LyricsPluginService` in `sharedLogic`, the same service Android uses. The
service owns provider order, enablement, format priority, the 34-second lookup
budget, the 12-second provider timeout, three concurrent providers and ranking.
Swift implements its ports; it keeps no copy of those rules.

## Ownership

| Concern | Owner |
| --- | --- |
| Preferences codec (`LyricsPluginPreferences.decode` / `encode`) and ranking | `sharedLogic` commonMain |
| Fetch acceptance through `PrepareLyrics`, enum lookup | [IosLyricsPlugins](../../sharedLogic/src/iosMain/kotlin/me/misa198/airmedy/interop/IosLyricsPlugins.kt) |
| Files, manifest, installation ID (`LyricsPluginStore`) | [IOSLyricsPluginStore](../../iosApp/iosApp/Lyrics/Plugins/IOSLyricsPluginStore.swift) |
| Saved preferences (`LyricsPluginSettings`), key `lyrics_plugin_preferences` | `IOSLyricsPluginSettings`, same file |
| ZIP reading | [LyricsPluginArchive](../../iosApp/iosApp/Lyrics/Plugins/LyricsPluginArchive.swift) |
| Lua sandbox and host functions | [LuaPluginRuntime](../../iosApp/iosApp/Lyrics/Plugins/LuaPluginRuntime.swift) and the mobile [NativeLua](../../NativeLua/README.md) package |
| `host.request` | [LyricsPluginHTTP](../../iosApp/iosApp/Lyrics/Plugins/LyricsPluginHTTP.swift), [PlainHTTPPluginClient](../../iosApp/iosApp/Lyrics/Plugins/PlainHTTPPluginClient.swift) |
| Settings UI | [LyricsSettingsView](../../iosApp/iosApp/Features/Settings/LyricsSettingsView.swift), [LyricsPluginSettingsModel](../../iosApp/iosApp/Lyrics/LyricsPluginSettingsModel.swift) |

Android and iOS share the mobile copy of the C bridge (`mobile/NativeLua`). The
bundled LRCLIB and lrc.red plugins come from the root `plugins/LyricsPlugins.bundle`,
which every build (macOS, Android, iOS) packages. `AppDependencies` builds one app-scoped service and
settings model.

## Behavior

- Bundled plugins load from the app bundle. Installed plugins live under
  Application Support `plugins/lyrics/<id>`, with one `.installation-id` UUID
  shared by every plugin. Paths are read without following symlinks; a missing
  file reports the provider as Missing, any other failure as Invalid.
- Install reads at most 2 MiB from the picked ZIP. The archive, manifest and
  host rules match Android: central-directory ZIP with stored or deflated
  entries, checksums, safe relative paths, `__MACOSX` and `.DS_Store` skipped,
  `plugin.json` plus `main.lua` at the root or in one top-level folder, a valid
  ID that is not bundled, a string `version`, exact lowercase hosts and declared
  formats. Files are staged, the script is validated, then the folder is
  renamed into place without replacing an existing plugin.
- Each call runs on its own 8 MiB-stack thread in a fresh state with a 64 MiB
  memory cap: validation 1 s without HTTP, lookups 12 s. `host.request` allows
  HTTP(S) to the manifest's hosts only, without credentials or ports. It sends
  only `User-Agent`, `X-Client-ID` and `Content-Type`, follows at most four GET
  redirects that pass the same check, times out after 10 s and caps bodies at
  1 MiB. HTTPS uses an ephemeral `URLSession`; plain HTTP uses `NWConnection` so
  App Transport Security stays on for the rest of the app.
- Results must use a declared format and non-blank content; fetch returns at
  most one variant per format. Variants the shared parser rejects are dropped.

## Settings

Lyrics Settings (Settings › Integration › Lyrics) stores the preferred source
(`lyrics_preferred_source`: `desktop` or `auto_fetch`). Providers show the
name, Built-in or Installed, the manifest version and a homepage link. Each
has an enable switch, reorders by dragging, and installed providers can be
deleted with a swipe. VoiceOver offers Move up, Move down and Delete actions.
Install plugin opens the Files picker for a ZIP. A swipe over the format card
scrolls the page. Press and hold a format row to drag it vertically within the
card. For example, dragging LRC past the top edge stops the row at the first
position. VoiceOver offers Move up and Move down for formats.
One operation runs at a time. A failed load or save shows an inline message
with Retry for loads, and a failed install shows an alert.

Playback lookup and Find Lyrics use the service through `TrackLyricsService`;
see [iOS Player › Lyrics](../ios-player/README.md#lyrics).

## Verification

```bash
bash scripts/fetch-lua.sh mobile
cd mobile/iosApp
xcodebuild test -project iosApp.xcodeproj -scheme Airmedy \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -only-testing:iosAppTests/LyricsPluginTests
```

`LyricsPluginTests` runs the bundled scripts in the real sandbox with stubbed
HTTP, installs and removes a ZIP plugin, checks unsafe archives, manifests,
host helpers, the 12-second timeout and the settings model.
