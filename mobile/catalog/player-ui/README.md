# Player UI

The mini player keeps transport available while browsing. The fullscreen player adds artwork, metadata, seek and output controls, and inline Lyrics and Queue panels. Each platform owns its layout and gestures and renders the state published by the [playback service](../playback/README.md).

## Platform status

| Surface | Shared | Android | iOS |
| --- | --- | --- | --- |
| Mini player | Current item and queue semantics | Floating or compact chrome, swipe up to open, swipe down to dismiss the mini player | Expanded or inline beside the minimized tab bar, tap to open |
| Fullscreen layout | Platform-owned presentation | Phone, Square, and Wide | Stacked or side-by-side controls |
| Queue | Active order and current track ID | Compose queue with drag handles | Native table with drag handles, edge autoscroll, and VoiceOver move actions |
| Output | System volume where the layout exposes it | System output switcher in Phone and Wide | AirPlay picker |
| Lyrics | Prepared lyrics and timeline | Auto-hide in Phone, optional screen-awake hold | Auto-hide in stacked layout, optional screen-awake hold |
| Artwork | Local cover from the active library | Solid or OpenGL ES Living artwork, cropped cover in Square Main | Solid or Metal Living Artwork |

## Ownership and data flow

A queue drag previews a temporary order in the panel. On drop, Android sends the ordered track IDs to the playback service. iOS checks the expected order, previews the change in its model, then sends the new and expected orders to the service. The service applies the shared queue contract and publishes the result. Moving `t3` above the currently playing `t2` updates the active order and keeps `t2` selected. [Shared PlaybackQueue](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/player/PlaybackQueue.kt)

```mermaid
flowchart LR
    Android["Compose player"] -->|"Track IDs and transport actions"| Controller["PlaybackController"]
    iOS["SwiftUI player"] -->|"Track IDs and transport actions"| Model["PlaybackModel"]
    Controller --> AndroidService["Android PlaybackService"]
    Model --> iOSService["iOS PlaybackService"]
    AndroidService --> Queue["Shared PlaybackQueue"]
    iOSService --> Queue
    AndroidService -->|"Playback state and active order"| Android
    iOSService -->|"Playback snapshot"| iOS
```

