# Mobile architecture

Airmedy Mobile shares business rules between Android and iOS through the Kotlin Multiplatform `sharedLogic` module. Android owns its Jetpack Compose UI, ViewModels, and platform adapters. iOS owns its SwiftUI views, observable models, and platform adapters. Each app assembles its own dependencies and decides how long its UI, services, and subscriptions live.

## Module boundaries

```mermaid
flowchart LR
    Android["androidApp (Gradle)"]
    iOS["iosApp (Xcode)"]
    subgraph Shared["sharedLogic (Kotlin Multiplatform)"]
        AndroidMain["androidMain"]
        IOSMain["iosMain"]
        Common["commonMain"]
        AndroidMain --> Common
        IOSMain --> Common
    end
    Android -->|Gradle project dependency| AndroidMain
    iOS -->|Static SharedLogic framework| IOSMain
```

The arrows show source dependencies. `commonMain` owns domain models, policy, use cases, validation, and port interfaces. It depends on multiplatform libraries such as Kotlin coroutines and serialization. Keep Compose, SwiftUI, navigation, ViewModels, UI resources, and concrete platform effects in the app targets. Platform source sets can supply target implementations and interop, such as `Platform.android.kt` and the Swift-facing Kotlin bridges in `iosMain`. [Android build](../../androidApp/build.gradle.kts) · [KMP build](../../sharedLogic/build.gradle.kts) · [Xcode project](../../iosApp/iosApp.xcodeproj/project.pbxproj)

The Gradle build includes `:androidApp` and `:sharedLogic`. The Xcode project builds the static `SharedLogic` framework through Gradle for arm64 devices and arm64 simulators. Both apps implement the ports they consume. At runtime, a shared use case can call an injected adapter without creating a source dependency on its app. [Gradle settings](../../settings.gradle.kts) · [KMP build](../../sharedLogic/build.gradle.kts) · [Xcode project](../../iosApp/iosApp.xcodeproj/project.pbxproj)

## Shared rules and ports

Packages group related rules, models, and ports under `me.misa198.airmedy`. The use case or coordinator owns the rule. The app adapter owns the effect.

| Package | Shared owner | Ports and platform effects |
| --- | --- | --- |
| `player` | [PlaybackQueue](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/player/PlaybackQueue.kt), [VolumeNormalization](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/player/VolumeNormalization.kt), and [ListeningTracker](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/player/ListeningTracker.kt) own queue ordering, gain calculations, and listening rules. | Native playback services own transport, audio output, and persistence. |
| `sync` | [LibrarySyncCoordinator](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/sync/LibrarySync.kt) and [PlaylistReconciliationCoordinator](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/sync/PlaylistSync.kt) orchestrate mobile transfers and reconciliation. [ListeningSync](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/sync/ListeningSync.kt) defines the listening payload and store port. | Ports cover effects such as pulling assets, storing snapshots, publishing receipts, and exchanging mutations. |
| `pairing` | [MobilePairingUseCase](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/pairing/MobilePairingUseCase.kt) coordinates pairing using shared [protocol models and parsing](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/pairing/PairingProtocol.kt). | Identity and signing, binding persistence, transport, clock, and ID generation come through ports. |
| `lyrics` | [PrepareLyrics](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/lyrics/PrepareLyrics.kt) prepares lyrics for playback. [LyricsPluginService](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/lyrics/LyricsPluginService.kt) manages providers and runs lookup. | `LyricsPluginStore`, `LyricsPluginSettings`, and `LyricsPluginProvider` let apps supply storage, preferences, and provider execution. |
| `mood` | [MoodRadio](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/mood/MoodRadio.kt) selects tracks from supplied candidates. | The apps query their library mirrors and enqueue selected track IDs. |
| `lastfm` | [LastFmScrobbleTracker](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/lastfm/LastFmScrobbleTracker.kt) owns listening thresholds and scrobble eligibility. | The apps own authorization, session storage, and Last.fm requests. |
| `update` | [CheckForAppUpdate](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/update/CheckForAppUpdate.kt) compares versions and checks notice history for a release channel. | `AppReleaseSource` supplies release data and `UpdateNoticeStore` persists notice history. |

## Composition and lifetime

### Android

[AirmedyApplication](../../androidApp/src/main/kotlin/me/misa198/airmedy/AirmedyApplication.kt) lazily constructs the process-scoped lyrics plugin service. [MainActivity](../../androidApp/src/main/kotlin/me/misa198/airmedy/MainActivity.kt) injects it into the plugin settings ViewModel and assembles other dependencies through ViewModel factories. For example, it supplies `PairingPreferences` as both identity provider and binding store, and a HiveMQ adapter as pairing transport. The activity owns platform entry points such as permission prompts and binds the models to Compose.

