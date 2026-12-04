# Android Compose UI

This catalog records the Android UI boundaries and contracts in `androidApp`.
Mobile does not share Vue, Tailwind, or UI code with desktop; iOS remains frozen
scaffolding.

## Ownership and data flow

```text
MainActivity (Android composition root)
        │ collects state, Android integrations, one-off effects
        ▼
App / AppUiState / AppDestinationModels / PlaybackModel
        │ immutable state + callbacks
        ▼
AppDestinationContent ── screens / shared composables
        │
        └── AppIntent → MainActivity / ViewModel → sharedLogic or Android adapter
```

`MainActivity` constructs dependencies, collects ViewModel and
`PlaybackController` flows lifecycle-aware, and handles Android-only effects:
system music volume, the media output switcher, Last.fm callback, and system
bars. It does not contain rendering logic.

`App.kt` is the Compose shell: theme, Haze host, stack/page state, chrome, popup
and bottom-sheet hosts, and the mini/fullscreen player. It receives immutable
models and emits `AppIntent`; do not put an Android service, Room, or network
dependency in a composable.

| Boundary | Contract |
| --- | --- |
| `AppUiState` | Selected destination, independent navigation stacks, and page/detail selection. |
| `AppDestinationModels` | State and callbacks per domain: Home, Insight, Library, and Settings. Avoid one app-wide callback bag. |
| `PlaybackModel` | Playback state, queue, and actions; player UI does not access the service directly. |
| `AppIntent` | Navigation, theme/accessibility preferences, and external navigation from the shell to the host. |
| Screen ViewModels | State transforms, query/sort, and app use-case calls. Android UI state belongs here; business rules belong in `sharedLogic`. |

## Navigation and shell

The four root destinations are Home, Insight, Library, and Settings. Each has
its own stack; switching tabs preserves the page in every other tab.
`AppDestinationContent` is the common router and owns the transition host and
nested-scroll signal. Page metadata (title and direction) belongs in
`ui/navigation/AppNavigationMetadata.kt`, not in individual screens.
During a stack transition, the outgoing page renders from its last `StateFlow`
snapshot until its animation completes; inactive flows remain unsubscribed.

`StackPageLayout` provides the screen frame, header/back affordance, and inset
contract. Screen content must use its `contentPadding`, never estimate floating
navigation or mini-player dimensions. Long lists use `LazyColumn` or
`LibraryVirtualList`, never an eager column.

`NavigationChrome` coordinates the floating navigation and mini player. The
shell owns their geometry, compact state, and fullscreen-player visibility.
`NavigationChromeScrollAccumulator` receives user scroll deltas to collapse or
expand chrome; a screen emits its delta through `AppDestinationContent` and
never controls chrome directly.

The fullscreen player is a shell overlay, not a destination. It consumes
`PlaybackModel`; its queue reorder and lyrics panels dispatch through playback
callbacks. Opening the Media Output Switcher is an Android host action, not a
platform API call from a composable.

## Theme, glass, and accessibility

### Startup update notice

`MainActivity` constructs the Android release source, DataStore notice history,
and `AppUpdateViewModel`. The `prod` flavor starts one check per Activity/ViewModel
session; recomposition, configuration changes, and foreground returns retain that
check and pending dialog. The `dev` flavor does not start it. Shared
`CheckForAppUpdate` with `ReleaseChannel.Android` accepts `android-vX.Y.Z` release tags and owns numeric version
comparison and already-shown eligibility.
The version is persisted atomically before exposing dialog state; errors skip
presentation, log through the Android host, and permit retry next session.

`App` receives immutable `AppUpdate` state and a dismiss callback. `AppUpdateDialog`
shows a localized title, version and Markdown GitHub notes (or a localized empty
fallback) through `AirmedyDialog`'s optional content slot. Later, Back and outside taps dismiss it; Update
dismisses and emits the existing external-URL intent to the release page.
Dismissal does not erase history. See `releases/README.md` for publication and
at-most-once persistence semantics. Android host tests cover parsing, state and
history; `AppUpdateDialogTest` covers Light/Dark, long notes and both actions.

`ReleaseNotesMarkdown` uses Markwon in a native Android `TextView`, with HTML,
image, table, task-list and strikethrough plugins. Standard headings, emphasis,
lists, quotes, links and code are supported. Markdown images and HTML `<img>`
load asynchronously (including SVG through AndroidSVG) and fit the available
width even when HTML specifies an oversized width; relative image paths resolve
against the repository at the mobile release tag. Text, links, code, tables and
checkboxes follow `AirmedyColors`, including after theme changes. Only HTTP(S)
image/link destinations are accepted. Links use the existing external-URL host
action, with no embedded browser or JavaScript. Failed Markdown images retain
alternative text while notes remain usable. Removing the view cancels Markwon's image/table
callbacks and shuts down its image executor; network waits are bounded.
`ReleaseNotesUrlTest` guards destination resolution; `ReleaseNotesMarkdownTest`
covers formatted spans, links, theme changes and both Markdown/HTML images using
a local test server, including an image failure. These UI tests require explicit
device/emulator authorization to run; compiling their APK remains host-only.

