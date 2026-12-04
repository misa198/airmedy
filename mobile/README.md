# Airmedy Mobile

Android-first Kotlin Multiplatform mobile app for Airmedy. The application is
currently independent from the desktop app; it does not share the desktop
database, Wails bindings, or Remote API.

## Status

- Android development is active and uses native Jetpack Compose UI.
- Android supports API 31 (Android 12) and newer; this baseline allows the
  floating navigation to use true backdrop blur.
- Android compiles against API 37.1 and targets API 37 (Android 17).
- `sharedLogic` is the future cross-platform business-logic module.
- iOS is intentionally frozen. Do not modify `iosApp` or iOS targets unless a
  task explicitly enables iOS work.

See [AGENTS.md](AGENTS.md) for the mandatory engineering rules and cleanup
sequence.

Android Compose UI architecture and reusable components are documented in the
[mobile UI catalog](catalog/ui/README.md).

## Module boundaries

```text
androidApp
  Android-only Compose screens, ViewModels, navigation, resources, and adapters
      |
      v
sharedLogic
  Common models, use cases, ports, validation, and business rules
```

## Navigation

The floating Home, Insight, Library, and Settings destinations each own an
independent Android UI stack. Switching destinations preserves the currently
open page in every other stack. Stack changes within a destination use the
standard page transition; switching destination stacks changes the title and
content together while the floating navigation remains in place.

On iOS, Home, Insight, and Settings have pinned large-title headers that blur
the content scrolling underneath. The Library stack uses the system navigation
bar throughout, with a pinned large title at its root. Pushed pages use the
system navigation bar.

