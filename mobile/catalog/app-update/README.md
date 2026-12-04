# App updates

Airmedy checks for a newer published mobile release at startup and shows its version and GitHub release notes once per version. The shared use case decides eligibility. Each platform owns HTTP, notice history, and presentation. [CheckForAppUpdate](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/update/CheckForAppUpdate.kt)

## Platform status

| | Shared | Android | iOS |
| --- | --- | --- | --- |
| Startup gate | The host starts the check | `prod` flavor, using `BuildConfig.VERSION_NAME` | Release build, using `CFBundleShortVersionString` |
| Release channel | Numeric `X.Y.Z` comparison through `ReleaseChannel` | `android.tag`, `android-vX.Y.Z`, uploaded `.apk` | `ios.tag`, `ios-vX.Y.Z`, uploaded `.ipa` |
| Presentation | Version, notes, and release URL | Compose dialog with Markdown and images | SwiftUI sheet with Markdown text |

## Ownership and data flow

| Layer | Owner | Responsibility |
| --- | --- | --- |
| Shared | [CheckForAppUpdate](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/update/CheckForAppUpdate.kt) | Uses `AppReleaseSource` to obtain the tag and release, and `UpdateNoticeStore` to query and record versions. |
| Android | [MainActivity](../../androidApp/src/main/kotlin/me/misa198/airmedy/MainActivity.kt) and [AppUpdateViewModel](../../androidApp/src/main/kotlin/me/misa198/airmedy/update/AppUpdateViewModel.kt) | Start the check and expose pending state to Compose. |
| Android | [GitHubAppReleaseSource](../../androidApp/src/main/kotlin/me/misa198/airmedy/update/GitHubAppReleaseSource.kt) and [UpdateNoticePreferences](../../androidApp/src/main/kotlin/me/misa198/airmedy/update/UpdateNoticePreferences.kt) | Read release metadata and record shown versions in Preferences DataStore. |
| iOS | [iOSApp](../../iosApp/iosApp/iOSApp.swift) and [AppUpdateModel](../../iosApp/iosApp/Update/AppUpdateModel.swift) | Start the check and present pending state from the app-scoped model. |
| iOS | [GitHubAppReleaseSource and UpdateNoticeDefaults](../../iosApp/iosApp/Update/GitHubAppReleaseSource.swift) | Read release metadata and record shown versions in UserDefaults. |

### Startup with a newer release

```mermaid
sequenceDiagram
    participant H as App host
    participant M as Update model
    participant U as CheckForAppUpdate
    participant R as AppReleaseSource
    participant S as UpdateNoticeStore
    H->>M: Start once in an eligible build
    M->>U: check(installedVersion)
    U->>R: Read platform tag
    U->>S: Check history for newer version
    U->>R: Fetch eligible tag's release
    U-->>M: Return update candidate
    M->>U: markShown(update)
    U->>S: Record version if absent
    S-->>U: Return whether version was added
    U-->>M: Return recorded status
    alt Version added
        M-->>H: Expose notice state
    else Version already recorded
        M-->>H: No notice
    end
```

## Shared contract

- The release manifest supplies the candidate for the platform's channel. The use case accepts a matching prefix and three numeric components. For example, Android compares `android-v1.10.0` as newer than installed `1.9.0`, while the iOS channel discards the same tag. Android 1.x clients expect the legacy `mobile-v` prefix. [Release manifest](../../../releases/latest-release.json) · [Shared version tests](../../sharedLogic/src/commonTest/kotlin/me/misa198/airmedy/update/CheckForAppUpdateTest.kt) · [Build and release](../build-and-release/README.md)
- Only a newer, unseen version reaches the GitHub release lookup. The adapters require the exact tag, a publication timestamp, and an uploaded package for the platform. Drafts are ineligible, and published prereleases qualify. For example, a published `ios-v1.0.1` with only `SHA256SUMS` yields no notice. [Android source](../../androidApp/src/main/kotlin/me/misa198/airmedy/update/GitHubAppReleaseSource.kt) · [iOS source](../../iosApp/iosApp/Update/GitHubAppReleaseSource.swift)
- **Later** dismisses the notice. **Update** dismisses it and opens the GitHub release page for the exact tag, where the user can obtain the package. Empty notes have a localized fallback on both platforms. [Android dialog](../../androidApp/src/main/kotlin/me/misa198/airmedy/update/AppUpdateDialog.kt) · [iOS sheet](../../iosApp/iosApp/Update/AppUpdateSheet.swift)

## Android