`AirmedyDialog` caps its surface width at 420dp and height at 85% of the configured
screen height. Its title/body region scrolls while the action buttons remain
outside that region, so long release notes do not hide the actions.

### Local network permission

Android 17+ Sync Settings shows a themed permission card before pairing or LAN
connections are available. The host owns the Activity Result permission request,
persists whether a request has been made, offers app settings after permanent
denial, and refreshes permission state on resume. The UI never requests LAN
access at startup; offline playback remains available. The scanner/add action
is gated by permission, including a restored scanner destination.

`SyncViewModel` gates saved-route MQTT, mDNS, pairing and incoming sync and
reconciliation requests. Revocation cancels pairing/reconciliation, disconnects
MQTT, stops discovery and asks the host to cancel the foreground sync service;
it never clears the binding or local library. Granting access attempts the saved
route once and resumes discovery only under the existing visible-screen rules.
A desktop pairing link opened before access is granted is held in memory and
paired once access is granted.

The sync session declares this build in its MQTT CONNECT user name
(`SyncCompatibility.hello`). When the desktop refuses it as incompatible, the session stops
retrying and Sync Settings says whether the phone or the desktop needs an update; the pairing is
kept and the next compatible connection clears the message. See the repository mobile-sync
catalog for the contract.
The sync runtime and service also check permission before accepting a transfer.
`LocalNetworkAccessTest` and `SyncViewModelTest` cover permission states and
network lifecycle on the host. `SyncContentTest` covers retry/settings actions
and card removal in Light/Dark; its APK can be built without running a device.

### Theme tokens

`AirmedyTheme.kt` and `AirmedyColors` are the single source of truth for colour.
`AirmedyTheme` also provides Material `LocalContentColor` from `textMain`.
`MaterialTheme` alone does not update this ambient, so uncolored Text/Icon slots
would otherwise retain Material's dark default in Dark mode. Dialogs and bottom
sheets inherit the themed foreground; explicit muted/primary colors still win.
`AirmedyBottomSheetTest` checks default and explicit slot colors while switching
Light/Dark, and `AppNavigationTest` covers the actual Lyrics info action.

Composables use `LocalAirmedyColors.current` or `MaterialTheme`; feature code
must not introduce raw `Color(...)` values. Supported modes are System, Light,
Dark, and OLED. OLED persists as `oled` through `ThemePreferences`, uses light
system-bar icons, and inherits Dark foreground/accent tokens.
Its app and player base backgrounds are pure black; cards and glass use darker
neutral surfaces inspired by desktop Black. System continues to follow Light/Dark.
`ThemeModeTest`, `MainViewModelTest`, and `AirmedyThemeTest` cover restoration,
selection persistence, and palette invariants on the host; `AppearanceContentTest`
covers OLED selection and Compose/Material token propagation.
Primary remains rose; inactive controls use themed foreground rather
than an unrelated accent.

Glass uses `liquidGlassBackground` or existing glass primitives and applies Haze
only with a `hazeSource`. With `reduceTransparency`, the shell creates no Haze
state; a new feature must remain legible on that path. Strong blur belongs only
to persistent navigation, never each row or card. Backdrop sampling stays at
full resolution (`HazePerformanceMode.Quality`) in the shared helper, including header
and Back controls; per-screen downsampling causes visible low-resolution
artifacts. `LiquidGlassTest` checks that blur samples the supplied Haze source;
visual quality and GPU cost require an authorized device check.

Icons use `MaterialSymbol` and the Material Symbols Rounded font. Display text
and content descriptions come from Android resources. Interactions retain a
48dp minimum target, selected semantics, and state labels for Compose tests and
assistive technology. Preserve window and system insets through the shell rather
than hard-coded bottom padding.

## Screen families

| Area | Entry point | Preserve |
| --- | --- | --- |
| Home | `HomeContent` | State comes from the Home destination model; track actions use playback callbacks. Empty sections are omitted, and a one-track section uses one grid row. |
| Insight | `InsightContent`, `InsightViewModel` | Derived listening/library analytics; filters and periods stay in the ViewModel. |
| Library | `LibraryContent` and `Library*Content/ViewModel` | Virtualized lists; sort, filter, and page state belong to the ViewModel. |
| Details | `Album/Artist/Genre/Composer/PlaylistDetailsContent` | ID selection is in `AppUiState`; playback builds its queue through the ViewModel/controller. |
| Settings | `SettingsContent`, `AppearanceContent`, playback/sync/integration screens | Preferences and Android adapters are in the host/ViewModel. Lyrics Settings shows the source above the Providers and Formats cards. Provider rows have switches and reorder grips. Format rows have reorder grips across all nine shared lyric formats, with saved priorities retained on upgrade. Desktop sync remains the default source. |
| Player | `MiniPlayer`, `FullScreenPlayer`, Queue/Lyrics panels | Render `PlaybackModel`; all mutations use playback actions. |

The Album Details hero shows the total track duration to the second, matching
macOS. It uses `m:ss` below one hour and `h:mm:ss` from one hour onward.

