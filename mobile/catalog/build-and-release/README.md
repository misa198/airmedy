# Mobile build and release

Gradle assembles the Android APK, and Xcode builds the iOS app that the packaging script wraps in an IPA. Each platform owns its install identity, version, and release workflow. Both builds consume Kotlin `sharedLogic` and bundle the same lyrics providers. [Mobile architecture](../architecture/README.md)

## Platform status

| Contract | Shared | Android | iOS |
| --- | --- | --- | --- |
| Build inputs | JDK 21, Gradle wrapper, Kotlin logic, Lua sandbox, bundled lyrics providers | Android SDK and NDK, CMake, FFmpeg | Xcode, static `SharedLogic` framework, SFBAudioEngine |
| Distribution | GitHub prereleases with `SHA256SUMS` | Signed `arm64-v8a` APK | Unsigned arm64 IPA for sideloading |
| Update channel | Public [release manifest](../../../releases/latest-release.json) and [shared version check](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/update/CheckForAppUpdate.kt) | `android.tag`, `android-vX.Y.Z`, `prod` flavor | `ios.tag`, `ios-vX.Y.Z`, Release configuration |

## Variants and install identity

| Platform | Variant | Install identity |
| --- | --- | --- |
| Android | `dev` | `me.misa198.airmedy.app.dev` |
| Android | `prod` | `me.misa198.airmedy.app` |
| iOS | Debug, displayed as Airmedy Dev | `me.misa198.airmedy.Airmedy.dev` |
| iOS | Release, displayed as Airmedy | `me.misa198.airmedy.Airmedy` |

On Android, build types compose with the flavors. For example, `assembleDevDebug` uses the dev identity and `assembleProdRelease` uses the prod identity. Both can coexist with the legacy apps `me.misa198.airmedy` and `me.misa198.airmedy.dev`. Installing 2.x beside a paired legacy app starts with separate data and requires pairing again. The Kotlin namespace stays `me.misa198.airmedy`. [Android build configuration](../../androidApp/build.gradle.kts) · [Mobile README](../../README.md)

The iOS identifiers in the table assume the default empty `TEAM_ID`. Debug and Release keep separate app data, pairing identities, and Keychain items. Both register `airmedy://`, so iOS chooses the recipient of a pairing link or Last.fm callback when both are installed. Scanning a pairing QR code inside Airmedy Dev starts pairing in that app. [iOS build configuration](../../iosApp/Configuration/Config.xcconfig) · [iOS URL scheme](../../iosApp/iosApp/Info.plist) · [Mobile README](../../README.md)

## Local builds and native inputs

Install JDK 21 and use the checked-in Gradle wrapper. Both apps compile Lua 5.4.7 through the shared `mobile/NativeLua` bridge and package provider code from the root lyrics plugin bundle. For example, after fetching Lua, Android packages the bundled provider manifests and scripts as assets, while Xcode copies `LyricsPlugins.bundle` into the app. [Wrapper pin](../../gradle/wrapper/gradle-wrapper.properties) · [Lua fetch script](../../../scripts/fetch-lua.sh) · [Provider bundle](../../../plugins/LyricsPlugins.bundle) · [Android build configuration](../../androidApp/build.gradle.kts) · [Xcode project](../../iosApp/iosApp.xcodeproj/project.pbxproj)

### Android

Install Android SDK Platform 37.1, NDK `30.0.16248370`, CMake `3.22.1`, and Python with `fonttools` and `brotli` for font subsetting. The app targets API 37 and supports API 31 or later. Set `sdk.dir` in `mobile/local.properties` before running the FFmpeg script. [Version catalog](../../gradle/libs.versions.toml) · [Local properties example](../../local.properties.example) · [Android CI](../../../.github/workflows/android-ci.yml)

Run from the repository root.

```sh
rtk proxy bash scripts/build-ffmpeg-android.sh arm64-v8a
rtk proxy bash scripts/fetch-lua.sh mobile
rtk proxy ./mobile/gradlew -p mobile :androidApp:assembleDevDebug
```