`MainActivity` starts the check for the `prod` flavor, including `prodDebug`. Its ViewModel retains the check and pending dialog through configuration changes. Compose collects that state with the activity lifecycle. **Later**, Back, and outside taps dismiss the dialog. [MainActivity](../../androidApp/src/main/kotlin/me/misa198/airmedy/MainActivity.kt) · [App](../../androidApp/src/main/kotlin/me/misa198/airmedy/App.kt) · [AppUpdateDialog](../../androidApp/src/main/kotlin/me/misa198/airmedy/update/AppUpdateDialog.kt)

Markwon renders scrollable notes, including tables, task lists, and Markdown or HTML images. Image loads are asynchronous and fit the available width. For example, a relative image path resolves to raw repository content at the release tag, while a relative link opens the tagged file on GitHub. Links and images require HTTP(S) destinations. The notes view releases its image-loading resources when removed. [ReleaseNotesMarkdown](../../androidApp/src/main/kotlin/me/misa198/airmedy/update/ReleaseNotesMarkdown.kt) · [ReleaseNotesUrl](../../androidApp/src/main/kotlin/me/misa198/airmedy/update/ReleaseNotesUrl.kt)

## iOS

The app-scoped model starts the check once in Release. A manifest with no `ios` entry yields no candidate. The sheet supports medium and large detents. Notes support headings, list items, quotes, fenced code, and inline Markdown such as emphasis and links. Image and HTML markup receive no rich rendering. [iOSApp](../../iosApp/iosApp/iOSApp.swift) · [iOS release source](../../iosApp/iosApp/Update/GitHubAppReleaseSource.swift) · [AppUpdateSheet](../../iosApp/iosApp/Update/AppUpdateSheet.swift)

## Persistence and lifecycle

The host records the version before publishing pending UI state. Android stores the version set under `shown_versions` in the `update_notices` DataStore. iOS stores it under `app_update_shown_versions` in UserDefaults. Both stores return whether the version was newly added. For example, dismissing a notice for `2.0.1` leaves that version recorded, so relaunching the same install skips it even if the app is still on `2.0.0`. [Android store](../../androidApp/src/main/kotlin/me/misa198/airmedy/update/UpdateNoticePreferences.kt) · [iOS store](../../iosApp/iosApp/Update/GitHubAppReleaseSource.swift)

The startup check runs asynchronously. A failed lookup logs the error and leaves the app usable. For example, an offline launch before the release is recorded can check again in a new session. A successful history write consumes the notice even if the app closes before presentation. [Android model](../../androidApp/src/main/kotlin/me/misa198/airmedy/update/AppUpdateViewModel.kt) · [iOS model](../../iosApp/iosApp/Update/AppUpdateModel.swift)

## Publishing

The apps read the repository's public manifest directly. After the matching package is published, **Bump Landing Download Version** advances the platform's pointer. For example, uploading an APK alone leaves clients checking the previous Android tag until the pointer advances. [Release manifest](../../../releases/latest-release.json) · [Build and release](../build-and-release/README.md)

## Verification

Run the relevant focused checks from the repository root after the platform setup in [Build and release](../build-and-release/README.md). Replace the simulator placeholder with an installed destination.

```sh
rtk proxy ./mobile/gradlew -p mobile :sharedLogic:testAndroidHostTest --tests '*CheckForAppUpdateTest'
rtk proxy ./mobile/gradlew -p mobile :androidApp:testDevDebugUnitTest --tests 'me.misa198.airmedy.update.*'
rtk proxy xcodebuild test -project mobile/iosApp/iosApp.xcodeproj -scheme Airmedy \
  -destination 'id=<simulator-udid>' -only-testing:iosAppTests/AppUpdateTests
```

The shared suite covers version ordering, channel isolation, and failure and cancellation before recording. Android host tests cover the [release adapter](../../androidApp/src/test/kotlin/me/misa198/airmedy/update/GitHubAppReleaseSourceTest.kt), [history](../../androidApp/src/test/kotlin/me/misa198/airmedy/update/UpdateNoticePreferencesTest.kt), [ViewModel](../../androidApp/src/test/kotlin/me/misa198/airmedy/update/AppUpdateViewModelTest.kt), and [URL handling](../../androidApp/src/test/kotlin/me/misa198/airmedy/update/ReleaseNotesUrlTest.kt). [AppUpdateTests](../../iosApp/iosAppTests/AppUpdateTests.swift) exercises the Swift adapter with stubbed HTTP, history with temporary defaults, and release-note parsing.

The Android instrumentation suites cover [dialog actions and scrolling](../../androidApp/src/androidTest/kotlin/me/misa198/airmedy/update/AppUpdateDialogTest.kt) and [Markdown links, images, and theme changes](../../androidApp/src/androidTest/kotlin/me/misa198/airmedy/update/ReleaseNotesMarkdownTest.kt). With device testing authorized, an older eligible install and a newer published tag exercise live discovery. Select **Later** and relaunch to check history. With fresh test app data, select **Update** to check the external release URL.