The Tracks sort menu offers name, artist, duration, album, year, release date,
original date, play count, disc number, track number, album artist, composer,
and date added. The Albums display menu offers name, artist, year, and date
added in both list and grid layouts. Both menus support ascending and descending
order and scroll when their options exceed the available height. Tracks,
Albums, Artists, Genres, and Composers each remember their sort option and
direction independently across app restarts. Album Year
comes from the synced album release date. Track Year uses the first available
year from the track release date, track original date, and album release date.
Track Release Date uses that same source order and compares the full stored
partial date. Track Original Date uses the track original date, track release
date, album original date, then album release date. For all three sorts,
tracks without a date from any applicable source appear first in ascending
order and last in descending order. Within that group, newest additions come
first, with title and track ID breaking ties. Track album sorting uses the
album's sort title when present.

Track Info displays Release Date and Original Date immediately above Copyright.
Each date keeps its synced precision and its row is omitted when the value is blank.

Mood Radio is enabled only by the active sync manifest's
`library_analysis_enabled` flag. A disabled replacement snapshot ends the
in-memory radio session and stops refills without changing the current queue.
The fullscreen track menu exposes Start Mood Radio only for tracks whose active
analysis includes energy, danceability, brightness, and tempo.

Playlist, favorite, and sync UI must not infer data from a desktop local database.
They read the Android mirror/state exposed by adapters. Context menus receive
action callbacks; they do not mutate Room or the queue themselves.
Favorites use the rounded star glyph throughout the player, playlist artwork
fallbacks, and track/album menus; the player star is filled only when selected. The track menu uses a star with
a minus for Remove from favorites and a plain star for Add. `MaterialSymbol`
composes the minus with the bundled star because the font has no star-minus glyph.

Only normal playlist detail menus expose a reorder mode; playlist list menus
omit it. Its grips emit one
`MOVE_TRACK` mutation when a drag ends; the Android optimistic projection
renders the resulting order while desktop reconciliation confirms it. Favorites
and smart playlists do not expose manual reordering.

While a replacement sync plan is staging, playlist details continue to render
the local playlist projection. That projection is removed only after the new
plan activates, when its synced replacement is already available.

The Sync settings page provides a single ActionList FAQ row and, when the active snapshot enables library analysis, its library-analysis percentage. It emits
`AppIntent.OpenExternalUrl`; the Android host owns opening the browser.

About shows the installed version and links to GitHub, the Airmedy sponsorship
page, the app license, and third-party licenses. Tapping Sponsor opens the
sponsorship page through the Android host. Tapping Third-Party Licenses below License
asks the Android host to open the repository's `NOTICES` file in the browser.
[AboutContent](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/screens/AboutContent.kt)

## Shared composables

`ui/components` is a reusable Android Compose layer, not a new mini design
system. Reuse the existing primitive before making another component:

| Need | Reuse |
| --- | --- |
| Page frame/header | `StackPageLayout`, `StackPageHeader`, `AirmedyBackButton` |
| Floating glass/buttons | `liquidGlassBackground`, `AirmedyIconButton`, `AirmedyPillButton` |
| Text input / slider / selection | `AirmedyTextField`, `AirmedyTrackSlider`, `Selection`, `RadioList` |
| Settings annotation | `TextHelper` |
| Rows/lists | `TrackRow`, collection rows, `LibraryVirtualList`, `InsetListDivider` |
| Modal/menu | `AirmedyBottomSheet`, `AirmedyDialog`, `AnchoredPopupMenu`, context menus |
| Artwork and status | `DetailHero`, `DiscCard`, `AirmedyPlayingIndicator`, `MaterialSymbol` |

`AirmedyDialog` supports both confirmations and one-action alerts. The app
shell renders the transient insufficient-storage sync failure above every
destination from `AndroidSyncState.Failed`; its Close callback resets the
runtime state to `Idle`, and the failure is never persisted.

Android Settings uses a 20dp gap between sections.
`ActionList` also reserves 12dp between row titles and custom trailing content,
including switches, so wrapping labels cannot touch the control.

Lyrics plugin cards place a switch and a 48dp reorder grip beside each name. Providers with a valid manifest homepage also have an inline Homepage link beside the version that opens the system browser.
Below the provider name, the type appears first, followed by the manifest version when present.
Only the grip starts a vertical drag. The dragged row stays within its card
while neighboring rows slide aside. Dropping commits the order once, and
cancellation restores the original order. The grip offers accessible Move up
and Move down actions. `LyricsPluginSettingsViewModel` loads preferences and
serializes writes through the shared service, reverting its preview on error.
The Providers card ends with a centered Install plugin text action that uses
the primary color when enabled. The row opens Android's file picker for plugin
ZIPs and is disabled while a plugin operation is in progress.
Installation failures open an `AirmedyDialog` with a Close action. Dismissal
clears the installation error without changing provider preferences.
Successful installation refreshes the cards. Picker cancellation leaves the
configured providers as they were.
Swipe a user-installed provider left to reveal Delete, then tap it to remove
the provider. Swipe right to close the action. The reorder grip also offers
Delete as an accessibility action. Bundled providers have no Delete action.
Successful removal refreshes the provider list and leaves cached lyrics available.