[MainViewModel](../../androidApp/src/main/kotlin/me/misa198/airmedy/MainViewModel.kt) owns shell navigation and combines it with persisted theme settings as an `AppUiState` flow. The activity collects UI state with lifecycle-aware APIs. For example, a theme intent writes through the injected theme store in `viewModelScope` and the combined flow updates the shell. Audio and library transfers have their own service lifetimes. [PlaybackService](../../androidApp/src/main/kotlin/me/misa198/airmedy/player/PlaybackService.kt) · [LibrarySyncService](../../androidApp/src/main/kotlin/me/misa198/airmedy/sync/LibrarySyncService.kt)

### iOS

[iOSApp.swift](../../iosApp/iosApp/iOSApp.swift) holds one app-scoped `AppDependencies` instance. Its initializer opens one library mirror and supplies it to sync, playback, and lyrics. It constructs the pairing identity store and injects it into sync and into playback's mobile-ID lookup. The app places the observable models in the SwiftUI environment, handles incoming URLs, and persists playback when the scene enters the background.

[AppShellView](../../iosApp/iosApp/App/AppShellView.swift) renders the tab stacks from `AppRouter` and presents the mini player and full-screen player. A tab switch changes the selected stack while the app-scoped models continue to serve all tabs. If the mirror fails to open during startup, sync exposes storage unavailability and playback and lyrics receive unavailable library adapters. [SyncModel](../../iosApp/iosApp/Sync/SyncModel.swift) · [AppDependencies](../../iosApp/iosApp/iOSApp.swift)

### Example of a shared use case at startup

```mermaid
sequenceDiagram
    participant A as Platform app
    participant M as Platform update model
    participant U as CheckForAppUpdate
    participant R as AppReleaseSource
    participant S as UpdateNoticeStore
    A->>M: Check once at startup
    M->>U: check(installedVersion)
    U->>R: Read latest tag
    alt Newer tag in the app's channel
        U->>S: Check whether version was shown
        opt Version is unseen
            U->>R: Fetch release details
        end
    end
    U-->>M: Candidate or no update
    opt Model has a candidate
        M->>U: markShown(update)
        U->>S: Record version
        S-->>U: Recorded or already shown
        U-->>M: Result
        opt Version was recorded and model can present
            M-->>A: Publish pending notice
        end
    end
```

An Android production install at `1.9.0` can surface an unseen `android-v1.10.0` release. The same tag yields no candidate on the iOS channel. Android starts the use case through a ViewModel and publishes a flow for Compose. iOS starts it from a Release build through an observable model and presents a SwiftUI sheet. Each platform provides its release source and notice store, and the shared use case makes the eligibility decision. [Shared test](../../sharedLogic/src/commonTest/kotlin/me/misa198/airmedy/update/CheckForAppUpdateTest.kt) · [Android model](../../androidApp/src/main/kotlin/me/misa198/airmedy/update/AppUpdateViewModel.kt) · [iOS model](../../iosApp/iosApp/Update/AppUpdateModel.swift)

## Kotlin and Swift interop

| Boundary | Existing pattern |
| --- | --- |
| Bytes and scalar values | [KotlinInterop.swift](../../iosApp/iosApp/Sync/Interop/KotlinInterop.swift) converts `Data` and `KotlinByteArray` through `IosBytes`. Use the generated signature to distinguish primitives from boxed values. For example, the update model reads the returned `KotlinBoolean` via `.boolValue`. [IosInterop.kt](../../sharedLogic/src/iosMain/kotlin/me/misa198/airmedy/interop/IosInterop.kt) · [AppUpdateModel](../../iosApp/iosApp/Update/AppUpdateModel.swift) |
| Collections and JSON | Expose a typed list for Swift when an exported Kotlin `Iterable` arrives as `Any`. `IosMoodRadio` returns track IDs this way. `SyncWireJson` handles serialization on the Kotlin side where JSON objects would otherwise bridge as dictionaries. Its decoders return `nil` on malformed input. [IosInterop.kt](../../sharedLogic/src/iosMain/kotlin/me/misa198/airmedy/interop/IosInterop.kt) |
| Suspend functions and errors | Call exported suspend APIs with Swift `try await`. Declare expected exported exceptions with `@Throws` so Swift can handle them as errors. For example, `PluginLyricsLookup` awaits `IosLyricsPlugins.fetch`, and `IosLyricsPlugins.prepare` lets Swift handle invalid lyrics. Keep the parsing and service rules in shared code. [IosLyricsPlugins.kt](../../sharedLogic/src/iosMain/kotlin/me/misa198/airmedy/interop/IosLyricsPlugins.kt) · [TrackLyricsService](../../iosApp/iosApp/Lyrics/TrackLyricsService.swift) |
| Observable state | Leave Kotlin `Flow` ownership on the Kotlin side where possible. For example, Swift provides synchronous persistence through `PairingBindingPersistence`, Kotlin's `ObservablePairingBindingStore` implements the Flow-based port, and Swift's `SyncModel` reads `currentDesktop` and publishes its own observable state. The bridge publishes a saved or cleared binding after the persistence call. [IosInterop.kt](../../sharedLogic/src/iosMain/kotlin/me/misa198/airmedy/interop/IosInterop.kt) · [SyncModel](../../iosApp/iosApp/Sync/SyncModel.swift) |

