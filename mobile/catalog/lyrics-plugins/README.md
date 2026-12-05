# Lyrics plugins

Airmedy for Android and iOS installs and runs Lua lyrics providers that implement API v1. The shared `LyricsPluginService` owns provider management and lookup. Each app supplies files, preferences, and transport. [Lyrics](../lyrics/README.md) covers when playback requests a lookup, how Find Lyrics uses the results, and what happens to the saved lyric.

## Shared contract

| Component | Responsibility |
| --- | --- |
| `LyricsPluginService` | Serializes management, selects enabled providers, bounds lookup work, and ranks variants. |
| `LyricsPluginStore` | Inspects built-in and installed providers, validates and publishes ZIP installs, and removes installed files by manifest ID. |
| `LyricsPluginSettings` | Reads and saves the ordered provider IDs with enabled flags and the global format order through the shared preference codec. |
| `LyricsPluginProvider` | Runs a validated script for fetch or search and returns variants with explicit format and credit. |

[Shared service, ports, and preferences](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/lyrics/LyricsPluginService.kt)

### Lookup and ranking

```mermaid
sequenceDiagram
    autonumber
    participant Caller as Playback lyrics service
    participant Service as LyricsPluginService
    participant Settings as LyricsPluginSettings
    participant Store as LyricsPluginStore
    participant Provider as LyricsPluginProvider
    Caller->>Service: Fetch with track metadata and acceptance check
    Service->>Settings: Read enabled providers and priorities
    Service->>Store: Inspect enabled providers
    Store-->>Service: Validated providers and declared formats
    Service->>Provider: Run lookup with up to three providers active
    Provider-->>Service: Variants that match their declared formats
    Service->>Service: Apply PrepareLyrics acceptance check
    alt Accepted results
        Service-->>Caller: Ranked variants
    else Clean miss
        Service-->>Caller: Empty list
    else Failure with no accepted result
        Service-->>Caller: LyricsPluginException
    end
```

- Fresh settings enable lrc.red ahead of LRCLIB. Format priority defaults to **TTML → LQE → LYS → YRC → QRC → SPL → LRC → LYL → plain text**. Format wins before provider order. For example, LRCLIB's LRC outranks lrc.red's plain text by default. If both return LRC, lrc.red wins the tie until the provider order changes. Formats can be reordered, and every supported format participates. [Shared ranking and defaults](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/lyrics/LyricsPluginService.kt) · [lrc.red manifest](../../../plugins/LyricsPlugins.bundle/lrc-red/plugin.json) · [LRCLIB manifest](../../../plugins/LyricsPlugins.bundle/lrclib/plugin.json)
- Both Lua adapters require nonblank content and a manifest-declared format. Fetch allows at most one variant per format. The adapters discard content that fails the shared format check before ranking. For example, a QRC result labeled LYL is dropped while a correctly labeled QRC variant stays eligible. Automatic fetch also requires successful preparation through `PrepareLyrics`. [Android Lua runtime](../../androidApp/src/main/kotlin/me/misa198/airmedy/lyrics/LuaPluginRuntime.kt) · [iOS provider](../../iosApp/iosApp/Lyrics/Plugins/IOSLyricsPluginStore.swift) · [iOS fetch interop](../../sharedLogic/src/iosMain/kotlin/me/misa198/airmedy/interop/IosLyricsPlugins.kt)
- Lookup has a 34-second budget, runs up to three providers concurrently, and gives each provider call 12 seconds. Fetch stops scheduling more work and cancels active calls when their declared formats cannot improve the best accepted result. Search collects available candidates and rechecks priorities before sorting, falling back to the initial preferences if the reread fails. A provider failure or lookup timeout preserves results already collected. For example, an accepted LRC survives another provider timing out, while a lookup with only a timeout reports an error. Caller cancellation discards the lookup. [Lookup and failure tests](../../sharedLogic/src/commonTest/kotlin/me/misa198/airmedy/lyrics/LyricsPluginServiceTest.kt)

### ZIP installation

1. **Select the root.** A root-level `plugin.json` and `main.lua` take precedence. Otherwise exactly one first-level folder must contain both files. For example, `Provider/plugin.json` and `Provider/main.lua` select `Provider/`, retain `Provider/lib/util.lua`, and leave out a sibling `notes.txt`. Two equally eligible wrappers or a pair nested two levels deep fail.
2. **Validate the archive and manifest.** Both readers check central-directory ZIP entries, local headers, paths, sizes, and CRC-32. They accept stored or deflated files, reject unsafe paths, symlinks, and case-insensitive duplicate file names, and skip `__MACOSX/` and `.DS_Store` metadata. Limits are 2 MiB per ZIP, 256 entries, 1 MiB per file, 8 MiB expanded in total, and 16 KiB for the selected manifest. The manifest requires API version `1`, type `lyrics_provider`, entry `main.lua`, a valid provider ID, exact lowercase hosts, and supported, distinct formats. If present, `version` is a nonblank string. The built-in IDs `lrc-red` and `lrclib` are reserved.
3. **Stage and publish.** The store validates the staged script offline and renames the directory into place. An existing destination causes install to fail. The service appends a new provider enabled at the end. If an ID is already in preferences but its files are missing, reinstalling preserves its position and enabled flag.