| Owner | Responsibility |
| --- | --- |
| Android | [App](../../androidApp/src/main/kotlin/me/misa198/airmedy/App.kt) owns fullscreen presentation and passes state and callbacks from [MainActivity](../../androidApp/src/main/kotlin/me/misa198/airmedy/MainActivity.kt). [PlaybackController](../../androidApp/src/main/kotlin/me/misa198/airmedy/player/PlaybackController.kt) sends transport and queue commands to the service. |
| iOS | [AppShellView](../../iosApp/iosApp/App/AppShellView.swift) presents fullscreen. [FullScreenPlayerView](../../iosApp/iosApp/Playback/Views/FullScreenPlayerView.swift) owns the current panel and sends playback actions through [PlaybackModel](../../iosApp/iosApp/Playback/PlaybackModel.swift). |
| Both | The player sends Favorites changes through the local membership flow. Lyrics preparation and timing are shared, and each platform presents the resulting lines and available auxiliary tracks. [Favorites](../playlists/README.md#behavior) · [Android Lyrics panel](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/navigation/FullScreenPlayerLyricsPanel.kt) · [iOS Lyrics panel](../../iosApp/iosApp/Playback/Views/Lyrics/PlayerLyricsPanel.swift) |

## Behavior

- **Transport.** Tap the mini player track area for fullscreen or use its play/pause button in place. Swipe the supported metadata region left for Next or right for Previous with haptic feedback. Buttons and swipes use the same playback commands. At the end of the queue with repeat off, Next can leave the same track paused at the beginning. [Playback commands](../playback/README.md#transport-and-queue-commands)
- **Metadata and Favorites.** Fullscreen shows the current title, artist, and available cover alongside player actions where the layout supports them. Tapping an empty star adds the current track to Favorites, and its menu action switches to Remove from Favorites. Track and queue menus use synced library metadata for Track Info, Find Lyrics, playlists, and linked album or artist destinations. [Library track actions](../library/README.md#track-info-and-context-actions) · [Android metadata](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/navigation/FullScreenPlayerMetadata.kt) · [iOS fullscreen player](../../iosApp/iosApp/Playback/Views/FullScreenPlayerView.swift)
- **Seek and audio quality.** Dragging seek previews a position and releasing commits it. The optional centered badge shows Lossless, Hi-Res, or DSD. For example, 16-bit FLAC at 48 kHz shows Lossless and 24-bit FLAC at the same rate shows Hi-Res. Tapping the badge reveals available sample rate, bit depth, and codec. [Android controls](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/navigation/FullScreenPlayerControls.kt) · [iOS slider](../../iosApp/iosApp/Playback/Views/PlayerSlider.swift) · [iOS quality mapping](../../iosApp/iosApp/Playback/LibraryPlayback.swift)
- **Queue.** Opening Queue positions it at the current track in active order. Playback advancing while the panel is open preserves the listener's viewport. Tap a row to select it, drag a handle to reorder, or use Shuffle and Repeat in the header. The closed Queue button shows one status glyph, with Shuffle taking precedence over Repeat. [Android queue panel](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/navigation/FullScreenPlayerQueuePanel.kt) · [iOS queue panel](../../iosApp/iosApp/Playback/Views/PlayerQueuePanel.swift)
- **Lyrics.** In layouts with auto-hide, five seconds without input on the controls collapses them and gives Lyrics more room. Holding a control suspends the timer. The reveal button brings the controls back and starts a fresh delay. Leaving Lyrics restores the controls. Screen-awake is a separate, off-by-default preference. For example, pausing playback releases the screen-awake request while the Lyrics panel stays open. [Android auto-hide](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/navigation/LyricsControlsAutoHide.kt) · [iOS auto-hide](../../iosApp/iosApp/Playback/Views/LyricsControlsAutoHide.swift)
- **Artwork settings.** Solid uses a cover-tinted fallback surface. Living Artwork defaults to Mesh Gradient and also offers Blurred. Changing Blurred → Solid → Living Artwork restores Blurred. Mesh deforms cover-derived color through a moving mesh. Blurred animates layered copies of the cover through blur, color, and distortion passes. [Android artwork preferences](../../androidApp/src/main/kotlin/me/misa198/airmedy/player/PlaybackPreferences.kt) · [iOS Playback Settings](../../iosApp/iosApp/Features/Settings/PlaybackSettingsView.swift)

## Android

### Adaptive layout

[FullScreenPlayer](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/navigation/FullScreenPlayer.kt) classifies the current window in dp after safe drawing insets and cutouts, before content padding and animation. Apply the following rules in order. For example, 359 × 800 uses Square, 1000 × 1000 uses Phone, and rotating 900 × 1200 to 1200 × 900 switches Phone to Wide. Compact landscape such as 839 × 400 uses Square. [Layout rules](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/navigation/AdaptivePlayerContent.kt)

| Safe window | Mode |
| --- | --- |
| Invalid or unmeasured dimensions | Phone |
| Width below 360dp | Square |
| Width ≥ 840dp, height ≥ 400dp, and width greater than height | Wide |
| Remaining landscape windows | Square |
| Remaining width ≥ 600dp and height ≥ 480dp | Phone |
| Remaining width-to-height ratio within 0.8–1.25 inclusive | Square |
| Remaining windows | Phone |

- **Phone.** Main centers the square cover in the space remaining above metadata and the bottom-aligned controls. The expanded cover pauses at 75% even while a new paused track loads. Lyrics and Queue use a compact header. At safe width ≥ 600dp and ratio ≥ 0.60, each side inset becomes 10% of the safe width across all three views. For a 600 × 900dp window this gives 60dp per side. Other Phone windows use 20dp. During a queue reorder the controls slide away and the Queue panel grows into their space. The list reserves that space after its last row, so its rows stay in place while the panel grows and shrinks. A row dropped partly behind the returning controls leaves the list still, and one they would hide completely scrolls back into view. During a scrub, the pending seek survives layout changes until the playback position confirms it. [Phone layout](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/navigation/PhonePlayerLayout.kt) · [Seek state](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/navigation/PlayerSeekState.kt)
- **Square.** Main places metadata and seek/transport above the fixed Lyrics and Queue footer, over cropped artwork with a 60% themed overlay. Tap the active panel to return to Main or the other panel to switch directly. The drag handle and footer stay available during queue reorder. Volume, output, and metadata More are omitted. Horizontal track swipes cover Main except where the pointer starts on the seek slider or a button's touch target, including disabled buttons and the quality badge. The exclusion lasts until release. In Lyrics and Queue, horizontal drags leave the current track unchanged. [Square layout](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/navigation/SquarePlayerLayout.kt) · [Fullscreen gestures](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/navigation/FullScreenPlayerGestures.kt)
- **Wide.** The left column holds artwork, metadata, and controls. Horizontal track swipes start in its artwork or metadata area. The right column always shows Lyrics or Queue, so tapping its active button leaves it open. A missing selection displays Lyrics while keeping Main as the fallback on return to Phone or Square. Queue dragging stays in the right column and leaves the left controls available. Below 480dp safe height, artwork sits beside metadata above the controls. At 480dp and up, the equal columns share a centered group capped at 1280dp. The column gap grows from 0dp at 840dp width to 48dp at 1280dp and stays there. At 1280 × 720dp or larger, each vertical system inset gets only the padding needed to reach 32dp. For example, 20dp needs 12dp more and 36dp needs none. [Wide layout](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/navigation/WidePlayerLayout.kt)
- **Controls and lyrics sizing.** Phone and Wide reserve space for system volume and output in each panel's visible controls. At a safe width-to-height ratio ≥ 0.60 (using half width for Wide), the main gaps shrink from 16dp to 8dp and the volume-to-footer gap from 4dp to zero. Wide at safe height ≥ 480dp uses 28sp/38sp for the main lyrics line. Large Wide at ≥ 1280 × 720dp scales that typography by 1.6, giving 44.8sp/60.8sp. Other layouts use the standard headline style. [Control layout](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/navigation/FullScreenPlayerControls.kt) · [Lyrics sizing](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/navigation/FullScreenPlayerLyricsPanel.kt)

Swipe down or use Back to close fullscreen. A horizontal fullscreen swipe needs a predominantly horizontal drag of 52dp, or a fast flick of at least 28dp. Resize cancels in-flight gestures and dismisses context menus. Folding features reach the host, but the layout still uses the actual safe window without hinge partitioning. The app requests portrait below 600dp smallest width and respects user rotation from 600dp up. The `dev` flavor overlays the current mode name for resize checks. [Fullscreen host](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/navigation/FullScreenPlayer.kt) · [MainActivity](../../androidApp/src/main/kotlin/me/misa198/airmedy/MainActivity.kt)

### Gestures and controls

The mini player also opens fullscreen interactively on a swipe up. Reversing the pull before release can return it to rest. A downward swipe clears the playback queue and dismisses the mini player, and a long press opens the current track menu without also opening fullscreen. The fullscreen quality badge opens a dialog capped at 420dp including side margins, keeping its width bounded in Wide. [MiniPlayer](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/navigation/MiniPlayer.kt) · [Quality dialog](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/navigation/FullScreenPlayerMetadata.kt)

Phone Lyrics auto-hides its controls. Wide and Square keep their layout-specific controls visible. Android owns `FLAG_KEEP_SCREEN_ON` while the fullscreen Lyrics panel is visible, playback is playing, and the keep-awake preference is enabled, including an empty Lyrics panel. Leaving the panel or fullscreen, pausing, or turning off the setting clears the window flag. Wide's default Lyrics panel qualifies for the flag. [Fullscreen host](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/navigation/FullScreenPlayer.kt)

### Artwork rendering

Phone, Wide, and Square Lyrics/Queue can use Living artwork. Square Main always uses the cropped cover and releases the Living renderer once the transition back to Main settles. Phone and Wide add a soft cover shadow with Living selected. With artwork blending enabled, the cover and fallback gradient blend over three seconds from the automatic audio crossfade's start. A two-second audio overlap ends one second before that visual blend. A Living renderer receives the incoming cover early and runs its own transition keyed by artwork path. Re-decoding the same file keeps the current transition. [Cover and backdrop](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/navigation/FullScreenPlayerArtwork.kt) · [Transition clock](../../androidApp/src/main/kotlin/me/misa198/airmedy/player/PlaybackModels.kt)

Mesh samples a filtered 32 × 32 cover through a bicubic mesh and eases new covers in at a 500ms fade rate. Removing artwork fades Mesh to transparency. Blurred animates four cover sprites through Gaussian, color, and bulge passes and crossfades covers over one second. A missing cover keeps the last Blurred scene. Both styles draw into offscreen OpenGL ES framebuffers on a dedicated thread at 20% of view width and height and about 30 fps. Compose displays the latest immutable bitmap and applies stable achromatic dither at display resolution, keeping clipping and Haze transforms in its own draw graph. GL setup or render failure leaves the Solid fallback visible and preserves the saved style. [Renderer](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/navigation/LivingArtworkBackground.kt) · [Mesh and blurred scenes](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/navigation/LivingArtworkScenes.kt)

## iOS

### Layout and gestures

The mini player shows Previous, Play/Pause, and Next when expanded. Inline beside the minimized tab bar it shows Play/Pause and Next, with Previous available on the metadata area through VoiceOver or a right swipe. A committed metadata swipe holds the release offset until the track updates, then brings the incoming text to rest. If Previous restarts the same song, the current text returns to rest. Long titles and artists marquee in the mini player and in both fullscreen header sizes. Reduce Motion keeps text still during swipes and truncates overflowing metadata visually. [MiniPlayerView](../../iosApp/iosApp/Playback/Views/MiniPlayerView.swift) · [PlayerMarqueeText](../../iosApp/iosApp/Playback/Views/PlayerMarqueeText.swift)

Fullscreen usually stacks seek, transport, system volume, and AirPlay below the media area. When the available height is below 640pt and width exceeds height, it places controls beside the media area. iPhone declares portrait and iPad also supports upside-down portrait and both landscape orientations. In the expanded header, pausing shrinks the artwork to 75% around its center and keeps it small while another track loads paused. Selecting Lyrics or Queue moves the cover into a compact header with fixed cover size. Tap the active button or compact cover to restore the expanded cover. Switching directly between panels keeps the compact header. [Fullscreen layout](../../iosApp/iosApp/Playback/Views/FullScreenPlayerView.swift) · [App target orientations](../../iosApp/iosApp.xcodeproj/project.pbxproj)

A horizontal drag starting in the media area moves the metadata with the finger. A 52pt swipe, or a swipe of at least 28pt at 1200pt/s or more, sends Next or Previous. A downward drag follows the finger after locking to the vertical axis and closes fullscreen past the distance or flick threshold. With a panel open, the header and grabber handle dismissal so the panel can scroll. VoiceOver Escape also dismisses. Transport controls use 44 × 44pt targets and reject drags across a button. [Fullscreen gestures and transport](../../iosApp/iosApp/Playback/Views/FullScreenPlayerView.swift)

### Queue, volume, and Lyrics

During a queue reorder, the controls slide away and the dragged row retains its size. A selection haptic marks the lift and each row the dragged row passes. Holding near a vertical edge scrolls the table once the finger has moved from where the row was lifted, so a row lifted near the controls stays put while the panel grows. A cancelled drag or an order change from another source discards the temporary move. Upcoming rows can be swiped to remove or held to open the shared track menu, and VoiceOver exposes Move up and Move down. The current row shows animated playback bars that settle on pause or with Reduce Motion. Queue row menus omit Add to Queue and the current row also omits Play Next and Remove from Queue. [PlayerQueuePanel](../../iosApp/iosApp/Playback/Views/PlayerQueuePanel.swift)

Seek and volume use relative sliders. A drag over one tenth of the track adds 20 seconds to a 200-second song. Seek commits on release, system volume changes during the drag, and VoiceOver can adjust seek in 10-second steps. On an AirPlay route iOS does not apply that volume, so the volume slider is dimmed, disabled, and frozen at the volume it showed before the route changed. Hardware volume buttons that change the AirPlay volume leave it in place. AirPlay uses the system picker and highlights the button when an AirPlay route is active. A named destination can show `iPhone → Living Room` beneath the button. A generic route named `AirPlay` leaves that line hidden and the picker remains available. The quality badge opens an iOS alert. [PlayerSlider](../../iosApp/iosApp/Playback/Views/PlayerSlider.swift) · [SystemVolumeSlider](../../iosApp/iosApp/Playback/Views/SystemVolumeSlider.swift) · [AirPlay and badge](../../iosApp/iosApp/Playback/Views/FullScreenPlayerView.swift)

Lyrics auto-hide runs in the stacked layout once fullscreen has entered and VoiceOver is off. Scrolling lyrics leaves the timer alone. An inactive scene, such as Control Center or Notification Center pulled over the app, pauses the timer and keeps collapsed controls collapsed. With keep-awake enabled, fullscreen holds the shared idle timer only while playing in an active scene on Lyrics with no track sheet covering it. Closing a player or presenting a track sheet releases its hold. For example, opening Find Lyrics returns idle timer ownership to any other active holders. [Fullscreen player](../../iosApp/iosApp/Playback/Views/FullScreenPlayerView.swift) · [IdleTimerHolds](../../iosApp/iosApp/App/IdleTimerHolds.swift)

### Artwork rendering

The fullscreen cover retains the last decoded cover while a new artwork file loads and shows a placeholder for a missing or unreadable file. The UIKit artwork surface blends for three seconds when triggered by an automatic audio crossfade. Opening fullscreen 1.5 seconds after the crossfade starts shows the cover blend halfway through if both images arrive in time. Otherwise it opens on the incoming cover. Reduce Motion skips that blend. [Fullscreen cover](../../iosApp/iosApp/Playback/Views/FullScreenPlayerArtwork.swift) · [Playback snapshot](../../iosApp/iosApp/Playback/PlaybackService.swift)

Solid tints the dark player surface with the average of visible cover pixels. Both Metal Living Artwork styles layer above that tint and retain the previous cover while a new file is decoding. A missing or unreadable cover returns to the dark player surface. The Metal views pause when the scene becomes inactive. Reduce Motion lets cover transitions settle, then stops continuous animation. [Backdrop](../../iosApp/iosApp/Playback/Views/FullScreenPlayerBackdrop.swift) · [Metal renderers and shader](../../iosApp/iosApp/Playback/Views/ArtworkBackdrop)

## Persistence and lifecycle

- Android stores background mode, style, blend, quality-badge, and keep-awake preferences in DataStore. iOS stores them in `UserDefaults`. Blend and the quality badge default to on, and keep-awake defaults to off. An absent or unrecognized style resolves to Mesh. [Android preferences](../../androidApp/src/main/kotlin/me/misa198/airmedy/player/PlaybackPreferences.kt) · [iOS preferences](../../iosApp/iosApp/Playback/PlaybackPreferences.swift)
- Android scopes the saved queue and lyric viewport to the layout with `SaveableStateHolder`, preserving it across resize and Activity recreation. Layouts share the selected panel. Lyrics browsing state is scoped to the current track and text. Opening Queue sets its initial viewport once per panel opening. iOS keeps panel selection in the current fullscreen presentation. Closing and reopening starts on the expanded cover. [Android fullscreen host](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/navigation/FullScreenPlayer.kt) · [iOS fullscreen host](../../iosApp/iosApp/Playback/Views/FullScreenPlayerView.swift)
- Android's Living renderer stops scheduling frames below lifecycle `STARTED` and releases the GL thread, framebuffers, and textures on disposal. If Android animations are disabled, cover fades settle before scheduling stops. iOS dismantles the Metal view and cancels preparation when its backdrop is removed. [Android renderer](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/navigation/LivingArtworkBackground.kt) · [iOS Mesh renderer](../../iosApp/iosApp/Playback/Views/ArtworkBackdrop/LivingArtworkBackground.swift) · [iOS Blurred renderer](../../iosApp/iosApp/Playback/Views/ArtworkBackdrop/BlurredArtworkBackground.swift)

## Desktop interop

The player reads track metadata, artwork, and available lyrics from the active mobile library mirror. For example, a previously synced cover and a local Favorites change remain usable offline. Desktop transfer and authorization follow the [macOS mobile sync contract](../../../catalog/mobile-sync/README.md). [Mobile library sync](../library-sync/README.md) · [Favorites reconciliation](../playlists/README.md)

## Invariants

- The playback snapshot owns the current track and active queue order. Commit a queue edit through the playback API and preserve current track identity when rows move around it.
- Layout and panel changes preserve playback. Cancel transient drags and discard queue drops after the corresponding panel has closed or the presentation is gone.
- Keep the Android volume row and output switcher in the Phone and Wide control groups through resize. In Square Main, protect the slider and full button hit areas from track swipes.
- Track screen-awake requests and artwork render resources with the presenting UI. A settings change persists the user's choice even when the current layout or a renderer failure uses a fallback.

## Verification

Focused Android host tests exercise safe-window thresholds, orientation requests, seek confirmation, swipe classification, auto-hide timing, mesh and blurred scenes, and stable dither. Compose coverage in [AdaptivePlayerTest](../../androidApp/src/androidTest/kotlin/me/misa198/airmedy/ui/navigation/AdaptivePlayerTest.kt), [FullScreenPlayerTest](../../androidApp/src/androidTest/kotlin/me/misa198/airmedy/ui/navigation/FullScreenPlayerTest.kt), [MiniPlayerTest](../../androidApp/src/androidTest/kotlin/me/misa198/airmedy/ui/navigation/MiniPlayerTest.kt), [WidePlayerSwipeTest](../../androidApp/src/androidTest/kotlin/me/misa198/airmedy/ui/navigation/WidePlayerSwipeTest.kt), [FullScreenPlayerArtworkTest](../../androidApp/src/androidTest/kotlin/me/misa198/airmedy/ui/navigation/FullScreenPlayerArtworkTest.kt), and [LivingArtworkBackgroundTest](../../androidApp/src/androidTest/kotlin/me/misa198/airmedy/ui/navigation/LivingArtworkBackgroundTest.kt) checks placement, panel and gesture interactions, theme variants, and artwork clipping.

```bash
rtk proxy ./mobile/gradlew -p mobile :androidApp:testDevDebugUnitTest \
  --tests '*AdaptivePlayerContentTest' --tests '*PlayerOrientationTest' \
  --tests '*FullScreenPlayerSeekTest' --tests '*FullScreenPlayerSwipeTest' \
  --tests '*FullScreenPlayerQueueStatusTest' --tests '*LyricsControlsAutoHideTest' \
  --tests '*LivingArtworkTest' --tests '*ArtworkDitherTest'
rtk proxy ./mobile/gradlew -p mobile :androidApp:assembleDevDebugAndroidTest
```

On iOS, [FullScreenPlayerTests](../../iosApp/iosAppTests/FullScreenPlayerTests.swift) cover artwork blends, queue drag and viewport, gestures, sliders, AirPlay route display, and screen-awake. [MiniPlayerSwipeTests](../../iosApp/iosAppTests/MiniPlayerSwipeTests.swift) cover swipe classification and return motion. [LyricsControlsAutoHideTests](../../iosApp/iosAppTests/LyricsControlsAutoHideTests.swift) cover timing and cancellation. [FullScreenPlayerBackdropTests](../../iosApp/iosAppTests/FullScreenPlayerBackdropTests.swift) cover Solid tint and shader loading. Use an available simulator UDID.

```bash
rtk proxy xcodebuild test -project mobile/iosApp/iosApp.xcodeproj -scheme Airmedy \
  -destination 'id=<simulator-udid>' -only-testing:iosAppTests/FullScreenPlayerTests \
  -only-testing:iosAppTests/MiniPlayerSwipeTests -only-testing:iosAppTests/LyricsControlsAutoHideTests \
  -only-testing:iosAppTests/FullScreenPlayerBackdropTests
```

Device checks cover GPU appearance and frame pacing during a cover blend, Haze clipping during panel motion, real window resizing and folding, system volume and route changes, and VoiceOver or TalkBack. Android emulator and device test runs require explicit authorization. [Mobile verification rules](../../AGENTS.md#workflow-and-verification)