`TextHelper(text, modifier)` renders non-interactive, wrapping annotations in
body-small typography and theme `textMuted`, with horizontal insets aligned to
section labels. Place it outside the card it explains; it does not own strings
or settings state. Playback Settings uses it below the background radio card
to explain GPU cost and recommend Solid for less powerful devices, in every
supported locale. `TextHelperTest` covers wrapping and theme typography/color.


`RadioList<T>` is a controlled single-choice list using the existing
`SelectionOption<T>` resource/dynamic labels, `selectedValue` and
`onValueSelected`. It owns selectable-group/radio semantics, row touch targets,
inset dividers and a trailing primary-color check. The caller owns the card and
section title; Playback Settings wraps it in `LabeledCard`. `RadioListTest`
covers generic values, resource labels, external state changes and the check
color in light/dark themes.


Extract a component only when it has no domain state and already has at least
three call sites. Keep screen-specific composables beside their screen. A new
component accepts explicit state and callbacks; it does not accept a ViewModel
or Service for convenience.

The Albums Grid and Library Recently added section share `discGridItems` inside
virtualized `LazyColumn` rows. Each screen measures its available width and
subtracts its horizontal content padding before calling `discGridColumnCount`:
minimum card width 150dp, horizontal gap 12dp, and at least one column. Cards
share row width equally; empty slots keep the last row from stretching. Width
changes recompute the columns without resetting list state. Albums passes the
same column count to the alphabetical index so letter jumps target the correct
lazy row. Home/Search horizontal carousels retain their existing layouts.
`DiscGridTest` covers column thresholds and alphabetical row mapping; the two
Library screen Compose tests cover resize and incomplete rows.

`LibraryTextFilter` keeps its active edit buffer locally so delayed list
filtering cannot replay an older query into `BasicTextField` and disturb the
cursor. It still reports every edit to the owning ViewModel. The IME Done action
and taps outside the active field clear focus so Android dismisses the keyboard.
Library list and search empty states render only after their ViewModel receives
the first Room-backed snapshot; initial loading stays visually neutral.
When a page with a library search/filter input is popped from its destination
stack, the shell resets that page's query before it can be opened again.

`AirmedyMarqueeText` is shared by mini-player and fullscreen title/artist labels.
It uses Compose `basicMarquee`: overflowing text loops in one direction with a
32dp trailing gap, 20dp/s motion, and a three-second pause before each cycle.
Text that fits stays still, and system-disabled animations disable scrolling.
Changing text restarts the initial pause. Compose owns measurement, repeated
drawing, and animation cleanup. Only the original text is exposed to accessibility.
Mini-player and fullscreen title/artist labels enable its optional trailing alpha
mask when text overflows, softening the edge beside playback controls and
Favorite/More in expanded and compact modes.
The mask reveals the existing background and leaves fitting text unchanged.
`AirmedyMarqueeTextTest` covers overflow motion, its initial pause, fitting text,
and the trailing fade in light and dark themes.

## Player UI contracts

### Fullscreen artwork background

Playback Settings owns a persisted Solid/Living artwork selection in Android
`PlaybackPreferences`; its absent/default value is Living artwork. The selection
is a separate labeled card below the main Playback Settings card. Its Solid
and Living artwork rows form a radio group: the whole row selects the value,
and the selected row shows a trailing check in theme primary. Existing saved
choices are preserved. The host collects it
lifecycle-aware and supplies it through the Settings and Playback models.
Solid retains the existing average-artwork-color backdrop. Living applies to
Phone, Wide, and Square Lyrics/Queue. Square Main always retains its cropped,
darkened artwork regardless of this preference. Phone and Wide give the foreground
cover a soft, rounded 24dp elevation shadow only with Living artwork selected.
The shadow uses the themed player backdrop and sits outside the image clip, so
artwork crossfades share one stable silhouette. `FullScreenPlayerArtworkTest`
compares pixels outside the cover for Living/Solid in Light and Dark themes.

With Blend artwork and background enabled, the fullscreen cover and fallback
gradient blend for four seconds from the start of an automatic audio crossfade.
For example, a two-second audio overlap ends halfway through the artwork blend,
and an eight-second overlap continues after the artwork blend finishes.

When Living artwork is selected, Playback Settings shows a second labeled card,
Living artwork style, with Mesh gradient and Blurred radio rows and a helper
line. It persists in `PlaybackPreferences` under `living_artwork_style` using
the macOS storage values `mesh`/`blurred`; absent or unknown values mean Mesh
gradient. Choosing Solid hides the card but keeps the saved style.

`LivingArtworkBackground` ports both macOS renderers and takes the displayed
cover itself, not a palette. During a playback crossfade it receives the
incoming cover early; the renderer then fades between covers on its own.
`FullScreenArtwork.source` (the artwork path) identifies a cover, so bitmaps
re-decoded from the same file never restart a fade.

- **Mesh gradient** (`LivingArtworkMesh`, `LivingArtworkImage`,
  `LivingArtworkFades`): the cover is reduced to 32×32, color-adjusted and
  box-blurred, then sampled through a randomly chosen bicubic Hermite mesh
  (one of six presets, or a generated 6×6 layout 20% of the time) whose texture
  coordinates rotate slowly, with a vignette. Each cover fades in over 500ms
  with ease-in-out-sine; older layers are released once the newest settles.
  Removing the cover fades everything out to transparency.
