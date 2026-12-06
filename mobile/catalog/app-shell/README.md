# App shell

The app shell owns the four root destinations, their navigation histories, and the persistent controls around each page. Android renders the shell in Compose and iOS renders it in SwiftUI. Both pass playback, library, and settings actions to the models that own those features. [Android App](../../androidApp/src/main/kotlin/me/misa198/airmedy/App.kt) · [iOS AppShellView](../../iosApp/iosApp/App/AppShellView.swift)

## Platform status

| Contract | Shared | Android | iOS |
| --- | --- | --- | --- |
| Root navigation | Home, Insight, Library, Settings | Compose stacks and floating glass navigation | SwiftUI `TabView` and one `NavigationStack` per tab |
| Page chrome | Each shell reserves space for persistent controls | `StackPageLayout`, shared header, compact navigation with mini player | Pinned root headers, native navigation bar on pushed pages, tab bar accessory |
| Appearance | System, Light, Dark, OLED, rose accent | `AirmedyColors`, DataStore, app-level Reduce Transparency | `AirmedyColors`, UserDefaults, native materials |
| Player presentation | Fullscreen presentation preserves page history | Shell overlay | Fullscreen cover |

## Ownership and data flow

| Owner | Responsibility |
| --- | --- |
| [Android MainActivity](../../androidApp/src/main/kotlin/me/misa198/airmedy/MainActivity.kt) | Collects model flows with lifecycle awareness, assembles destination and playback models, and handles platform effects such as opening a browser or the media output switcher. |
| [Android MainViewModel and AppUiState](../../androidApp/src/main/kotlin/me/misa198/airmedy/MainViewModel.kt) · [AppIntent](../../androidApp/src/main/kotlin/me/misa198/airmedy/AppIntent.kt) | The ViewModel receives navigation and preference intents. `AppUiState` exposes the selected destination, stacks, detail IDs, appearance, and page state generations. |
| [Android AppDestinationModels](../../androidApp/src/main/kotlin/me/misa198/airmedy/AppDestinationModels.kt) · [AppDestinationContent](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/navigation/AppDestinationContent.kt) · [AppNavigationMetadata](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/navigation/AppNavigationMetadata.kt) | Destination models carry feature state and callbacks. The content host selects and animates the page, forwards user scroll, and supplies layout padding. Metadata defines page titles and the direction of stack transitions. |
| [iOS app root](../../iosApp/iosApp/iOSApp.swift) · [AppRouter](../../iosApp/iosApp/Navigation/AppRouter.swift) · [AppTab](../../iosApp/iosApp/Navigation/AppTab.swift) | The app supplies the router and feature models. The main-actor router owns the active tab, paths, and fullscreen presentation. `AppTab` defines the localized labels and symbols. |

## Shared contract

The two shells implement the same navigation convention locally. For example, open Tracks in Library, visit Settings, then choose Library again. Tracks is still on top of the Library stack. Choosing Library once more while it is active returns that stack to its root. Search lives inside Library. Shell state and UI components stay in the platform targets. [Android destinations](../../androidApp/src/main/kotlin/me/misa198/airmedy/AppDestination.kt) · [iOS router](../../iosApp/iosApp/Navigation/AppRouter.swift) · [iOS Library root](../../iosApp/iosApp/Features/Library/LibraryView.swift) · [Mobile architecture](../architecture/README.md)

## Android

### Stack changes and insets

Tapping Tracks in Library emits an `AppIntent.OpenPage`. `MainViewModel` appends the page, publishes `AppUiState`, and the content host slides Tracks into view. A tab switch crossfades the page content over 200 ms while the shell retains its floating navigation. Back pops the active page and invalidates its cached UI state. For example, popping Album Details clears its selected album ID so reopening the page uses the new album. Back dismisses the fullscreen player first when it is open. [App](../../androidApp/src/main/kotlin/me/misa198/airmedy/App.kt) · [MainViewModel](../../androidApp/src/main/kotlin/me/misa198/airmedy/MainViewModel.kt) · [AppDestinationContent](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/navigation/AppDestinationContent.kt)

```mermaid
sequenceDiagram
    actor Listener
    participant Content as AppDestinationContent
    participant VM as MainViewModel
    participant Host as MainActivity
    participant Shell as App
    Listener->>Content: Tap Tracks on the Library root
    Content->>VM: Dispatch OpenPage(LibraryTracks) through host callback
    VM-->>Host: AppUiState with updated Library stack
    Host-->>Shell: Updated state and destination models
    Shell->>Content: Render LibraryTracks
    Content-->>Listener: Slide in Tracks below the header
```