The FFmpeg script checks the pinned 9.0.2 source archive checksum and generates headers under `androidApp/build/ffmpeg/include` and shared libraries under `androidApp/src/main/jniLibs/arm64-v8a`. Missing artifacts stop CMake configuration. FFmpeg supplies the decoder, demuxer, and parser registry for local playback, with the file protocol and shared libraries enabled. The build excludes programs, encoders, muxers, filters, devices, network protocols, GPL components, and nonfree components. For attribution when distributing the LGPL build, provide the matching source archive, configure command, and any patches. [FFmpeg build script](../../../scripts/build-ffmpeg-android.sh) · [Android CMake configuration](../../androidApp/src/main/cpp/CMakeLists.txt) · [Mobile README](../../README.md)

### iOS

The app deploys to iOS 26.0 or later. CI selects Xcode 27.2 and resolves the Swift package pinned to SFBAudioEngine 0.14.0. The Xcode build phase invokes Gradle to build the static `SharedLogic` framework for an arm64 device or simulator. The iOS setup action installs Azul Zulu JDK 21 to satisfy Gradle's daemon JVM criteria without a separate JDK download by Gradle. Run the commands below from the repository root with Xcode and Azul Zulu JDK 21 available. The IPA script selects the device SDK, disables signing, checks the executable architecture, and packages `Payload/Airmedy.app`. The unsigned IPA requires a sideloading tool to handle installation and signing. [iOS setup action](../../../.github/actions/setup-ios/action.yml) · [Gradle daemon JVM criteria](../../gradle/gradle-daemon-jvm.properties) · [Xcode project](../../iosApp/iosApp.xcodeproj/project.pbxproj) · [KMP targets](../../sharedLogic/build.gradle.kts) · [IPA script](../../../scripts/build-ios-ipa.sh)

```sh
rtk proxy bash scripts/fetch-lua.sh mobile
rtk proxy bash scripts/build-ios-ipa.sh Release dist/Airmedy-ios-unsigned.ipa
```

### Optional Last.fm credentials

Android reads `LASTFM_API_KEY` and `LASTFM_API_SECRET` from the ignored `mobile/local.properties` first and uses the corresponding environment variable when a property is absent. For iOS, copy the example to the ignored `mobile/iosApp/Configuration/LastFmSecrets.plist`, fill in `APIKey` and `APISecret`, and rebuild. Xcode bundles the file when present. On either platform, a build without both values leaves Last.fm Connect disabled. [Android local properties example](../../local.properties.example) · [Android build configuration](../../androidApp/build.gradle.kts) · [iOS plist example](../../iosApp/Configuration/LastFmSecrets.plist.example) · [Mobile README](../../README.md)

## Versions and workflow ownership

Both bump scripts accept a three-part `X.Y.Z` value and increment the platform's build counter by one. Use the scripts for a local bump. For example, from the checked-in Android `2.0.0` (14) and iOS `1.0.0` (1), these commands produce Android `2.0.1` (15) and iOS `1.0.1` (2). [Android version settings](../../androidApp/build.gradle.kts) · [Android bump script](../../../scripts/bump-mobile-version.sh) · [iOS version settings](../../iosApp/Configuration/Config.xcconfig) · [iOS bump script](../../../scripts/bump-ios-version.sh)

```sh
rtk proxy bash scripts/bump-mobile-version.sh 2.0.1
rtk proxy bash scripts/bump-ios-version.sh 1.0.1
```

| Stage | Android | iOS |
| --- | --- | --- |
| CI | Shared host tests, Android update unit tests, and a dev debug APK on `ubuntu-26.04`. [Android CI](../../../.github/workflows/android-ci.yml) | XCTest on an available iPhone simulator and an unsigned Debug device build on `xcode-27`. [iOS CI](../../../.github/workflows/ios-ci.yml) |
| Build | Manual build uploads a dev debug APK, a signed prod release APK, or both as workflow artifacts on `ubuntu-26.04`. [Android Build](../../../.github/workflows/android-build.yml) | Manual build uploads unsigned Debug or Release IPAs, or both, as workflow artifacts on `xcode-27`. [iOS Build](../../../.github/workflows/ios-build.yml) |
| Tag | Runs on `master`, accepts 2.0.0 onward, commits the bump and creates `android-vX.Y.Z`. Published 1.x releases keep `mobile-vX.Y.Z`. [Android Tag](../../../.github/workflows/android-tag.yml) | Runs on `master`, commits the bump and creates `ios-vX.Y.Z`. [iOS Tag](../../../.github/workflows/ios-tag.yml) |
| Release | Builds from the tag on `ubuntu-26.04`, verifies the signed APK, and publishes it as a prerelease. [Android Release](../../../.github/workflows/android-release.yml) | Builds from the tag on `xcode-27`, verifies the unsigned IPA, and publishes it as a prerelease. [iOS Release](../../../.github/workflows/ios-release.yml) |