## Concurrency

- Expose shared asynchronous work as suspend functions and use `Flow` for streams of state. Use structured concurrency and propagate cancellation. Keep `Dispatchers.Main` out of common code so the caller owns scheduling. The shared update test verifies that cancellation from the release source propagates without writing notice history. [CheckForAppUpdateTest](../../sharedLogic/src/commonTest/kotlin/me/misa198/airmedy/update/CheckForAppUpdateTest.kt)
- Scope Android work to its ViewModel, composition, or service owner. For example, the update ViewModel rethrows `CancellationException` from its `viewModelScope` job and reports other failures. [AppUpdateViewModel](../../androidApp/src/main/kotlin/me/misa198/airmedy/update/AppUpdateViewModel.kt)
- Keep Swift UI-facing models on `@MainActor` and isolate transport state in the `PlaybackService` actor. Keep blocking work off the main actor in the owning adapter. Own the Swift task and check cancellation and result identity after a suspend call across the bridge. For example, changing tracks cancels the previous lyric lookup, and the model checks the current track before publishing the result. [PlaybackService](../../iosApp/iosApp/Playback/PlaybackService.swift) · [PlayerLyricsModel](../../iosApp/iosApp/Lyrics/PlayerLyricsModel.swift)

## Repository resources and desktop interop

Mobile builds share the root [plugins](../../../plugins/) and [scripts](../../../scripts/) directories. Both apps bundle `plugins/LyricsPlugins.bundle` and build the C sandbox from [mobile/NativeLua](../../NativeLua/). Android compiles it through CMake and calls it through JNI. iOS links the local Swift package. The shared [Lua setup script](../../../scripts/fetch-lua.sh) prepares the mobile copy. Keep mobile build dependencies independent of macOS packages and resources. [Android CMake](../../androidApp/src/main/cpp/CMakeLists.txt) · [Android build](../../androidApp/build.gradle.kts) · [Xcode project](../../iosApp/iosApp.xcodeproj/project.pbxproj)

The desktop catalog owns the pairing and sync wire contract. Mobile owns the client use cases and its local mirror. For example, a mobile library transfer follows the desktop's signed plan and receipt contract while each mobile app implements its own mirror storage and transfer lifetime. [Desktop pairing and library sync](../../../catalog/mobile-sync/README.md)

## Verification

Run the Gradle commands from `mobile/` and the Xcode command from the repository root. See the mobile setup instructions and CI for build prerequisites and simulator selection. [Mobile README](../../README.md#prerequisites) · [Android CI](../../../.github/workflows/android-ci.yml) · [iOS CI](../../../.github/workflows/ios-ci.yml)

| Layer | Check |
| --- | --- |
| `sharedLogic/src/commonTest` | Use `kotlin.test` and coroutine test scopes for shared rules and fake ports. Run `rtk proxy ./gradlew :sharedLogic:testAndroidHostTest` for JVM evidence such as [queue ordering](../../sharedLogic/src/commonTest/kotlin/me/misa198/airmedy/player/PlaybackQueueTest.kt) or [update eligibility and cancellation](../../sharedLogic/src/commonTest/kotlin/me/misa198/airmedy/update/CheckForAppUpdateTest.kt). |
| `sharedLogic/src/androidHostTest` | The same Gradle task also runs the [Android-target host source set](../../sharedLogic/src/androidHostTest/). Its current example is a smoke test. Put Android app adapter and ViewModel tests in the app target. |
| `androidApp/src/test` | Run a focused app host test such as `rtk proxy ./gradlew :androidApp:testDevDebugUnitTest --tests 'me.misa198.airmedy.update.AppUpdateViewModelTest'` for [update state and persistence ordering](../../androidApp/src/test/kotlin/me/misa198/airmedy/update/AppUpdateViewModelTest.kt). |
| `androidApp/src/androidTest` | Compose instrumentation covers interactions such as [navigation](../../androidApp/src/androidTest/kotlin/me/misa198/airmedy/AppNavigationTest.kt). Device or emulator execution requires explicit authorization under the [mobile workflow](../../AGENTS.md#workflow-and-verification). |
| `iosAppTests` | Use the shared [Airmedy scheme](../../iosApp/iosApp.xcodeproj/xcshareddata/xcschemes/Airmedy.xcscheme) and an available iPhone simulator. For example, run `rtk proxy xcodebuild test -project mobile/iosApp/iosApp.xcodeproj -scheme Airmedy -destination 'id=<SIMULATOR_UDID>' -only-testing:iosAppTests/AppUpdateTests` for the [Swift update model and adapters](../../iosApp/iosAppTests/AppUpdateTests.swift). |