Use `StackPageLayout`'s `contentPadding` for scrollable content. Its top padding accounts for the status bar and shared header. The shell supplies the bottom padding from the system navigation inset and the current chrome height. For example, the last row of a Tracks list can scroll above the mini player and floating tabs using the same padding as a Settings page. Long lists use `LazyColumn` or `LibraryVirtualList`. [StackPageLayout](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/components/StackPageLayout.kt) · [App](../../androidApp/src/main/kotlin/me/misa198/airmedy/App.kt) · [LibraryVirtualList](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/components/LibraryVirtualList.kt)

### Floating navigation and scroll

The expanded bar is a 72dp capsule with a 36dp outer radius, a 4dp inset, and one 64dp selection pill with a 32dp radius. It floats above the navigation-bar safe area. The pill follows a horizontal drag and settles with a non-bouncy spring. On release, its center selects a new slot if it crossed into one. Returning to the original slot or canceling preserves the stack. Tapping the already selected tab still reselects it. [FloatingNavigationBar](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/navigation/FloatingNavigationBar.kt)

With a mini player present, the content host forwards consumed user scroll to `NavigationChromeScrollAccumulator`. A continuous 24dp upward scroll compacts the chrome to 56dp. Scrolling down past the threshold or tapping the compact navigation expands it. The shell keeps the compact state when a page changes and resets it when the mini player goes away. The chrome geometry and content inset animate together over 420 ms. [App](../../androidApp/src/main/kotlin/me/misa198/airmedy/App.kt) · [NavigationChrome](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/navigation/NavigationChrome.kt) · [Scroll accumulator](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/navigation/NavigationChromeScrollState.kt)

The content host supplies the Haze source. The bar samples it with the shared 16dp blur and full-resolution quality, adding the themed glass tint and a subtle `borderGlass` outline. Enabling Reduce Transparency removes the Haze source and renders glass with the opaque token. Keep backdrop blur on shell surfaces such as navigation and the header so individual scrolling rows stay inexpensive. [AppDestinationContent](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/navigation/AppDestinationContent.kt) · [LiquidGlass](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/components/LiquidGlass.kt) · [FloatingNavigationBar](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/navigation/FloatingNavigationBar.kt)

