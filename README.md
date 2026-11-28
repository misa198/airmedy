<div align="center">

<img src="docs/airmedy.webp" alt="Airmedy" width="96" height="96" />

# Airmedy

**All in one offline music player.**

[![License](https://img.shields.io/badge/license-GPL--3.0-0d1117?style=flat-square)](LICENSE)
[![Swift](https://img.shields.io/badge/Swift-macOS-F05138?style=flat-square&logo=swift&logoColor=white)](https://swift.org/)
[![KMP](https://img.shields.io/badge/Kotlin-Multiplatform-%237f52ff?logo=kotlin&logoColor=white)](https://kotlinlang.org/)
[![Last.fm](https://img.shields.io/badge/last.fm-da0b0b?style=flat-square&logo=last.fm&logoColor=white)](https://last.fm/)

[![Mobile CI](https://github.com/misa198/airmedy/actions/workflows/mobile-ci.yml/badge.svg)](https://github.com/misa198/airmedy/actions/workflows/mobile-ci.yml)

[![macOS](https://shields.io/badge/macOS--9cf?logo=Apple&style=social)](https://airmedy.pages.dev/)
[![Android](https://custom-icon-badges.demolab.com/badge/Android-A4C639?logo=android&logoColor=white)](https://airmedy.pages.dev/)

[![Website](https://custom-icon-badges.demolab.com/badge/Website-0078D6?logo=website&logoColor=white)](https://airmedy.pages.dev/)
[![Downloads](https://img.shields.io/github/downloads/misa198/airmedy/total?label=Downloads&style=flat-square&color=ba68c8)](https://airmedy.pages.dev/download/)

</div>

---

## Desktop (Airmedy Native)

Native macOS SwiftUI port of Airmedy Desktop, preserving its DDD vocabulary and Clean Architecture / Ports & Adapters boundaries.

**Status:** Native placeholder layout with a resizable sidebar, fixed player footer, and mutually exclusive right drawers. Light, Dark, and Black themes, automatic system appearance, and a configurable primary color are available through Settings (`⌘,` or the sidebar Appearance link). Appearance preferences persist across launches and are shared by all windows. SQLite storage bootstrap and transactional schema migrations are implemented using the macOS SDK, with isolated native storage and startup failure/retry UI. Library folder selection, TagLib metadata extraction, transactional import, incremental reconciliation, scheduled rescan and delimiter settings are implemented. Settings shows imported track counts and sync progress. Playback, browsing pages, search and full desktop feature parity remain unported.

### Building Desktop from Source

On macOS with Xcode command-line tools and CMake installed, prepare the local Swift packages from the repository root before opening Xcode.

```sh
./scripts/fetch-taglib.sh
./scripts/fetch-lua.sh
bash scripts/build-analysis-deps.sh
bash scripts/setup-sfb.sh /path/to/airmedy/internal/infra/audio/sfb_libs
xcodebuild -resolvePackageDependencies -project Airmedy.xcodeproj -scheme Airmedy
```

Use the desktop checkout's macOS framework directory for the SFB setup command. See the [SFBAudioEngine package setup](Packages/NativeSFB/README.md) for the required framework builds. Generated dependencies are ignored by Git.

Open `Airmedy.xcodeproj` and select the `Airmedy` scheme. If Xcode was already open and still reports `Missing package product` after the resolve command succeeds, close and reopen the project. A missing SFB binary can cause Xcode to report all four local products as missing. Check the deployment target and installed SDK before building. See the [verification commands](.agents/skills/airmedy-verify/references/VERIFICATION.md).

- [Agent instructions](AGENTS.md)
- [macOS app architecture](catalog/architecture/README.md)
- [SwiftUI, concurrency, and macOS integration](.agents/skills/airmedy-port-feature/references/SWIFTUI_MACOS.md)
- [Migration sequence, source map, and data safety](.agents/skills/airmedy-port-feature/references/MIGRATION.md)
- [Testing and verification](.agents/skills/airmedy-verify/references/VERIFICATION.md)

The proposed layer folders in the guides are created as features are implemented. Native app data must remain isolated from desktop data until a tested import/migration flow exists.

- See the [database contract](catalog/database/README.md) for the storage location, migration rules, and recovery behavior.
- See the [Library contract](catalog/library/README.md) and [metadata contract](catalog/metadata/README.md) for behavior, native dependencies, verification and remaining gaps.

#### Optional macOS configuration

For Last.fm, copy [Airmedy/Resources/LastFmSecrets.plist.example](Airmedy/Resources/LastFmSecrets.plist.example) to `Airmedy/Resources/LastFmSecrets.plist` and fill in `APIKey` and `APISecret`. Rebuild, then open **Settings → Integrations → Scrobbling** and select **Connect**. The local plist is git-ignored and bundled as an app resource. See the [Last.fm catalog](catalog/lastfm/README.md) for session and submission behavior.

For Sparkle update checks, copy [.env.example](.env.example) to `.env` and fill in `AIRMEDY_SPARKLE_PUBLIC_KEY`. The local `.env` is git-ignored. From the repository root, load it in your shell and pass the key as an Xcode build setting.

```sh
. ./.env
xcodebuild -project Airmedy.xcodeproj -scheme Airmedy \
  AIRMEDY_SPARKLE_PUBLIC_KEY="$AIRMEDY_SPARKLE_PUBLIC_KEY" build
```

---

## Mobile

Airmedy Mobile is an Android-first companion app, built with native Jetpack Compose for Android 12 and newer. It is independently usable and pairs with Airmedy Desktop when you want your library on the go.

- **Pair and sync your library** — scan a QR code to securely sync tracks, artwork, playlists, favorites, and listening history from a paired desktop.
- **Offline playback** — play synced local music through the native FFmpeg + AAudio player, with a persistent mini player, playback queue, seek controls, shuffle, and repeat.
- **Immersive player & lyrics** — open a full-screen player for artwork and controls, then follow synced bilingual lyrics or tap a line to seek directly to it.
- **Browse your collection** — explore tracks, albums, artists, genres, composers, playlists, and listening insights in a native mobile UI.
- **Your listening, kept in sync** — scrobbles to Last.fm directly from the app and reconciles listening activity and playlist changes with your desktop.

### Mobile Tech Stack

| Layer         | Technology                               |
| ------------- | ---------------------------------------- |
| Platform      | Kotlin Multiplatform, Android 12+        |
| UI            | Jetpack Compose                          |
| Local storage | Room + DataStore                         |
| Audio         | FFmpeg + AAudio                          |
| Shared logic  | `sharedLogic` (models, use cases, ports) |

### Mobile Architecture

```
mobile/                      # Android-first Kotlin Multiplatform app
├── androidApp/              # Compose UI, ViewModels, Android adapters
└── sharedLogic/             # Platform-neutral models, use cases, and ports
```

### Building Mobile (Android)

#### Prerequisites

| Tool        | Version                             |
| ----------- | ----------------------------------- |
| JDK         | 11                                  |
| Android SDK | Platform 36                         |
| Android NDK | 30.0.15729638 (mobile audio builds) |

#### Build & Verify

Build the Android FFmpeg libraries once, then assemble either installable variant:

```bash
bash scripts/build-ffmpeg-android.sh arm64-v8a
./mobile/gradlew :androidApp:assembleDevDebug
./mobile/gradlew :androidApp:assembleProdDebug
```

Run shared-logic tests:

```bash
./mobile/gradlew :sharedLogic:testAndroidHostTest
```

`dev` and `prod` use separate application IDs, so both can be installed on one device. Android requires API 31 (Android 12) or newer.

---

## Contributing

1. Fork the repo and create a feature branch
2. Follow [Conventional Commits](https://www.conventionalcommits.org/)
3. All new features and bug fixes require accompanying tests
4. Open a pull request against `master`

---

## License

GPL-3.0 © [misa198](https://github.com/misa198). Third-party licenses in [NOTICES](NOTICES).