## From tag to app update

```mermaid
flowchart LR
    A["Android Tag or iOS Tag"] --> B["Version commit and platform tag"]
    B -->|Explicit dispatch| C["Platform Release builds and verifies artifact"]
    C --> D["GitHub prerelease with artifact and SHA256SUMS"]
    D -->|Manual dispatch after upload| E["Bump Landing Download Version"]
    E --> F{"Published release has expected asset?"}
    F -->|Yes| G["Update platform tag in release manifest"]
    F -->|No| H["Fail without updating manifest"]
```

The Tag workflows explicitly dispatch Release because they create tags with `GITHUB_TOKEN`. For example, Android Tag for `2.0.1` dispatches Android Release on `android-v2.0.1`. Release assembles `prodRelease` with the configured keystore and verifies the signature, checks for a non-test APK and bundled arm64 FFmpeg, then publishes `Airmedy-mobile-android-v2.0.1.apk` and `SHA256SUMS`. The iOS equivalent, `ios-v1.0.1`, produces `Airmedy-ios-ios-v1.0.1-unsigned.ipa`. Its checks cover the bundle version against the tag, arm64, the lyrics plugin bundle, and `FLAC.framework`. Both workflows verify their checksum file before upload and call the changelog workflow after publication. [Android Release](../../../.github/workflows/android-release.yml) · [iOS Release](../../../.github/workflows/ios-release.yml) · [Changelog workflow](../../../.github/workflows/changelog.yml)

After upload, run **Bump Landing Download Version** with `mobile` for Android or `ios` for iOS. It reads the version from `master` and requires a published release with an uploaded APK or IPA for that exact tag. For example, while the APK for `android-v2.0.1` is missing, `android.tag` stays at the previously published version. After the APK is uploaded, the workflow can set `android.tag` to `android-v2.0.1` and update the landing download version. Selecting iOS updates `ios.tag` for iOS notices. Installed apps evaluate their own channel at startup. [Publication workflow](../../../.github/workflows/landing-download-version.yml) · [Publication script](../../../scripts/publish-download-versions.cjs) · [Release manifest](../../../releases/latest-release.json) · [App updates](../app-update/README.md)

## Verification

For build or release changes, run the checks for the affected platform or workflow. After preparing the native inputs, the Android host tests and dev debug assembly cover shared rules and APK integration. iOS CI uses the shared Airmedy scheme on an available iPhone simulator. Select an installed arm64 simulator with the destination listing, then replace `<simulator-udid>`. [Android CI](../../../.github/workflows/android-ci.yml) · [iOS CI](../../../.github/workflows/ios-ci.yml)

```sh
rtk proxy ./mobile/gradlew -p mobile :sharedLogic:testAndroidHostTest :androidApp:assembleDevDebug
rtk proxy xcodebuild -project mobile/iosApp/iosApp.xcodeproj -scheme Airmedy -showdestinations
rtk proxy xcodebuild test -project mobile/iosApp/iosApp.xcodeproj -scheme Airmedy -destination 'id=<simulator-udid>'
```

For manifest changes, run `rtk proxy node --test scripts/publish-download-versions.test.cjs`. The suite covers selected channels and rejection of releases with missing artifacts. For packaged releases, verify the published checksum with `shasum -a 256 -c SHA256SUMS` beside the downloaded asset. A device installation checks the Android upgrade under the same signing identity or the iOS sideloading flow. A startup check from an older installed version exercises update discovery after the manifest points to the new asset. [Publication tests](../../../scripts/publish-download-versions.test.cjs) · [Shared update tests](../../sharedLogic/src/commonTest/kotlin/me/misa198/airmedy/update/CheckForAppUpdateTest.kt)