Use resource-backed labels, `MaterialSymbol` with the bundled Material Symbols Rounded font, and 48dp minimum touch targets. Give each expanded tab one accessible target with a localized label, tab role, and selected state. For example, the two foreground masks around the pill are visual layers while TalkBack encounters one Library tab. Keep ordinary state and color transitions restrained, around 200–300 ms when using a timed transition. [FloatingNavigationBar](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/navigation/FloatingNavigationBar.kt) · [MaterialSymbols](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/components/MaterialSymbols.kt) · [Mobile UI guidance](../../AGENTS.md#interaction-and-accessibility)

## iOS

`AppShellView` uses the native Liquid Glass tab bar, which minimizes on scroll down. Its bottom accessory hosts the mini player. A screen can set `AppRouter.hidesBottomAccessory` to remove the accessory while it needs the bottom edge, as playlist reordering does together with hiding the tab bar. Opening the fullscreen player presents a cover, so dismissing it returns the listener to the same page. Tabs expose identifiers such as `tab.library` for UI automation. [AppShellView](../../iosApp/iosApp/App/AppShellView.swift)

Home, Insight, Library, and Settings use `rootTabHeader`, which places a pinned large title as the leading item of the system navigation bar. At the top of the list the bar uses the theme background. When content scrolls underneath, it changes to thin material. Root tabs keep the bar visible rather than hiding it. When a pushed page pops back to a root tab, its back and trailing buttons stay in place and cross-fade out instead of sliding away with the outgoing page. Pushed pages use the system bar with its native navigation affordances. [RootTabHeader](../../iosApp/iosApp/Navigation/RootTabHeader.swift) · [HomeView](../../iosApp/iosApp/Features/Home/HomeView.swift) · [InsightView](../../iosApp/iosApp/Features/Insight/InsightView.swift) · [SettingsView](../../iosApp/iosApp/Features/Settings/SettingsView.swift) · [LibraryView](../../iosApp/iosApp/Features/Library/LibraryView.swift)

Use a native `Menu` with an inline `Picker` and `Button` actions for toolbar sort, filter, and view options. On iOS 26 this preserves immediate outside-tap dismissal during the glass transition. Tracks uses this pattern for Sort By and the direction toggle. [LibraryTracksView](../../iosApp/iosApp/Features/Library/LibraryTracksView.swift) · [LibrarySortMenu](../../iosApp/iosApp/Features/Library/LibraryControls.swift) · [Mobile UI guidance](../../AGENTS.md#ios-swiftui-controls)

## Appearance and reusable controls

Both palettes use `#E11D48` as primary. System follows the effective OS light or dark scheme. OLED keeps Dark foregrounds and accent, sets app and player base backgrounds to black, and darkens card and glass surfaces. For example, changing from Dark to OLED keeps the rose selected control while darkening the page underneath it. Android supplies `textMain` as Material's ambient content color so a plain dialog title is legible in Dark. iOS injects `airmedyColors` and applies the primary tint at the root, leaving SwiftUI to manage native tab foregrounds. [Android theme](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/theme/AirmedyTheme.kt) · [iOS colors](../../iosApp/iosApp/Theme/AirmedyColors.swift) · [iOS theme modifier](../../iosApp/iosApp/Theme/AirmedyTheme.swift)

Reuse a platform component before creating another. Pass display state and actions into reusable controls and keep screen-specific interactions with their feature.

| Need | Android | iOS |
| --- | --- | --- |
| Page frame and list | [StackPageLayout, StackPageHeader, AirmedyBackButton](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/components/StackPageLayout.kt) · [LibraryVirtualList](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/components/LibraryVirtualList.kt) | [RootTabHeader](../../iosApp/iosApp/Navigation/RootTabHeader.swift) · [ThemedList](../../iosApp/iosApp/Theme/AirmedyTheme.swift) · native navigation bar |
| Buttons, fields, and choices | `AirmedyIconButton`, `AirmedyPillButton`, `AirmedyTextField`, `AirmedyTrackSlider`, `Selection`, `RadioList`, and `TextHelper` in [ui/components](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/components) | Native SwiftUI controls with the theme tint. [Library controls](../../iosApp/iosApp/Features/Library/LibraryControls.swift) |
| Rows and artwork | `TrackRow`, collection rows, `InsetListDivider`, `DetailHero`, `DiscCard`, and `AirmedyPlayingIndicator` in [ui/components](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/components) | `ArtworkCard`, `DiscCard`, and `LocalArtworkImage` in [Components](../../iosApp/iosApp/Components) |
| Dialog, sheet, and menu | `AirmedyDialog`, `AirmedyBottomSheet`, `AnchoredPopupMenu`, and feature context menus in [ui/components](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/components) | Native SwiftUI presentation and [LibraryContextMenu, LibraryMenuItems, LibraryMenuButton](../../iosApp/iosApp/Components/LibraryContextMenu.swift) |

A context menu presents actions supplied by its caller. For example, Android's track menu sends one confirmation haptic when Add to favorites is chosen, then dispatches the change. Removing the favorite is quiet. On iOS, a playlist row can wrap its primary button in `LibraryContextMenu` for a UIKit long-press preview. For rows that use a SwiftUI `Menu` with a primary action, the iOS convention is one medium impact on a successful long press, with short taps, scrolling, and canceled holds quiet. The UIKit preview wrapper and the SwiftUI primary-action menu use different presentation paths. [Android TrackContextMenu](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/components/TrackContextMenu.kt) · [iOS LibraryPlaylistsView](../../iosApp/iosApp/Features/Library/LibraryPlaylistsView.swift) · [Mobile UI guidance](../../AGENTS.md#ios-swiftui-controls)

On iOS, `LocalArtworkImage` decodes downsampled thumbnails off the main actor and keeps them in a memory cache keyed by file URL and pixel size. The system evicts the cache under memory pressure. A recreated view, such as a playlist row leaving Reorder or a list row scrolled back into view, shows a cached thumbnail in its first frame instead of the placeholder. Synced artwork files are named by SHA-256, and each playlist cover edit writes a new file, so a URL never changes its image. [LocalArtworkImage](../../iosApp/iosApp/Components/LocalArtworkImage.swift)

## Persistence and lifecycle

- Android stores `theme_mode` and `reduce_transparency` in DataStore. iOS stores `theme_mode` in UserDefaults. The mode values are `system`, `light`, `dark`, and `oled`. Missing or unrecognized values resolve to System. Selecting OLED and relaunching restores OLED on either platform. [Android ThemePreferences](../../androidApp/src/main/kotlin/me/misa198/airmedy/settings/ThemePreferences.kt) · [iOS ThemePreferences](../../iosApp/iosApp/Theme/ThemePreferences.swift)
- Route histories live in the Android activity-scoped ViewModel and the iOS app-owned router. Tab switching keeps them, and a fresh ViewModel or router starts on Home. Android saves the fullscreen visibility flag across Activity recreation and reapplies system bars when it restores an open player. [Android MainViewModel](../../androidApp/src/main/kotlin/me/misa198/airmedy/MainViewModel.kt) · [Android App](../../androidApp/src/main/kotlin/me/misa198/airmedy/App.kt) · [iOS app root](../../iosApp/iosApp/iOSApp.swift) · [AppRouter](../../iosApp/iosApp/Navigation/AppRouter.swift)
- Android requests portrait below 600dp smallest screen width. At 600dp and above it uses the user's rotation setting. For example, a configuration at 599dp stays portrait and one at 600dp can rotate with user rotation enabled. [MainActivity](../../androidApp/src/main/kotlin/me/misa198/airmedy/MainActivity.kt)

## Desktop interop

A desktop pairing link hands navigation to the host. It selects Settings and opens Sync from the root, replacing that tab's previous route, then forwards the payload to the pairing model. For example, opening the link while viewing Appearance shows Sync while the Library history remains available. The desktop catalog owns the pairing and sync protocol. [Android MainActivity](../../androidApp/src/main/kotlin/me/misa198/airmedy/MainActivity.kt) · [iOS app root](../../iosApp/iosApp/iOSApp.swift) · [Desktop pairing and sync](../../../catalog/mobile-sync/README.md)

## Verification

- Android host coverage includes stack retention and page invalidation, scroll thresholds, theme and glass tokens, and the rotation boundary. [MainViewModelTest](../../androidApp/src/test/kotlin/me/misa198/airmedy/MainViewModelTest.kt) · [ContentScrollDirectionTest](../../androidApp/src/test/kotlin/me/misa198/airmedy/ui/navigation/ContentScrollDirectionTest.kt) · [AirmedyThemeTest](../../androidApp/src/test/kotlin/me/misa198/airmedy/ui/theme/AirmedyThemeTest.kt) · [LiquidGlassTest](../../androidApp/src/test/kotlin/me/misa198/airmedy/ui/components/LiquidGlassTest.kt) · [PlayerOrientationTest](../../androidApp/src/test/kotlin/me/misa198/airmedy/PlayerOrientationTest.kt)
- Android Compose coverage exercises one accessible target per tab, pill drags into a new slot and release in the original slot, compact chrome across page changes, and legible dialogs and sheets. The context menu haptic test injects a recording feedback handler. Run instrumented tests with device or emulator authorization. [AppNavigationTest](../../androidApp/src/androidTest/kotlin/me/misa198/airmedy/AppNavigationTest.kt) · [AirmedyBottomSheetTest](../../androidApp/src/androidTest/kotlin/me/misa198/airmedy/ui/components/AirmedyBottomSheetTest.kt) · [TrackContextMenuHapticTest](../../androidApp/src/androidTest/kotlin/me/misa198/airmedy/ui/components/TrackContextMenuHapticTest.kt)
- On iOS, `HomeGreetingTests` covers the time boundaries for the Home header title. Verify tab history, pinned headers, outside-tap dismissal of Sort By during its opening animation, and the return from fullscreen in the simulator. Check VoiceOver labels, glass legibility with system accessibility settings, and physical haptics on a device. [HomeGreetingTests](../../iosApp/iosAppTests/HomeGreetingTests.swift)
- On Android hardware, check TalkBack, glass legibility and scroll smoothness with and without Reduce Transparency, and rotation around the 600dp boundary. [Mobile build and test setup](../build-and-release/README.md)

Focused Android host command from the repository root.

```bash
rtk proxy ./mobile/gradlew -p mobile :androidApp:testDevDebugUnitTest \
  --tests '*MainViewModelTest' --tests '*ContentScrollDirectionTest' \
  --tests '*AirmedyThemeTest' --tests '*LiquidGlassTest' --tests '*PlayerOrientationTest'
```

Focused iOS header-title command from the repository root. Use an available simulator UDID.

```bash
rtk proxy xcodebuild test -project mobile/iosApp/iosApp.xcodeproj -scheme Airmedy \
  -destination 'id=<simulator-udid>' -only-testing:iosAppTests/HomeGreetingTests
```