- **Blurred** (`BlurredArtworkScene`, `BlurredArtworkFilters`): four rotating
  cover sprites on a downsampled stage, one dense Gaussian with the variance of
  the macOS stacked blur chain, the saturation/brightness/contrast matrices, a
  final Gaussian, then two bulge warps with bicubic filtering over opaque black.
  Covers crossfade over one second; a missing cover keeps the previous one.
  The filter chain is sized from the canvas in dp, as macOS uses points.

Both run in an OpenGL ES 3.0 context on a dedicated `HandlerThread`, render into
framebuffer objects at 20% of the view's pixels and about 30fps, and read each
frame back into an immutable bitmap that a Compose `Image` displays without
further blur. The mesh pass and the blurred stage use up to 4× MSAA; blurred
intermediates are RGBA16F with an RGBA8 fallback. There is no
AndroidView/TextureView in the player background, so Haze recording and panel
transforms use the same Compose draw graph. Readback happens off the UI thread
and frame delivery keeps only the latest pending image. Published bitmaps must
not be mutated or recycled manually. `ArtworkDither` adds stable achromatic
noise at display-pixel resolution over the upscaled frame; it must not share the
image's scale layer. Its pixel values are procedural post-processing data, not
theme colors.

The renderer exists only while its background is composed. It stops scheduling
frames below lifecycle STARTED and releases its callbacks, GL thread, EGL
context, framebuffers, textures and buffers on disposal. With system animations
disabled it renders until cover fades settle, then stops. Until the first cover
is prepared it stays transparent over the themed player backdrop and its
dominant-color fallback. Shader/EGL/framebuffer failures fall back to Solid
without changing the saved preference. Covers and render state are Android UI
presentation data, not shared playback or sync state.

`LivingArtworkTest` checks mesh tessellation, seeded layout generation, layout
choice, the cover pixel filter, fades, sprite motion and the blurred filter chain
on the host against the macOS test vectors. Android tests cover preference
persistence, Playback Settings selection and adaptive player background choice.
`LivingArtworkBackgroundTest` samples both styles before and after the first
cover, checks that Mesh fades out when the cover is removed, and checks above a
moving panel with Haze recording enabled that artwork never escapes its bounds.
`ArtworkDitherTest` checks the noise distribution, achromatic channels and stable
seed on the host. The test APK can be built on the host; GPU appearance, Haze
integration and power usage require explicitly authorized device/emulator
verification.

### Adaptive fullscreen layout

The `dev` product flavor overlays the current `PlayerLayoutMode` enum name in
an inset-safe top-right badge. It follows resize without reserving content space
or adding a tap handler. The `prod` flavor never renders this diagnostic badge,
including debug builds.

`FullScreenPlayer` owns the background, open/close animation, dismiss handling,
selected panel, and pending seek. Layout components arrange artwork, metadata,
panels and controls supplied as slots. Classification uses the current window's
available dp after `WindowInsets.safeDrawing` (including display cutouts), before
content padding; animation transforms do not affect detection.

| Selection order | Layout |
| --- | --- |
| Invalid/unmeasured dimensions | Phone |
| Width below 360dp | Square (narrow-window fallback) |
| Width at least 840dp, height at least 400dp, and width greater than height | Wide (two columns) |
| Remaining width greater than height | Square (compact fallback) |
| Remaining width at least 600dp and height at least 480dp | Phone |
| Remaining width/height from 0.8 through 1.25 inclusive | Square |
| Remaining windows | Phone |

`AdaptivePlayerContentTest` locks the 360dp minimum Phone width and the narrow
portrait fallback; height alone cannot select Phone below this width.

There are only three layout modes: Phone, Square and Wide. Small Flip covers
use Square; large square and portrait windows, including Fold inner screens,
use the same Phone layout. Wide requires landscape orientation and enough
space for both columns; landscape windows without that space use Square, never
Phone. The compact fallback uses Square's artwork backdrop and single-panel UI
instead of shrinking a separate cover above the Phone controls. Rotation
from 900×1200dp to 1200×900dp switches Phone to Wide, while 1000×1000dp stays
Phone. Breakpoints use actual available space, not inches, PPI, or model names.

Phone and Wide always show the volume row (slider and both icons), including
Main, Lyrics and Queue and after resize. The output switcher stays available.
The previous volume-hiding thresholds now compact spacing instead: Phone uses
`safeWidth / safeHeight >= 0.60`; Wide uses `(safeWidth / 2) / safeHeight >= 0.60`.
The gaps between seek, playback and the volume/footer group shrink from 16dp to
8dp, and the volume-to-footer gap shrinks from 4dp to 0dp. Controls retain their
touch targets and volume stays visible, releasing 20dp for artwork. Invalid
sizes keep normal spacing. The phone control stack aligns to the bottom above
safe-area padding; extra height must not spread these controls apart.

Phone keeps 20dp horizontal content padding on narrow or tall windows. When
safe width is at least 600dp and safe width/height is at least 0.60, it uses 10%
of safe width on each side in Main, Lyrics and Queue. Queue retains its own
20dp row/header insets inside that adaptive frame; compact metadata may extend
through the base 20dp right inset but not the extra adaptive margin. Layout
selection and compact-control spacing still use the original safe window size.
`AdaptivePlayerContentTest` guards padding thresholds; `AdaptivePlayerTest`
guards content margins across panels, resize and both themes.

