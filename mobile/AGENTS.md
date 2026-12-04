# Airmedy Mobile Agent Guide

## Scope and current phase

`mobile/` is Airmedy's Kotlin Multiplatform mobile application. It is an
independent application: do not assume or add an integration with the desktop
Wails app, its SQLite database, or its Remote/WebSocket server unless a task
explicitly requests it.

The project is **Android-first**. Work only on Android unless the task explicitly
authorizes iOS work. The existing `iosApp` directory and iOS KMP targets are
frozen scaffolding: do not edit, build, test, or extend them.

Read `README.md` in this directory before changing mobile code. From the
repository root, use `./mobile/gradlew`; from this directory, use `./gradlew`.

## Architecture

The mobile app shares business logic but never shares UI:

```text
androidApp (Android Compose UI, ViewModels, navigation, Android adapters)
    -> sharedLogic (common models, use cases, ports, validation)
```

- `sharedLogic/src/commonMain` contains platform-neutral domain models, use
  cases, repository/service interfaces (ports), validation, and reusable
  business rules. It must not import Android, iOS, Compose, navigation, or UI
  state APIs.
- `androidApp` owns every Android screen, composable, ViewModel, navigation
  graph, Android resource, lifecycle binding, and implementation of shared
  ports. Android code calls shared use cases; it must not duplicate their
  business rules.
- A future iOS app will use native SwiftUI and implement the same `sharedLogic`
  ports. Do not introduce Compose Multiplatform UI, common composables, shared
  navigation, shared ViewModels, or shared UI resources to prepare for it.
- Keep dependency direction inward: UI/adapters depend on `sharedLogic`;
  `sharedLogic` depends only on its own contracts and multiplatform libraries.
  Construct dependencies at the Android composition root. Prefer constructor
  injection; do not add a DI framework without a task-level reason.
- Android audio playback is an `androidApp` native adapter: FFmpeg performs
  demux/decode and AAudio receives float PCM. Do not add a Media3/MediaCodec
  decoder fallback unless a task explicitly changes that policy. Build its
  generated Android libraries first with `bash ../scripts/build-ffmpeg-android.sh arm64-v8a`.

Lyric parsing ports the macOS parsers into shared logic: `PrepareLyrics`,
`LrcLyricsParser` (including SPL), `TtmlLyricsParser`, `AdditionalLyricsParser`
(YRC, QRC, LYL, LYS and LQE), `LyricsTimeline` and `LyricsAuxiliaryTracks`. Keep them behaviorally aligned with
`Airmedy/Infrastructure/Lyrics` and `Airmedy/Application/Lyrics`; Android owns
only presentation. Romanization comes from lyric content. Android advertises extended format support
in the sync hello so current desktops can preserve those lyric formats in snapshots.

Lyrics plugin management and lookup live in the shared `LyricsPluginService`.
Android owns ZIP and file I/O, DataStore, Lua JNI and HTTP. Its build packages
the root `plugins/LyricsPlugins.bundle` and compiles the `mobile/NativeLua` sandbox. Provider metadata
includes the optional manifest `version` for display in Settings. Keep
`host.request` behavior aligned across the Swift and Android HTTP adapters. Both automatic
playback lookup and Find Lyrics use this service.
Android prepares the returned content through the shared parser and persists
the chosen variant with its explicit format and credit.
On iOS, Swift adapters implement the same `LyricsPluginStore` and
`LyricsPluginSettings` ports. Android and iOS share `mobile/NativeLua` (C bridge;
Lua sources fetched by `scripts/fetch-lua.sh mobile`). Bundled plugins come from
the root `plugins/` folder, shared by macOS, Android and iOS. Apart from `plugins/`
and root `scripts/`, mobile builds must not reference macOS packages or resources. See
`catalog/ios-lyrics-plugins/README.md`.

Update notices use the shared `AppReleaseSource` and `UpdateNoticeStore` ports
and `CheckForAppUpdate` use case, scoped by `ReleaseChannel` (`android-v` or
`ios-v` tags). Android owns GitHub HTTP access, DataStore history and
presentation; iOS owns its Swift adapters, `UserDefaults` history and sheet (see
`catalog/ios-update/README.md`). Do not move those effects into common logic. The
public manifest and its publishing contract are documented in `../releases/README.md`.

## Mobile UI philosophy

The mobile app should feel calm, tactile, and intentionally lightweight: dark
or light content lives behind a small number of translucent glass controls.
Prefer visual hierarchy, motion, and spacing over dense chrome or decorative
surfaces. Do not copy desktop implementation details; preserve the same visual
intent using native Android Compose.

### Theme and colour

- `androidApp/ui/theme/AirmedyTheme.kt` and `AirmedyColors` are the single
  source of truth for app colours. Feature composables must consume these
  tokens rather than introducing raw `Color(...)` values.
- The supported modes are `System`, `Light`, `Dark`, and `Oled`; persist the choice
  through `ThemePreferences`. OLED inherits Dark foregrounds with pure black
  backgrounds and darker surfaces. Do not add dynamic artwork colours unless
  the task explicitly asks for them.
- Primary is always `#E11D48`. Selected controls use it for foreground colour,
  while inactive controls retain the normal theme foreground rather than
  switching to an unrelated accent.
- Glass uses a translucent themed tint with a subtle `borderGlass`; it must
  remain legible in both modes.

### Glass navigation

