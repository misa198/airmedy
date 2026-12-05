<div align="center">

<img src="docs/airmedy-v2.webp" alt="Airmedy app icon" width="96" height="96" />

# Airmedy

**A native macOS music player and library manager for your offline collection.**

[![License](https://img.shields.io/badge/license-GPL--3.0-0d1117?style=flat-square)](LICENSE)
[![Swift](https://img.shields.io/badge/Swift-macOS-F05138?style=flat-square&logo=swift&logoColor=white)](https://swift.org/)
[![KMP](https://img.shields.io/badge/Kotlin-Multiplatform-%237f52ff?logo=kotlin&logoColor=white)](https://kotlinlang.org/)
[![Last.fm](https://img.shields.io/badge/last.fm-da0b0b?style=flat-square&logo=last.fm&logoColor=white)](https://last.fm/)

[![macOS CI](https://github.com/misa198/airmedy/actions/workflows/macos-ci.yml/badge.svg)](https://github.com/misa198/airmedy/actions/workflows/macos-ci.yml)
[![Android CI](https://github.com/misa198/airmedy/actions/workflows/android-ci.yml/badge.svg)](https://github.com/misa198/airmedy/actions/workflows/android-ci.yml)
[![iOS CI](https://github.com/misa198/airmedy/actions/workflows/ios-ci.yml/badge.svg)](https://github.com/misa198/airmedy/actions/workflows/ios-ci.yml)

[![macOS](https://shields.io/badge/macOS--9cf?logo=Apple&style=social)](https://airmedy.pages.dev/)
[![Android](https://custom-icon-badges.demolab.com/badge/Android-A4C639?logo=android&logoColor=white)](https://airmedy.pages.dev/)
[![iOS](https://custom-icon-badges.demolab.com/badge/iOS-007AFF?logo=apple&logoColor=white)](https://airmedy.pages.dev/)

[![Website](https://custom-icon-badges.demolab.com/badge/Website-0078D6?logo=website&logoColor=white)](https://airmedy.pages.dev/)
[![Downloads](https://img.shields.io/github/downloads/misa198/airmedy/total?label=Downloads&style=flat-square&color=ba68c8)](https://airmedy.pages.dev/download/)

</div>

<p align="center">
  <img src="docs/v2-hero-3.webp" alt="Airmedy v2 preview" width="840" />
</p>

## Overview

**Airmedy** is built in Swift with SwiftUI and AppKit. Listen in the mini player or full screen, and control playback from the macOS menu bar. The Android and iOS companion apps let you take your library with you.

## Get started

Airmedy runs on **macOS 26 or later**. Open **Settings → Library → Add Folder** and choose where you keep your music. Airmedy indexes the files in place so you can browse, search, and play them offline.

The companion apps require **Android 12 or later** or **iOS 26.1 or later**. See the [download page](https://airmedy.pages.dev/download/) for current releases. **iOS requires sideloading.** Airmedy for iOS is not distributed through the App Store. Install the unsigned IPA yourself with a tool such as AltStore or SideStore.

To sync, connect your Mac and mobile device to the same local network. On your Mac, open **Settings → Mobile** to find the pairing QR code. In Airmedy on Android or iOS, open **Settings → Sync** and scan the code. Choose your whole library or selected playlists on your Mac and start the sync. Synced music is available offline on your mobile device.

**For Android, pairing and sync require Airmedy v2.x on both devices. Data migration from v1 is unavailable.**

<details>
<summary><strong>Screenshots</strong></summary>

<p align="center">
  <img src="docs/screenshots/v2-tracks.webp" alt="Airmedy track library on macOS" width="840" /><br />
  <sub>Track library</sub>
</p>

<p align="center">
  <img src="docs/screenshots/v2-fullscreen-player.webp" alt="Airmedy fullscreen player with synced lyrics on macOS" width="840" /><br />
  <sub>Fullscreen player with synced lyrics</sub><br />
  <a href="https://airmedy.pages.dev/#features">See more on the Airmedy website</a>
</p>



</details>

## Features

- **Library and search** — Browse tracks, albums, artists, genres, and composers. Search your collection, rescan music folders on a schedule, and edit tags or artwork.
- **Playlists and Favorites** — Arrange tracks in manual playlists, save favorites, and build smart playlists that update as tracks match your rules.
- **Playback** — Manage your queue with shuffle and repeat. Listen with gapless transitions on compatible tracks or set up crossfade. Switch between the main window, mini player, fullscreen player, and menu bar controls.
- **Sound controls** — Adjust the 10-band equalizer, preamp, and stereo width. Enable Library Analysis to use loudness normalization and start a Mood Radio queue from a track.
- **Lyrics** — Read embedded lyrics and local sidecars, or look up lyrics through providers. Follow timed lines, jump to a lyric by clicking it, and show translations or romanizations when available.
- **Listening insights** — See how much you listen and which tracks and artists you play most. Connect Last.fm to scrobble your listening.
- **Android and iOS companions** — Browse your synced collection and play downloaded tracks with a queue, fullscreen player, and timed lyrics. Sync playlist changes, favorites, and listening history with your Mac.

### Audio files on macOS

| Format            | File extensions |
| ----------------- | --------------- |
| MP3               | `.mp3`          |
| FLAC              | `.flac`         |
| AAC / ALAC in M4A | `.m4a`          |
| WAV               | `.wav`          |
| Ogg Vorbis        | `.ogg`          |
| Opus              | `.opus`         |
| AIFF              | `.aif`, `.aiff` |
| Monkey's Audio    | `.ape`          |
| WavPack           | `.wv`           |
| DSD               | `.dsf`, `.dff`  |

### Supported lyrics formats

| Format                     | Sidecar extension |
| -------------------------- | ----------------- |
| TTML (W3C and Apple Music) | `.ttml`           |
| Lyricify Quick Export      | `.lqe`            |
| Lyricify Syllable          | `.lys`            |
| NetEase YRC                | `.yrc`            |
| QQ QRC (plain-text format) | `.qrc`            |
| SPL                        | `.spl`            |
| LRC and Enhanced LRC       | `.lrc`            |
| Lyricify Lines             | `.lyl`            |
| Plain text                 | `.txt`            |

### macOS keyboard shortcuts

| Shortcut      | Action                 |
| ------------- | ---------------------- |
| Space         | Play or pause          |
| ⌘ → / ⌘ ←     | Next or previous track |
| ⌘ ⌥ → / ⌘ ⌥ ← | Fast-forward or rewind |
| ⌘ ↑ / ⌘ ↓     | Raise or lower volume  |
| ⌘ ⌥ ↓         | Toggle mute            |
| ⌘ S           | Toggle shuffle         |
| ⌘ R           | Cycle repeat mode      |
| ⌘ ,           | Open Settings          |

## Plugins

Airmedy includes two lyrics providers, **LRCLIB** and **lrc.red**, on macOS, Android, and iOS. They supply lyrics during playback and results in **Find Lyrics**. On macOS, the built-in **Wikimedia** provider supplies images from Wikimedia Commons for automatic lookup and the artwork editor.

On macOS, open **Settings → Integrations**, select **Lyrics** or **Artist Artwork**, and choose **Install ZIP** to add more sources with Lua plugins.

To build your own plugin, start with the [plugin development guide](docs/plugins/plugin.md) for the Lua API, ZIP packaging, and debugging. Follow the [lyrics provider tutorial](docs/plugins/lyrics-provider.md) or the [artist artwork provider tutorial](docs/plugins/artist-artwork-provider.md) for a complete example.

## Build from source

### macOS

| Tool or library              | Version           | Used for                                       |
| ---------------------------- | ----------------- | ---------------------------------------------- |
| Xcode and command-line tools | 27.2 in CI        | Building the Swift app with SwiftUI and AppKit |
| CMake                        | Provided by CI    | Preparing TagLib                               |
| Python                       | 3                 | Building the audio analysis dependencies       |
| NASM                         | 3.02 in CI        | FFmpeg x86_64 assembly optimizations           |
| SQLite                       | Provided by macOS | Local library storage                          |
| TagLib                       | 2.3.2             | Reading and writing audio metadata             |
| Lua                          | 5.4.7             | Running provider plugins                       |
| SFBAudioEngine               | 0.14.0            | Native audio playback                          |
| FFmpeg                       | 9.0.2             | Audio analysis                                 |
| aubio                        | 0.4.9             | Audio analysis                                 |
| FFTW                         | 3.3.11            | Audio analysis                                 |
| Sparkle                      | 2.10.1            | App updates                                    |

Prepare the native dependencies from the repository root before opening Xcode.

```sh
bash scripts/fetch-taglib.sh
bash scripts/fetch-lua.sh macos
bash scripts/build-analysis-deps.sh
bash scripts/setup-sfb.sh
xcodebuild -resolvePackageDependencies -project Airmedy.xcodeproj -scheme Airmedy
```

The `sfb_libs` directory contains the SFBAudioEngine and codec XCFrameworks for Apple silicon and Intel. See the [SFBAudioEngine setup](Packages/NativeSFB/README.md) and the [macOS CI setup](.github/actions/setup-macos/action.yml) for dependency details.

Open `Airmedy.xcodeproj`, select the shared **Airmedy** scheme, and run the app. For command-line builds and tests, see the [verification guide](.agents/skills/airmedy-verify/references/VERIFICATION.md).

#### Optional integrations

For Last.fm, copy [LastFmSecrets.plist.example](Airmedy/Resources/LastFmSecrets.plist.example) to `Airmedy/Resources/LastFmSecrets.plist` and fill in `APIKey` and `APISecret`. Rebuild, then select **Connect** under **Settings → Integrations → Scrobbling**.

For Sparkle updates in a distribution build, copy [.env.example](.env.example) to `.env`, set `AIRMEDY_SPARKLE_PUBLIC_KEY`, then pass it to Xcode.

```sh
. ./.env
xcodebuild -project Airmedy.xcodeproj -scheme Airmedy \
  AIRMEDY_SPARKLE_PUBLIC_KEY="$AIRMEDY_SPARKLE_PUBLIC_KEY" build
```

### Android

| Tool or library         | Version       | Used for                                   |
| ----------------------- | ------------- | ------------------------------------------ |
| JDK                     | 21            | Running the Android build                  |
| Android SDK Platform    | 37.1          | Compiling the app                          |
| Android SDK Build Tools | 36.0.0 in CI  | Packaging the app                          |
| Android NDK             | 30.0.16248370 | Compiling native audio and plugin code     |
| CMake                   | 3.22.1        | Building native components                 |
| Gradle Wrapper          | 9.7.0         | Running build and test tasks               |
| Android Gradle Plugin   | 9.3.1         | Android build configuration                |
| Kotlin Multiplatform    | 2.4.21        | App code and shared logic                  |
| Compose Multiplatform   | 1.13.0        | Android UI                                 |
| Room                    | 2.8.5         | Local library storage                      |
| FFmpeg                  | 9.0.2         | Audio decoding for playback through AAudio |
| Lua                     | 5.4.7         | Running lyrics plugins                     |

On a Mac, open `mobile/` in Android Studio or set `sdk.dir` in `mobile/local.properties` before running the commands below from the repository root.

```sh
bash scripts/build-ffmpeg-android.sh arm64-v8a
./mobile/gradlew -p mobile :androidApp:assembleDevDebug
./mobile/gradlew -p mobile :androidApp:assembleProdDebug
./mobile/gradlew -p mobile :sharedLogic:testAndroidHostTest
```

The `dev` and `prod` variants have separate application IDs and can be installed side by side on an ARM64 device. See the [Android developer guide](mobile/README.md) for more configuration and test commands.

### iOS

| Tool or library              | Version      | Used for                         |
| ---------------------------- | ------------ | -------------------------------- |
| Xcode and command-line tools | 27.2 in CI   | Building the iOS app with SwiftUI |
| JDK                          | 21           | Running Gradle from Xcode        |
| Gradle Wrapper               | 9.7.0        | Building the shared framework    |
| Kotlin Multiplatform         | 2.4.21       | Shared app logic                 |
| Lua                          | 5.4.7        | Running lyrics plugins           |
| SFBAudioEngine               | 0.14.0       | Native audio playback            |

On an Apple silicon Mac, make JDK 21 available to Xcode, then prepare the dependencies from the repository root.

```sh
bash scripts/fetch-lua.sh mobile
xcodebuild -resolvePackageDependencies -project mobile/iosApp/iosApp.xcodeproj -scheme Airmedy
```

Open `mobile/iosApp/iosApp.xcodeproj`, select the shared **Airmedy** scheme, and run the app on an iPhone simulator with iOS 26.1 or later.

To build an unsigned IPA for a physical device, run this from the repository root.

```sh
bash scripts/build-ios-ipa.sh Release dist/Airmedy-ios-unsigned.ipa
```

Sideload the resulting IPA with AltStore or SideStore. See the [iOS build guide](mobile/README.md#ios-versioning-and-builds) for build variants and versioning.

## Sponsor

<a href="https://paypal.me/thanhvc198">
  <img src="docs/paypal-donate-button.png" alt="Donate to Airmedy with PayPal" width="160" />
</a>

## License

GPL-3.0 © [misa198](https://github.com/misa198). See [LICENSE](LICENSE) and [third-party notices](NOTICES).