Phone computes artwork size inside safe drawing insets and bottom padding,
reserving height for metadata and the measured control stack, including volume,
before choosing the cover's square size. Wider covers must not grow into the
volume or footer controls.
In Phone mode, expanded metadata sits immediately above the seek controls with
bottom spacing, and artwork is centered horizontally and vertically in the
remaining area above metadata with a minimum 24dp gap. Opening Lyrics/Queue keeps the compact top header
and panel layout. The same geometry applies to every window using Phone.
On Phone Main, the cover stays scaled down while Next or Previous prepares a
track with playback still paused. `FullScreenPlayerTest` checks the cover bounds
during preparation and after the new track is ready.
Fullscreen metadata reserves the same line height for Latin and CJK track
titles and artists so switching tracks keeps the cover in place. The
short-screen artwork regression in `FullScreenPlayerTest` checks this across
scripts and also covers the 475×751dp Fold cover profile.
`AdaptivePlayerContentTest` covers landscape
selection and minimum dimensions; `AdaptivePlayerTest` covers compact Wide
artwork/control bounds in both themes and Square fallback. Its fixture sizes
represent safe space and add system insets to the outer player dimensions.

Wide places its drag handle above both columns, centered across the safe window.
At safe heights of at least 480dp, `WidePlayerLayout` centers the equal-column
content group with a maximum width of 1280dp. Its column gap grows linearly from
0dp at 840dp safe width to 48dp at 1280dp and stays capped at 48dp. Artwork grows
to the smaller of the metadata/control group width and remaining height, without
a separate fixed size cap. Backgrounds and
the drag handle retain the full safe-window frame. Compact Wide below 480dp
keeps full-width columns without the added gap.
`AdaptivePlayerTest` covers capped geometry, small/large/ultrawide resize, the
480dp boundary, and Lyrics/Queue in both themes.
`isLargeWidePlayer` additionally requires at least 1280dp safe width and 720dp
safe height. This uses the real safe window before content caps and extra
padding, so resizing changes the policy without device/DeX detection.
On those large Wide windows, `WidePlayerLayout` adds only the shortfall between
each vertical system inset and 32dp, preserving larger insets and the existing
grip/footer spacing. Backgrounds still reach the window edges. Compact Wide,
Phone, Square, and smaller regular Wide windows do not receive this padding.
`AdaptivePlayerContentTest` covers thresholds and zero/small/large inset
shortfalls; `AdaptivePlayerTest` checks the rendered padding across panel
switches and resizing.
Artwork and metadata have a minimum 32dp vertical gap, or 16dp horizontal gap
in the compact side-by-side arrangement.
The left column contains a square artwork sized to remaining height, metadata,
seek, playback buttons, volume, and Lyrics/Output/Queue buttons. Volume
is always visible, along with Output.
Below 480dp safe height, Wide places artwork beside metadata above the controls
and reduces outer spacing to 8dp. The artwork's slot matches its square size,
aligns to the left content inset, and leaves the remaining row width to metadata
after the 16dp gap. Its size is capped by available height and half the row width
after the gap. This preserves artwork height without reducing
control touch targets. Volume remains visible in this compact arrangement;
its height is reserved before sizing artwork. The 400dp minimum safe height
reserves room for this compact arrangement.
The right column always shows Lyrics or Queue. A null shared selection displays
Lyrics only in Wide without changing Phone/Square's Main selection. Tapping an
active panel button does nothing. Queue reordering stays in the right column,
leaving left controls visible; lyrics keep-awake works normally.

Wide supports swipe left for Next and right for Previous in the left column's
artwork/metadata region, using Phone's thresholds, haptics, and metadata drag
feedback. This applies to both the stacked and compact side-by-side arrangements
and remains available with either Lyrics or Queue open. The controls below and
the right panel do not receive track-swipe gestures. Resize, layout changes, and
fullscreen dismissal cancel active swipes; swipe-down still dismisses the player.

Square shows exactly one mode: Main (null selected panel), Lyrics, or Queue.
Only Main uses cropped artwork with a 60% themed dark overlay; Lyrics and Queue
keep the dominant-color backdrop. Main places metadata near the top and groups
seek/quality badge with three playback controls near the bottom, above the fixed
footer. Both groups are capped at 480dp with at least 24dp side insets. Square has
no volume/output or metadata More button. The top drag handle and bottom panel
buttons remain visible in every mode, including queue reordering. Tapping an
active button returns to Main; tapping the other switches directly. Content is
replaced before a 220ms fade-in, without overlapping modes.
Main's artwork fades over the panel backdrop while the themed overlay blends
with it, including when a transition reverses. The living renderer is released
once Main's artwork is fully visible; a dominant-color fallback remains behind
it while its first frame is loading. `FullScreenPlayerArtworkTest` samples the
blend in both themes, in both directions and during an interrupted transition.

