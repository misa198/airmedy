# iOS update notices

Release builds of the iOS app check for a newer iOS release once per app
session. A newer, not yet announced version opens a sheet with its version and
GitHub release notes. **Update** opens the release page in the browser and
**Later** closes the sheet. Local Debug builds do not check, like Android's
`dev` flavor.

## Ownership

| Concern | Owner |
| --- | --- |
| Tag channel, version comparison, eligibility | Shared [`CheckForAppUpdate`](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/update/CheckForAppUpdate.kt) with `ReleaseChannel.Ios` |
| Manifest and GitHub release HTTP | [`GitHubAppReleaseSource`](../../iosApp/iosApp/Update/GitHubAppReleaseSource.swift) (`AppReleaseSource`) |
| Shown-version history | `UpdateNoticeDefaults` (`UpdateNoticeStore`, `UserDefaults` key `app_update_shown_versions`) |
| Session check and pending notice | [`AppUpdateModel`](../../iosApp/iosApp/Update/AppUpdateModel.swift), app-scoped in `AppDependencies` |
| Presentation | [`AppUpdateSheet`](../../iosApp/iosApp/Update/AppUpdateSheet.swift), presented by [`iOSApp`](../../iosApp/iosApp/iOSApp.swift) |

## Rules

- The source reads `ios.tag` from
  [`releases/latest-release.json`](../../../releases/latest-release.json). A
  manifest without `ios` yields an empty tag, which is never newer.
- The shared use case accepts only `ios-vX.Y.Z` tags and announces a version
  only when it is greater than `CFBundleShortVersionString` and not already
  shown.
- The GitHub release for the tag must match it, be published, not be a
  draft, and have an uploaded `.ipa` asset. iOS releases are prereleases; that
  does not block the notice.
- The version is recorded as shown before the sheet appears. Dismissing does
  not erase the record. A failed check is logged under the `update` category,
  records nothing, and is retried next session.
- Release notes render headings, bullet and numbered items, quotes, fenced
  code and paragraphs with inline Markdown (emphasis, code and links). Images
  and HTML are not rendered.

## Publishing

After iOS Release publishes the IPA, run **Bump Landing Download Version** with
`ios` selected. The [publish script](../../../scripts/publish-download-versions.cjs)
reads `MARKETING_VERSION` from `iosApp/Configuration/Config.xcconfig`, checks the
`ios-vX.Y.Z` release and its IPA, and commits `ios.tag` to the manifest.
Android builds ignore `ios`, and iOS builds ignore `android`.

## Verification

```bash
./gradlew :sharedLogic:testAndroidHostTest --tests '*CheckForAppUpdateTest*'
node --test ../scripts/publish-download-versions.test.cjs
cd iosApp
xcodebuild test -project iosApp.xcodeproj -scheme Airmedy \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -only-testing:iosAppTests/AppUpdateTests
```

`AppUpdateTests` stubs HTTP and uses a temporary `UserDefaults` suite. It
covers manifest and release parsing, unpublished releases, at-most-once
history, the session check, failures, and release-note blocks.
