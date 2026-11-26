#!/usr/bin/env bash
set -euo pipefail

if [[ $# != 2 || ! "$2" =~ ^(arm64|x86_64)$ ]]; then
    echo "Usage: bash scripts/build-macos.sh derived-data-directory arm64|x86_64" >&2
    exit 1
fi
: "${MACOS_ADHOC_ENTITLEMENTS:?Set the CI ad-hoc entitlements file}"

xcodebuild -project Airmedy.xcodeproj -scheme Airmedy -configuration Release \
    -destination 'generic/platform=macOS' -derivedDataPath "$1" \
    ARCHS="$2" ONLY_ACTIVE_ARCH=NO \
    CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO \
    CODE_SIGN_ENTITLEMENTS="$MACOS_ADHOC_ENTITLEMENTS" \
    AIRMEDY_SPARKLE_PUBLIC_KEY="${AIRMEDY_SPARKLE_PUBLIC_KEY:-}" build