- The app shell owns the only bottom navigation: Home, Library, Search, and
  Settings. It floats above the navigation-bar safe area and must not be
  replaced by a standard docked `NavigationBar`.
- It is a true capsule: 72dp high, 36dp outer radius, 4dp inset, and a 64dp
  inner selection pill with 32dp radius. Preserve this radius relationship.
- Use Haze backdrop blur only with a corresponding `hazeSource`. Keep the
  strong 30dp blur scoped to this persistent nav rather than adding expensive
  blur effects to every list item or card.
- Icons are Material Symbols Rounded font glyphs via the `MaterialSymbol` composable (`me.misa198.airmedy.ui.components.MaterialSymbol`), loaded from `res/font/material_symbols_rounded.ttf`, never raw SVGs or legacy Material Icons. Pair each with its text label and provide Compose semantics/content descriptions.
- The selected pill is a single shared layer. It slides between tab slots with
  a soft, non-bouncy spring; it follows horizontal dragging continuously and
  selection changes only when the gesture ends in a tab's slot. Tapping a tab
  remains supported.

### Interaction and accessibility

- Prefer restrained 200–300ms colour and state transitions; no abrupt selected
  states, colour flashes, or bouncy motion.
- Preserve 48dp minimum touch targets, system insets, resource-backed strings,
  and selected semantics so Compose UI tests and assistive technologies can
  identify every destination.
- New screens should compose inside the existing shell and preserve the
  selected destination; do not put app navigation state into `sharedLogic`.

### iOS SwiftUI controls

- For option lists opened from a navigation-bar button (sort, filter, view
  options), use a native `Menu` with an inline `Picker` and `Button`s, not
  `.popover`. On iOS 26 a toolbar popover ignores outside taps until its
  Liquid Glass transition settles, so it cannot be dismissed for about a
  second. A `Menu` keeps the glass morph animation and dismisses at once.
  Example: Sort By in `Features/Library/LibraryTracksView.swift`.
- For list rows that use a native `Menu` with a primary action, give a
  successful long press one medium impact haptic using a simultaneous
  gesture. Keep short taps, scrolling, and canceled holds quiet. On a device
  with haptics, verify that a long press opens the menu with one impact.
  See [LibraryPlaylistsView](iosApp/iosApp/Features/Library/LibraryPlaylistsView.swift).

## Kotlin and Android conventions

- Use the Gradle version catalog in `gradle/libs.versions.toml`; do not hardcode
  dependency or plugin versions in module build files.
- Keep the existing Android SDK policy unless a task explicitly changes it:
  `minSdk 31`, compile SDK 37.1, and `targetSdk 37`.
- Android 17+ LAN operations require `ACCESS_LOCAL_NETWORK`. Keep permission
  requests in the Android host and Sync UI; gate pairing, discovery, MQTT and
  sync service entry points. Denial must preserve pairing and offline playback.
- Expose asynchronous shared work as `suspend` functions and `Flow` where state
  updates are needed. Use structured concurrency and propagate cancellation;
  common code must not rely on `Dispatchers.Main`.
- Keep mutable UI state in Android ViewModels. Collect flows with lifecycle-aware
  Android APIs, and release listeners, jobs, and platform resources when their
  lifecycle ends.
- Put strings, icons, themes, and accessibility semantics in Android resources
  or Android UI code. Do not copy desktop Vue/Tailwind conventions into Compose.
- Add a test with each feature or fix: common business rules in `sharedLogic`
  common tests, Android adapter/ViewModel behaviour in Android host tests, and
  Compose UI behaviour in Android UI tests when UI is introduced.
- Long-running library downloads use an Android `dataSync` foreground service,
  with a user-visible progress notification and cancellation. The service owns
  MQTT only while a transfer is active; from a reconciliation request it may also
  keep the app-owned session awake, bounded, while the desktop prepares a plan.
  Do not introduce an always-on background connection without an explicit
  product requirement.

## Workflow and verification

1. Inspect the relevant module and this guide before editing. Keep iOS untouched.
2. Add or update tests with the change, using `kotlin.test` for shared logic.
3. Run the narrowest relevant Gradle task first. The baseline Android checks are:

   ```bash
   ./gradlew :sharedLogic:testAndroidHostTest
   ./gradlew :androidApp:assembleDebug
   ```

4. Run any Android-specific test task added by the feature. `task verify` at the
   repository root currently validates the desktop app only and does not replace
   these mobile checks.
   Never run tests on a physical Android device or emulator. Limit verification
   to host-side Gradle test, compile, and build tasks unless the user explicitly
   authorizes device or emulator testing.
5. Update this README and this guide whenever the mobile module graph, shared
   contracts, platform boundary, commands, or supported targets change.

## Mobile UI catalog maintenance

`mobile/catalog/ui/README.md` is the living catalog for Android Compose UI.

- Read it before changing Android navigation, themes, shared composables,
  screen layout, accessibility semantics, or Android UI tests.
- Update it in the same task whenever those areas change. Record the affected
  component contract, Home/navigation integration, or verification pattern so
  future agents do not need to rediscover it from source.
- Do not update the desktop `catalog/ui/README.md` for Android-only work.

## Out of scope until explicitly requested

- iOS implementation, Xcode project changes, and iOS test/build commands.
- Shared UI code or a cross-platform design system.
- Desktop backend, database, remote-control protocol, and Wails bindings.
- Production signing, publishing, CI, and release automation.