Square Main supports swipe left for Next and right for Previous using Phone's
thresholds and haptic feedback. The entire content, including margins and gaps
between controls, is swipeable except the progress slider and button touch
targets (including disabled buttons and the interactive quality badge). Exclusion
is determined at pointer-down and remains in effect until release. Lyrics and
Queue do not support track swipes in Square. Panel/layout changes and dismissal
cancel transient swipes; vertical swipe-down still dismisses the player.


Back and swipe-down dismiss every layout. Layout changes do not dispatch playback
actions. The host's `SaveableStateHolder` retains the rendered Phone/Square/Wide queue/lyrics
viewport and browsing across layout visits and Activity recreation. Selected
panel is shared across layouts. Queue scroll is independent of the current track;
lyrics state is scoped to track and text. Initial queue positioning runs once per
panel opening, not on layout restoration. Pending seek confirmation runs in the
host even when controls are absent. Layout/size changes reset transient gestures
and context menus; queue commits after closing the panel/fullscreen are ignored. Lyrics keep-awake runs only while their
UI is actually present.

`MainActivity` collects Jetpack WindowManager folding features with lifecycle
awareness, passing pixel bounds, orientation, half-open state, separation and
occlusion through the shell. Layout selection uses window size. Hinge-aware pane placement is not implemented. Never divide an OEM-reduced window a second time.

`MainActivity` sets `requestedOrientation` at creation and on configuration
changes using `Configuration.smallestScreenWidthDp`: below 600dp requests portrait;
600dp and above requests user rotation, respecting the system auto-rotate setting.
Rotating a phone does not classify it as a tablet; large foldable screens also
qualify. The manifest uses a literal `user` value because orientation resources
referenced by the manifest cannot vary by screen size. Opening or closing
fullscreen does not change orientation policy. The shell restores fullscreen system bars after Activity
recreation; playback and its service do not depend on layout or orientation. Android/OEM window policy can
override orientation requests, so layouts always use actual constraints.

Host tests: `AdaptivePlayerContentTest`, `PlayerOrientationTest` and existing
player helpers. Compose coverage: `AdaptivePlayerTest`, `FullScreenPlayerTest`,
`WidePlayerSwipeTest` (left-only swipes, independent right-panel interactions,
controls, and gesture cancellation), and fullscreen shell cases in `AppNavigationTest`. UI tests must only be run on
an emulator/device when explicitly authorized; building their APK is host-only.


`PlaybackState.showsMiniPlayer()` determines whether chrome shows the mini
player. The mini player and fullscreen player render the state published by the
service, so neither has local shadow state for transport or queue. Their swipe
handlers read the latest queue availability and transport callbacks after recomposition.
Long-pressing the mini player opens the current track's shared context menu;
it must not trigger the tap-to-open-fullscreen action or a swipe action.
Previous and next remain interactive at queue boundaries: previous rewinds the
current track while preserving play/pause state, and next retains it paused at
the beginning. Buttons and artwork/metadata swipes share this behavior.
Fullscreen seek has an optimistic pending position but must reconcile confirmed state using
`hasConfirmedSeekPosition`. The queue renders active order and scrolls to the
current track only when the panel opens; afterward it preserves the listener's
viewport. A tap dispatches select and drag commits the entire ordered-ID list
through `reorderQueue`, never by editing the snapshot.
Its centered seek-row quality badge uses the current `LibraryTrack` metadata and
appears only for Lossless, Hi-Res, or DSD playback when enabled in Playback
settings; the preference defaults to enabled and persists in DataStore.
Tapping it opens a centered metadata dialog with the quality icon and only the
available sample-rate, bit-depth, and codec values. The dialog is capped at
420dp including its 20dp side margins, so Wide keeps phone-sized content rather
than stretching across the window. `FullScreenPlayerTest` covers this width cap,
the theme variants, details and dismissal.
Playback settings also persists an off-by-default keep-screen-on preference.
The fullscreen player owns the Activity window's `FLAG_KEEP_SCREEN_ON` only while its lyrics panel
is open, playback is playing, and that preference is enabled; pausing playback,
changing panels, closing fullscreen, or disabling the preference releases it
immediately, including when lyrics are absent.
Update the window flag directly rather than `View.keepScreenOn` during
`BoxWithConstraints` subcomposition; tests assert the window flag across
play/pause, panel changes, fullscreen dismissal, and layout changes.

`FullScreenPlayerLyricsPanel.kt` owns the panel, follow state and the
languages menu; `FullScreenPlayerLyricLine.kt` owns row appearance, lines,
karaoke, interlude dots, credit text and `LyricsLineSpring`. Parsing and
timing come from shared `PrepareLyrics`/`LyricsTimeline`, prepared off the main
thread per `Lyric`.

Typography: the main line uses `headlineSmall` (24sp/32sp), or 28sp/38sp in
Wide with at least 480dp safe height, multiplied by 1.6 when
`isLargeWidePlayer`. Background vocals and translations use 0.6x, romanization
0.5x of its line, credit 0.7x and plain text 0.75x at Medium weight and 70%
opacity (larger than the macOS 0.5x for phone legibility).