[Android archive and store](../../androidApp/src/main/kotlin/me/misa198/airmedy/lyrics/AndroidLyricsPlugins.kt) · [iOS archive](../../iosApp/iosApp/Lyrics/Plugins/LyricsPluginArchive.swift) · [iOS store](../../iosApp/iosApp/Lyrics/Plugins/IOSLyricsPluginStore.swift)

### Lua and HTTP

Both apps package lrc.red and LRCLIB from the root bundle and compile the mobile `NativeLua` C bridge. Each validation or lookup uses a fresh Lua state with a 64 MiB Lua allocation limit. Validation has one second and disables HTTP. Lookup uses the provider's 12-second deadline. The native instruction hook checks for timeout or cancellation, and cancellation can interrupt an active request. [Bundled plugins](../../../plugins/LyricsPlugins.bundle) · [NativeLua bridge](../../NativeLua/README.md)

Keep `host.request` behavior aligned across OkHttp and `LyricsPluginHTTP`. HTTP(S) requests and redirected targets must match a declared host exactly, with no URL credentials or explicit port. GET takes no body. POST, PUT, PATCH, and DELETE can send up to 1 MiB. The Lua header allowlist is `User-Agent`, `X-Client-ID`, and `Content-Type`. The transport caps responses at 1 MiB and allows up to 10 seconds within the Lua deadline. GET can follow up to four checked redirects. For example, a PATCH receiving 307 returns that status and body to Lua after one request. [Android HTTP adapter](../../androidApp/src/main/kotlin/me/misa198/airmedy/lyrics/LyricsPluginHttp.kt) · [iOS HTTP adapter](../../iosApp/iosApp/Lyrics/Plugins/LyricsPluginHTTP.swift) · [Plugin network API](../../../docs/plugins/plugin.md#lua-runtime-and-network-access)

## Android

`AirmedyApplication` provides the process-scoped service. Gradle packages the bundled manifests and scripts as assets. The Lua runtime loads the C bridge through JNI and uses OkHttp for `host.request`. For example, LRCLIB's bundled script is read from the `lyrics-plugins/lrclib/` asset directory. [Application](../../androidApp/src/main/kotlin/me/misa198/airmedy/AirmedyApplication.kt) · [Gradle packaging](../../androidApp/build.gradle.kts) · [JNI bridge](../../androidApp/src/main/cpp/lyrics_plugin_jni.cpp)

In Settings → Integration → Lyrics, hold a grip to lift its row, then drag to reorder providers or formats; a confirm haptic marks the lift and each row the dragged row passes, and moving before the hold completes scrolls the page. While a row is held the page does not scroll, so lifting the finger cannot fling it. Rows keep their identity across a drop, so the page keeps its scroll position, and the card shows the dropped order at once instead of redrawing the old order until the new one arrives. Saving a switch or a new order keeps the controls enabled; actions sent before the save finishes are ignored, and install, removal, and reload still disable the cards. Toggle individual providers, or swipe an installed provider to reveal Delete. The rows show the provider type and any available manifest version and homepage. **Install plugin** opens the system file picker. For example, turning LRCLIB off leaves it visible in Settings and skips it on the next lookup. [Provider and format cards](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/screens/LyricsPluginCards.kt) · [Settings ViewModel](../../androidApp/src/main/kotlin/me/misa198/airmedy/lyrics/LyricsPluginSettingsViewModel.kt)

## iOS

`AppDependencies` creates one shared service and settings model. Xcode copies the root provider bundle and links `NativeLua` as a local Swift package. Lua calls use the C bridge, with ephemeral `URLSession` for HTTPS and an `NWConnection` client for permitted plain HTTP. For example, a declared plain HTTP endpoint is handled by the plugin transport without an app-wide App Transport Security exception. [Composition](../../iosApp/iosApp/iOSApp.swift) · [Xcode resources](../../iosApp/iosApp.xcodeproj/project.pbxproj) · [Lua runtime](../../iosApp/iosApp/Lyrics/Plugins/LuaPluginRuntime.swift) · [Plain HTTP client](../../iosApp/iosApp/Lyrics/Plugins/PlainHTTPPluginClient.swift)

Settings → Integration → Lyrics uses the Files picker for ZIPs and supports provider switches and VoiceOver move and delete actions. Hold a provider's grip, or press and hold a format row, to lift it and drag it within its card; moving before the hold completes scrolls the page. Swipe an installed provider left to reveal Delete. A selection haptic marks the lift and each row the dragged row passes. For example, dragging LRC past the top edge stops it at the first position. Both apps run one settings operation at a time, show load or save errors inline with Retry for failed loads, and show an alert for failed installs. [Lyrics Settings](../../iosApp/iosApp/Features/Settings/LyricsSettingsView.swift) · [iOS settings model](../../iosApp/iosApp/Lyrics/LyricsPluginSettingsModel.swift) · [Android settings cards](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/screens/LyricsPluginCards.kt)

## Persistence and lifecycle

| State | Android | iOS |
| --- | --- | --- |
| Installed provider files | `filesDir/plugins/lyrics/<id>/`. [Android store](../../androidApp/src/main/kotlin/me/misa198/airmedy/lyrics/AndroidLyricsPlugins.kt) | Application Support `plugins/lyrics/<id>/`. [iOS store](../../iosApp/iosApp/Lyrics/Plugins/IOSLyricsPluginStore.swift) |
| Provider and format priorities | Lyrics DataStore, `lyrics_plugin_preferences`. [Android settings adapter](../../androidApp/src/main/kotlin/me/misa198/airmedy/lyrics/AndroidLyricsPlugins.kt) | `UserDefaults`, `lyrics_plugin_preferences`. [iOS settings adapter](../../iosApp/iosApp/Lyrics/Plugins/IOSLyricsPluginStore.swift) |

- One random `.installation-id` UUID under the plugin root is shared by all providers on that app installation. Removing one provider leaves the UUID available to the remaining providers. Store inspection validates the expected files without following symlinks for installed providers. For example, a missing installed script is reported as Missing, while a malformed manifest is Invalid.
- Android passes the legacy `enable_lrclib` setting to the shared decoder until plugin preferences are first saved. A legacy value of `false` therefore starts LRCLIB disabled if no saved JSON exists. iOS supplies no legacy toggle. Both preserve saved format order and append newly supported formats in default order. For example, a saved order beginning with LRC stays LRC-first after an upgrade. [Preference codec tests](../../sharedLogic/src/commonTest/kotlin/me/misa198/airmedy/lyrics/LyricsPluginPreferencesCodecTest.kt)
- Once publishing or removal starts, caller cancellation lets the management operation finish. If an install publishes files but cannot save the new preference, the service attempts to remove the installed files and reports the failure. Removal deletes the files first. If saving the updated order fails, the provider can remain listed as Missing. A preference change affects subsequent lookups. Saved lyrics remain available through the [lyrics cache](../lyrics/README.md#persistence-and-lifecycle). [Management failure tests](../../sharedLogic/src/commonTest/kotlin/me/misa198/airmedy/lyrics/LyricsPluginServiceTest.kt)

## Desktop interop

The [desktop API v1 contract](../../../catalog/lyrics-plugins/README.md#zip-layout-and-api-v1) and [plugin author guide](../../../docs/plugins/plugin.md) define provider packaging and the Lua API. For example, the same LRCLIB manifest and script ship in the desktop and both mobile bundles. Each mobile app runs providers directly using its own settings and installation ID. [Desktop-synced lyrics and mobile lookup](../lyrics/README.md)

## Invariants

- Manifest ID identifies the installed folder and the preference entry. Built-in IDs can be disabled or reordered and remain in preferences.
- Validate archives, manifests, results, and every HTTP destination at the platform boundary. Keep lookup scheduling and ranking in `LyricsPluginService`.
- Preserve the chosen variant's explicit format and credit when handing it to playback or Find Lyrics. [Android lookup](../../androidApp/src/main/kotlin/me/misa198/airmedy/lyrics/AndroidLyricsService.kt) · [iOS lookup](../../iosApp/iosApp/Lyrics/TrackLyricsService.swift)

## Verification

Run the shared tests from the repository root. They cover order, legacy preferences, management rollback, concurrency limits, partial results, and cancellation.

```bash
rtk proxy ./mobile/gradlew -p mobile :sharedLogic:testAndroidHostTest \
  --tests 'me.misa198.airmedy.lyrics.LyricsPlugin*Test'
```

To exercise the real Lua JNI bridge with fake provider HTTP and the Android HTTP adapter over loopback, select a JDK in `JAVA_HOME` and run from the repository root. Use `libairmedy_lyrics.so` on Linux. [Android adapter tests](../../androidApp/src/test/kotlin/me/misa198/airmedy/lyrics/AndroidLyricsPluginsTest.kt)

```bash
rtk proxy cmake -S mobile/androidApp/src/main/cpp -B mobile/androidApp/build/lyrics-plugin-host
rtk proxy cmake --build mobile/androidApp/build/lyrics-plugin-host
rtk proxy ./mobile/gradlew -p mobile :androidApp:testDevDebugUnitTest \
  --tests me.misa198.airmedy.lyrics.AndroidLyricsPluginsTest \
  -PlyricsHostLibrary=androidApp/build/lyrics-plugin-host/libairmedy_lyrics.dylib
```

The iOS suite exercises bundled scripts in the real sandbox with stubbed HTTP and checks ZIP install and removal, timeouts, and settings. On an authorized simulator or device, use a known-valid ZIP to verify picker access, priority changes after relaunch, removal, and Find Lyrics. [iOS plugin tests](../../iosApp/iosAppTests/LyricsPluginTests.swift) · [Android plugin controls test](../../androidApp/src/androidTest/kotlin/me/misa198/airmedy/ui/screens/IntegrationContentTest.kt)

```bash
rtk proxy bash scripts/fetch-lua.sh mobile
rtk proxy xcodebuild test -project mobile/iosApp/iosApp.xcodeproj -scheme Airmedy \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -only-testing:iosAppTests/LyricsPluginTests
```