The iOS Home tab shows Keep listening, Most played, and You seem to have
forgotten in horizontally scrolling track grids.
See the [iOS Home UI contract](catalog/ios-library/README.md#home).

The iOS Insight tab shows library growth, audio quality, listening history,
and artist and track rankings.
See the [iOS Insight contract](catalog/ios-insight/README.md).

The iOS Library tab opens a plain list with Search, Artists, Albums,
Tracks, Genres, Composers, and Playlists. Search finds tracks, albums, artists,
playlists, and composers in the synced library. Results open on the Library
tab's navigation stack or play from the ranked tracks. Recently Added
appears below these links when the active library snapshot contains tracks.
See the [iOS Library UI contract](catalog/ios-library/README.md).

iOS plays synced tracks with AVAudioEngine and SFBAudioEngine 0.14.0 (a Swift
package dependency of the iOS target). It shares the queue, listening and
normalization rules with Android through `sharedLogic`, and supports gapless
playback, crossfade, the 10-band equalizer, background audio, remote commands
and session restore. See the [iOS player contract](catalog/ios-player/README.md).
iOS runs lyrics provider plugins through the shared `LyricsPluginService` with
the same `mobile/NativeLua` sandbox as Android and the bundled plugins in the root `plugins/` folder. Fetch the Lua sources once with
`bash ../scripts/fetch-lua.sh mobile` (from `mobile/`) before
building. See the [iOS lyrics plugin contract](catalog/ios-lyrics-plugins/README.md).
Run the iOS unit tests from `iosApp/` with
`xcodebuild test -project iosApp.xcodeproj -scheme Airmedy -destination 'platform=iOS Simulator,name=iPhone 17'`.

`sharedLogic` must remain UI- and platform-neutral. Android implements its ports
inside `androidApp`. When iOS work is authorized, it will have native SwiftUI and
its own adapters while using the same shared business contracts.

The mobile pairing and library-sync protocols are implemented in `sharedLogic`:
QR parsing, MQTT topic construction, signed request/response validation, sync
request/receipt validation, and transfer ordering. Android supplies Room mirror
storage, authenticated HTTP asset pulling, MQTT, notifications, and the
`dataSync` foreground service. The service temporarily borrows the app-owned
MQTT session during an active transfer, then returns it connected, so the
desktop starts a plan only after Android is already online.
A playlist reconciliation request opens every desktop Sync, so Android starts
the same service then (while the app is visible) to wait for the plan with a
partial wake lock: turning the screen off while the desktop prepares no longer
freezes the session. The wait ends when the plan arrives, the session drops,
reconciliation fails, or after 10 minutes; if Android refuses the start, the
screen must stay on as before.
Android supplies camera, encrypted identity storage, and Compose UI adapters.
Besides scanning the QR, the pairing payload can arrive as the
`airmedy://pair/v2?...` link copied from the desktop: opening the link launches
Sync Settings and pairs (waiting for Local Network permission if needed), and the
scanner can paste it from the clipboard. Both paths use the same QR parser.
If the active playback track is absent from an activated library snapshot,
Android stops playback and clears its queue.
Android reconnects to the paired desktop only while the app is visible. On app
start or return to the foreground, when the default network becomes available or
changes, after a lost session and when Sync Settings opens, it waits briefly for
the burst to settle, then tries the last route on which the desktop accepted a
session (else the QR route) once, without background retries. In parallel it
browses for the desktop's `_airmedy-pair._tcp` record for at most 15 seconds and
connects to a matching discovered route. Discovery and retries stop once a
session connects or the app is hidden. The MQTT keep-alive is 15 seconds, and
while visible Android closes the session as soon as its default network is lost
or replaced, then reconnects. An open session survives 5 minutes in the
background, then closes to stop keep-alive wakeups. It stays open without that
limit while a foreground sync runs, a playlist reconciliation is handled or the
desktop prepares a plan. When the hold ends, for example after a signed
`library.sync.aborted` notice, the full timeout starts again.
The verified route is stored apart from the QR route and cleared on Unpair. The
connection state drives the desktop Online/Offline badge and provides the
transport boundary for library sync messages. See the [macOS pairing contract](../catalog/mobile-sync/README.md#pairing)
for trust, wire messages and revocation.

Each activated library snapshot also carries `library_analysis_enabled`, the
source of truth for Mood Radio on both platforms. Changing the desktop setting
takes effect on the next completed sync. See the
[iOS Mood Radio contract](catalog/ios-player/README.md#mood-radio).

Track and album documents carry `release_date` and `original_date` as sent by
the macOS desktop (`YYYY`, `YYYY-MM` or `YYYY-MM-DD`; empty when unknown) and
no `year`. The raw snapshot keeps both partial dates; albums fall back to the
release date when the original date is missing, and the displayed Year derives
from the release date. See the [macOS date rules](../catalog/metadata/README.md)
and the [macOS sync contract](../catalog/mobile-sync/README.md).

Desktop lyric documents are `{track_id, content, source, format, meta}`.
Android keeps the explicit format and `meta.credit` in the shared `Lyric`.
Empty and unknown format strings stay untagged. Android advertises support for
SPL, YRC, QRC, LYL, LYS and LQE in its sync hello so current desktops can include
these formats in snapshots. For example, a selected `Song.yrc` syncs as `YRC`.
See the [sync contract](../catalog/mobile-sync/README.md#wire-authorization-and-acknowledgements) and [Lyrics](#lyrics).

On Android 17 and newer, open Sync Settings and allow local network access
before pairing or connecting to a desktop. If permission is permanently denied,
the Sync screen offers app settings. Permission is checked again when the app
resumes; granting it reconnects the saved QR route, while revoking it stops
discovery, MQTT, and active sync work. Pairing and downloaded music are retained,
so offline playback remains available. Android 12–16 need no new permission.

## Appearance

Appearance Settings offers System, Light, Dark, and OLED themes. OLED keeps
Dark's foreground and accent colors, uses pure black app and player base
backgrounds, and darkens card/glass surfaces. The selection persists locally.

## Fullscreen player layouts

Playback Settings offers Solid and Living artwork (default) backgrounds.
Living artwork animates colors extracted from the playing cover, slows while
paused, and blends with song transitions when artwork blending is enabled.
It applies to Phone, Wide and Square Lyrics/Queue; Square Main always keeps its
cropped artwork background. The selection persists locally on Android.

The Android fullscreen player adapts to its available window size in dp after
system-bar and display-cutout insets. Safe widths below 360dp always use Square,
including tall, narrow cover-screen windows. It has three layouts: Square for small
near-square windows and landscape windows without room for two columns,
Phone for large square and portrait windows, and Wide for landscape windows at least
840dp wide and 400dp high. Wide requires width greater than height; rotating a
large portrait window can therefore switch Phone to Wide. Windows at least
600dp wide and 480dp high use Phone when square or portrait. Wide uses equal columns: artwork,
metadata and controls on the left; Lyrics or Queue on the right. Lyrics is the
default and the active panel cannot be closed. Its drag handle is centered above
both columns. Phone and Wide always show the volume slider and output switcher.
When width/height reaches 0.60 (using half the width in Wide), control gaps shrink
to free space for artwork instead of hiding volume.
At safe heights of at least 480dp, Wide centers both columns in a group capped at
1280dp. Artwork grows to the metadata/control group width or the remaining
height, whichever is smaller; it has no separate fixed size cap.
The column gap grows linearly from 0dp at 840dp safe width to 48dp at 1280dp,
then stays fixed. The background continues to fill the window.
Wide with at least 1280×720dp safe space also tops up each vertical system inset
to a minimum of 32dp before the existing content spacing; larger insets are
preserved. This provides breathing room on large windows such as DeX without
assuming a particular device or display density.
Below 480dp safe height, Wide keeps its full-width columns, reduces spacing and places artwork beside metadata
above the controls.

Wide supports swipe left for Next and right for Previous in the left column's
artwork/metadata region, using Phone's thresholds, haptics, and metadata drag
feedback. This applies to both the stacked and compact side-by-side arrangements
and remains available with either Lyrics or Queue open. The controls below and
the right panel do not receive track-swipe gestures. Resize, layout changes, and
fullscreen dismissal cancel active swipes; swipe-down still dismisses the player.

Wide at least 480dp high uses slightly larger lyrics: 28sp synced lyrics and
20sp secondary/plain lyrics. At 1280×720dp safe space or larger, both lyric font
sizes and line heights scale by 1.6 (44.8sp synced and 32sp secondary/plain).
Resizing below either threshold restores regular Wide typography.
Compact Wide, Phone, and Square keep their sizes.
Smaller near-square windows show one of Main, Lyrics, or Queue, with a persistent
top drag handle and bottom Lyrics/Queue buttons. Main places metadata near the
top and seek/playback controls near the bottom over cropped, darkened artwork;
Lyrics and Queue retain the colored player backdrop. Tapping the selected panel
button returns to Main. Square has no volume slider or output switcher.

Square Main supports swipe left for Next and right for Previous using Phone's
thresholds and haptic feedback. The entire content, including margins and gaps
between controls, is swipeable except the progress slider and button touch
targets (including disabled buttons and the interactive quality badge). Exclusion
is determined at pointer-down and remains in effect until release. Lyrics and
Queue do not support track swipes in Square. Panel/layout changes and dismissal
cancel transient swipes; vertical swipe-down still dismisses the player.

Phone retains volume in Main, Lyrics and Queue at every window size.
Its horizontal content padding stays at 20dp on narrow or tall windows. At safe
widths of at least 600dp and width/height of at least 0.60, padding becomes 10%
of safe width per side across Main, Lyrics and Queue.
Large square windows use
the same Phone artwork and metadata placement. Landscape windows below the
Wide minimum size use Square, avoiding a tiny Phone cover above the controls.
Detection does not depend on device brand, physical inches, or hinge angle.
Fold posture does not split the player into hinge-aware panes yet.
The Android app stays portrait below 600dp smallest width. At 600dp and above
(tablets and large foldable screens), it follows the system auto-rotate setting.
This policy applies throughout the app, including fullscreen playback. Back and swipe-down close every player layout.

## Prerequisites

- JDK 21. The [Gradle Wrapper](gradle/wrapper/gradle-wrapper.properties) pins
  Gradle, and the [version catalog](gradle/libs.versions.toml) pins AGP, Kotlin,
  Compose, and the app libraries.
- Android SDK Platform 37.1, NDK 30.0.16248370, and CMake 3.22.1.
  Install these with Android Studio's SDK Manager or run
  `sdkmanager 'platforms;android-37.1' 'ndk;30.0.16248370' 'cmake;3.22.1'`.
- Open `mobile/` in Android Studio or set `sdk.dir` in
  `mobile/local.properties`. See [local.properties.example](local.properties.example).

## Commands

Build the [FFmpeg libraries](#ffmpeg-player-build) before assembling the app.
Run from `mobile/`:

```bash
./gradlew :androidApp:assembleDevDebug
./gradlew :androidApp:assembleProdDebug
./gradlew :sharedLogic:testAndroidHostTest
```

The Android app has two installable variants: `dev` uses application ID
`me.misa198.airmedy.app.dev`; `prod` uses `me.misa198.airmedy.app`. This allows both
variants to be installed on the same device, alongside the legacy Airmedy app
(`me.misa198.airmedy`, `me.misa198.airmedy.dev`). These IDs are distinct apps: data and
pairings are not migrated from the legacy app, which must be paired again. The Kotlin
namespace stays `me.misa198.airmedy`; it is independent of the application ID.

### Android versioning

Android CI, Android Build, and Android Release run on GitHub's `ubuntu-26.04` x64
runner and cross-compile native libraries for `arm64-v8a` Android devices.

Android releases use a three-part `versionName` and a monotonically increasing
`versionCode`. To bump both values, run this from the repository root:

```bash
task bump-mobile-version VERSION=0.0.2
```

The command accepts only `X.Y.Z` versions and increments `versionCode` by one.
The Android Tag workflow accepts Android 2.0.0 and later, commits the version bump
to `master`, and creates an `android-vX.Y.Z` tag, such as `android-v2.0.0`. It
dispatches Android Release for that tag. The automated bump uses `GITHUB_TOKEN`, so
it does not trigger a separate Android CI run. Published 1.x releases retain their
`mobile-vX.Y.Z` tags.

### iOS versioning and builds

iOS CI, iOS Build, and iOS Release run on the `xcode-27` runner with Xcode 27.2.
They build without an Apple Developer account: the result is an unsigned
arm64 IPA that AltStore, SideStore, Sideloadly, or TrollStore re-sign on install.
Build one locally from the repository root after `bash scripts/fetch-lua.sh mobile`:

```bash
bash scripts/build-ios-ipa.sh Release dist/Airmedy-ios-unsigned.ipa
```

Debug builds use the bundle identifier `me.misa198.airmedy.Airmedy.dev` and the
display name "Airmedy Dev", so they install beside the Release app
(`me.misa198.airmedy.Airmedy`). Each app keeps its own data, pairing identity,
and Keychain items. Both register the `airmedy://` URL scheme, so with both
installed iOS chooses which one opens a pairing link or the Last.fm sign-in
callback. Scan pairing QR codes from the intended app.

`MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in
`iosApp/Configuration/Config.xcconfig` set the iOS version and build number. To
bump both, run `bash scripts/bump-ios-version.sh 1.0.1`; it accepts only `X.Y.Z`
and increments the build number by one. The iOS Tag workflow commits the bump
to `master`, creates an `ios-vX.Y.Z` tag, and dispatches iOS Release, which
publishes the IPA and `SHA256SUMS` as a prerelease. iOS release notes link to
`iosApp/CHANGELOG.md`. Android update notices ignore `ios-v` tags. iOS Release
builds announce a newer `ios-v` release once per version; see the
[iOS update notice contract](catalog/ios-update/README.md).

### Android update notices

The `prod` flavor checks the repository's release manifest at startup, independently
of the landing-page domain. A newer Android version opens a dismissible dialog
with its version and rendered Markdown release notes, including images; Update
opens that release in the browser.
Each version is persisted before presentation and is never announced twice while
that app data remains. The `dev` flavor does not check. Errors are logged without
blocking startup and can be retried at the next app session.

The shared `CheckForAppUpdate` use case owns version comparisons and eligibility;
Android owns HTTP, Preferences DataStore, ViewModel state and Compose UI.
The **Bump Landing Download Version** workflow updates `android.tag` in the
[release manifest](../releases/latest-release.json) after the new APK is published,
and `ios.tag` when `ios` is selected after the new IPA is published.
Android 1.x builds ignore the new tag because they expect the `mobile-v` prefix.

### FFmpeg player build

Android playback uses FFmpeg directly for local synced audio: FFmpeg demuxes and
decodes every enabled music format, then the native player sends float PCM to
AAudio. It does not use a Media3 or platform-decoder fallback. All Android app
variants require `../scripts/build-ffmpeg-android.sh arm64-v8a` to have run
first. It downloads the pinned FFmpeg 9.0.2 tarball to a temporary cache and writes generated
headers and `.so` files below `androidApp/build/` and `androidApp/src/main/jniLibs/`.
Those artifacts are ignored by Git. The build requires Android NDK 30.0.16248370.

For a manual rebuild, run from the repository root:

```bash
bash scripts/build-ffmpeg-android.sh arm64-v8a
```

The FFmpeg build enables the complete upstream decoder/demuxer/parser registry,
so music never falls back to Android decoding. It stays smaller than a full
distribution by excluding programs, encoders, muxers, filters, devices and
network protocols. It is LGPL-only: it does not enable GPL or nonfree components.
Release attribution must provide the matching FFmpeg source archive, configure
line, and any patches.

Or, from the repository root:

```bash
./mobile/gradlew -p mobile :androidApp:assembleDevDebug
./mobile/gradlew -p mobile :androidApp:assembleProdDebug
./mobile/gradlew -p mobile :sharedLogic:testAndroidHostTest
```

The repository-root `task verify` command covers desktop Go/Vue code only.
Mobile changes must run the relevant Gradle build and tests above, plus any
feature-specific Android host or UI test task.

## Lyrics provider plugins

`AirmedyApplication.lyricsPlugins` exposes the shared `LyricsPluginService` on
Android. It lists, installs, uninstalls, enables and reorders desktop API v1
providers, and returns ranked variants in their declared format from fetch and search. Plugin ZIPs follow the macOS rules in
[lyrics plugin contract](../catalog/lyrics-plugins/README.md#zip-layout-and-api-v1).
Android reads the ZIP central directory and validates file types, paths, sizes
and checksums before staging files. The root pair of `plugin.json` and `main.lua`
takes precedence. Otherwise, exactly one first-level folder must contain both.
For example, `Provider/plugin.json` and `Provider/main.lua` select `Provider/`
and retain `Provider/lib/util.lua`, while a sibling `notes.txt` is skipped.
Pairs nested two levels deep or found in two first-level folders are rejected.
The Android build packages LRCLIB and lrc.red from the root `plugins/LyricsPlugins.bundle`
and runs them in the `mobile/NativeLua` C sandbox through Android JNI. When its Lua
sources are missing, CMake runs `scripts/fetch-lua.sh mobile` (pinned, checksum-verified
Lua 5.4.7). The bundled plugins are shared with macOS; the Lua bridge is not.
Android uses OkHttp for the shared `host.request` API, including GET, POST,
PUT, PATCH and DELETE. [Lua network contract](../docs/plugins/plugin.md#lua-runtime-and-network-access)

The service stores Android plugin files and an installation ID under
`filesDir/plugins/lyrics`. Lyrics DataStore keeps provider order and enablement
as well as format priority. In Lyrics Settings, Providers can be enabled,
disabled, and reordered. The Providers card shows the provider type followed
by its manifest version when available. The Formats card uses its drag grips to set priority
across all formats. **Install plugin** at the bottom of the Providers card
opens Android's file picker for a plugin ZIP.
An installed provider appears enabled at the end of the list. Bundled providers
start enabled in this order: lrc.red, then LRCLIB. Format
priority defaults to TTML, LQE, LYS, YRC, QRC, SPL, LRC, LYL, then plain text.
Upgrades retain saved priorities and append newly supported formats in default order.
Any format previously disabled participates at its saved priority.
The player and Find Lyrics both use these preferences. Format priority comes
before provider priority. Users upgrading from the old LRCLIB toggle keep that
setting until plugin preferences are saved for the first time.

Desktop sync is the default source. Android looks up lyrics through enabled
plugins when no provider lyric is saved and either Desktop sync has no lyrics
or Auto fetch is preferred. Automatic lookup caches the
highest-ranked playable variant. Find Lyrics shows ranked candidates with
provider and format and previews their lyric text. Edited search terms omit
the original track's ISRC so providers can match the entered title and artist.
Before ranking, the Lua adapter skips timed results whose content disagrees
with their declared format or has no playable timing. A QRC result tagged as
LYL is skipped while a valid QRC result from the same call stays available.
A provider error leaves successful candidates available.

The provider cache keeps the source, explicit format, and credit with the lyric
text. Room schema 13 adds these fields to the existing cache and older entries
retain format detection. Switching provider or format preferences affects new
lookups. Previously saved lyrics remain available offline.

To exercise Lua with a fake transport and the HTTP adapter over loopback on macOS, run from
the repository root with the JDK selected in `JAVA_HOME`:

```bash
cmake -S mobile/androidApp/src/main/cpp -B mobile/androidApp/build/lyrics-plugin-host
cmake --build mobile/androidApp/build/lyrics-plugin-host
./mobile/gradlew -p mobile :androidApp:testDevDebugUnitTest \
    --tests me.misa198.airmedy.lyrics.AndroidLyricsPluginsTest \
    -PlyricsHostLibrary=androidApp/build/lyrics-plugin-host/libairmedy_lyrics.dylib
```

Use `libairmedy_lyrics.so` on Linux. The host library enables the real JNI
cases, while the regular host tests cover adapter and service behavior.

## Lyrics

The fullscreen lyrics panel follows the macOS fullscreen lyrics. Shared logic
owns the lyric parsers, timeline and auxiliary tracks. Android owns presentation.

- Explicit formats parse as declared. For untagged text, playback recognizes a
  TTML root, Lyricify headers and numeric timing signatures, then tries LRC.
  Untagged text without usable timing falls back to plain text. Empty or oversized
  input (over 1 MiB), invalid TTML and untimed explicitly timed formats show the
  invalid state.
- Rows are line groups (a background vocal joins its lead) plus interlude dots
  for gaps of 7 s or more. Opacity and blur fade with distance from the focused
  row; a line-timed active row scales 1.06. Duet lines align right, background
  vocals use 60% of the main size.
- Karaoke sweep applies to word-timed TTML, SPL and embedded LRC-family lyrics,
  and to YRC, QRC, LYS and LQE. LYL and explicitly tagged LRC highlight by line.
  In Playback Settings, Lyrics glow sits below Keep screen on while viewing lyrics.
  It defaults to on and adds a glow to the sung region when enabled.
- Translations and romanizations come from the lyric (TTML head or inline
  content, LRC follow-up lines, or LQE sections matched by line start time).
  The fullscreen languages button selects one
  of each; the choice carries across tracks. Word-timed romanization aligns
  under each word.
- Follow mode anchors the focused row 40dp from the top, below a 32dp top fade (96dp at the bottom), with staggered
  critically damped springs; dragging browses and following resumes after 3 s.
- The lyric credit renders after the lyrics; only http(s) links are tappable.

## Last.fm

Android authenticates independently from desktop through the browser and the
`airmedy://lastfm/auth` callback. Copy [local.properties.example](local.properties.example)
to `mobile/local.properties`, or add the Last.fm settings to your existing file.
Uncomment and fill in `LASTFM_API_KEY` and `LASTFM_API_SECRET`. Gradle falls back
to environment variables when these properties are absent. Git ignores the local file.

Builds without them remain usable, but the Last.fm Connect action is disabled.

The session key is encrypted with Android Keystore before DataStore persistence.
Now Playing, scrobbling, and individual favorite love/unlove requests are sent
directly from Android; they never depend on a paired desktop.

### iOS setup

Copy [LastFmSecrets.plist.example](iosApp/Configuration/LastFmSecrets.plist.example)
to `iosApp/Configuration/LastFmSecrets.plist`, fill in `APIKey` and
`APISecret`, and rebuild. Git ignores the local file. Xcode adds it to the
app bundle when it exists.

Open Settings → Integrations → Last.fm to connect through the browser.
Without both values the Connect action is disabled. iOS stores its account
session in Keychain and sends Now Playing and scrobbles directly to Last.fm.
See the [iOS Last.fm contract](catalog/ios-lastfm/README.md).

## Listening tracking

Android independently records actual playing time, qualified plays, and
completed/skipped/stopped attempts in Room. Raw records are retained for 180
days and daily origin-tagged aggregates are retained for all-time totals. A
manual Library Sync exchanges this data in both directions: Android uploads
only rows owned by its mobile identity, while desktop returns the union from
all synchronized devices. Repeated syncs are idempotent.

## Playlist reconciliation

Playlist reconciliation arrives on a separate MQTT stream from Library Sync
asset downloads. Android persists playlist deltas in Room and retains them
until a terminal desktop result (`applied`, `duplicate`, `stale`, `rejected`,
or `scope-conflict`) acknowledges the mutation.
When switching away from a playlist scope, a local-only playlist that receives
`scope-conflict` is removed with its queued mutations.
When a playlist deletion is `applied` or `duplicate`, its local projection
remains in effect until the replacement library snapshot activates, so a
deleted item cannot briefly reappear while assets download. Rejected or stale
deletions remain available to the next authoritative snapshot.

Artwork staging is stored in Room with its SHA-256, MIME type, byte size, and
app-private relative path. It is verified and uploaded before `SET_ARTWORK`,
and mutations are acknowledged only after publishing the signed MQTT result.

Favorites use the same reconciliation request: the fullscreen player queues an
optimistic `SET_FAVORITE` mutation and the next desktop Sync applies it before
returning the new scoped library snapshot.