Rows follow macOS `FullscreenLyricAppearance`: opacity 1/0.25/0.15/0.1 and blur
up to 6dp by distance, both 1 while browsing; a highlighted line-timed row
scales 1.06 from the edge its text aligns to (duet: trailing). `lyricScaleInset` always reserves `width - width / 1.06` on the opposite side, so the scaled row stays inside the panel and never rewraps; the credit row reserves the same inset. Interludes count as a
neighbouring row. Changes animate over 320ms with a (0.4, 0, 0.2, 1) curve and
snap when Android's animation scale is zero.

Follow mode anchors the focus `min(24dp, height/2)` from the top in Square and
`min(40dp, height/2)` in Phone and Wide. The timed list fades to transparent over
the top 16dp in Square or 32dp in Phone and Wide, and the bottom 96dp in all
layouts (offscreen layer, `DstIn` gradient). When the
previous focus is visible, the list jumps and `LyricsLineSpring` animates rows
from their old slots with a 50ms stagger; otherwise it jumps, or animates the
scroll when resuming. Dragging enters browse mode, stops springs and restores
follow 3 s after scrolling stops. Tapping a line seeks to its group and holds
following until playback leaves the previous focus (at most 1 s). A slider
seek always repositions. The clock extrapolates between playback samples and
holds backward corrections under 250ms.

Karaoke uses one text layout per line with complementary sung/unsung clips, so
wrapped words fill continuously; unsung text is 35% inside the row opacity and
brightens while browsing. Lyrics Glow appears below Keep Screen On in Playback
Settings and defaults to on. When enabled, it draws a blurred, clipped copy
that fades 500ms after each word. The languages button sits at the
bottom-right only when the lyric has translations or romanizations. Its menu
matches the track context menu: 272dp `AnchoredPopupMenu` with the fullscreen
haze state, `ContextActionMenu` rows led by an Abc (romanization) or Translate
icon, a full-width divider between the two groups, and a trailing primary check
on the selected option; choosing it again clears it.
In Phone Lyrics, `LyricsControlsAutoHideState` collapses the fullscreen controls
after 5s without pointer input on them (observed, not consumed; a held pointer
pauses the timer). They slide down like a queue reorder, the panel takes the
freed height, and a 48dp glass Keyboard Arrow Up button styled like the
languages button appears at the bottom-right, below it with an 8dp gap when both
exist. Tapping it slides the controls back up and restarts the timer; leaving
Lyrics, Phone layout or the fullscreen player always restores them. Wide and
Square never auto-hide. Tests use
`lyrics_line_<group>`, `lyrics_karaoke`, `lyrics_karaoke_glow`,
`lyrics_credit`, `lyrics_auxiliary_menu`, `lyrics_show_controls` and
`lyrics_invalid`; `LyricsControlsAutoHideTest` covers the idle timer.
`FullScreenPlayerTest` and `AdaptivePlayerTest` cover seeking, karaoke, glow,
interludes, credit, invalid lyrics and typography across resize.

Bottom sheets may use `AirmedyBottomSheetStack`: only its top entry renders;
popping removes that entry while the entry below retains its data. Find Lyrics
uses it for a full-height, prefilled search sheet with leading input icons and
placeholders (not separate labels). Results show provider and format in
configured priority order and retain their scroll position after closing a preview.
A lookup error and a clean miss have distinct
messages. The compact Raw and Preview selector sits below the preview
header, aligned to the trailing edge. Its selected background slides between
the two labels. The controls have no tap ripple and show a focus outline for
keyboard navigation. The sheet opens in a read-only,
monospaced Raw view with source line numbers. Source lines scroll horizontally without wrapping, and the
line-number gutter stays fixed at the left edge. TTML is indented for display
while preserving spaces inside lyric paragraphs. Preview shows the rendered lyric and the available
romanization and translation below each line. Provider credit is pinned beneath both modes
and supports web links. The sheet enables selection after parsing succeeds and
stays open if saving fails.
The read-only duration field sizes to its displayed value or localized placeholder;
the artist field takes the remaining row width. `FindLyricsContentTest` covers
long placeholders and duration values at increased font scale.
Selecting a candidate saves the Android provider cache with its format and
credit. If that track is playing, the shell uses the selection immediately.
Later plays follow the configured Desktop sync or Auto fetch preference.
Provider and format preference changes apply to new lookups and preserve
cached lyrics.

## Tests and safe changes

Tests follow ownership:

| Change | Nearest test location |
| --- | --- |
| Pure navigation/player helper | `androidApp/src/test/.../ui/navigation` |
| ViewModel/state transform | `androidApp/src/test/.../ui/screens` |
| Reusable composable semantics | `androidApp/src/androidTest/.../ui/components` |
| Rendered screen behaviour | `androidApp/src/androidTest/.../ui/screens` |
| Shared business rule | `sharedLogic/src/commonTest` |

Add or update the test in the layer that owns the contract, not only a test
through `App`. Run the narrowest test first; the mobile baseline is
`./gradlew :sharedLogic:testAndroidHostTest` and `./gradlew :androidApp:assembleDebug`
from `mobile/`. Do not run an emulator or device unless explicitly authorized.

When navigation, theme, a screen/component contract, or a UI test pattern
changes, update this file in the same change. Pixel-level animation detail does
not belong here unless it is an accessibility, lifecycle, or data contract.
