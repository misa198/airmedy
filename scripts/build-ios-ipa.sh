#!/usr/bin/env bash
# Builds an unsigned Airmedy iOS IPA without an Apple Developer account.
# Install tools such as AltStore, SideStore, Sideloadly, or TrollStore re-sign it on the device.
# Usage: bash scripts/build-ios-ipa.sh <Release|Debug> <output.ipa> [derived-data-dir]
# Requires Xcode, JDK 21 (for the Kotlin sharedLogic framework), and `scripts/fetch-lua.sh mobile`.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PROJECT_DIR="${REPO_ROOT}/mobile/iosApp"

if [[ $# -lt 2 || $# -gt 3 ]]; then
    echo "Usage: bash scripts/build-ios-ipa.sh <Release|Debug> <output.ipa> [derived-data-dir]" >&2
    exit 1
fi

CONFIGURATION="$1"
OUTPUT="$2"
DERIVED_DATA="${3:-${PROJECT_DIR}/build/DerivedData}"

case "$CONFIGURATION" in
    Release|Debug) ;;
    *) echo "Error: configuration must be Release or Debug (got: $CONFIGURATION)" >&2; exit 1 ;;
esac
case "$OUTPUT" in
    *.ipa) ;;
    *) echo "Error: output must end in .ipa (got: $OUTPUT)" >&2; exit 1 ;;
esac

xcodebuild build \
    -project "${PROJECT_DIR}/iosApp.xcodeproj" \
    -scheme Airmedy \
    -configuration "$CONFIGURATION" \
    -sdk iphoneos \
    -destination 'generic/platform=iOS' \
    -derivedDataPath "$DERIVED_DATA" \
    CODE_SIGNING_ALLOWED=NO \
    CODE_SIGNING_REQUIRED=NO \
    CODE_SIGN_IDENTITY="" \
    CODE_SIGN_ENTITLEMENTS="" \
    DEVELOPMENT_TEAM=""

APP="${DERIVED_DATA}/Build/Products/${CONFIGURATION}-iphoneos/Airmedy.app"
test -x "${APP}/Airmedy" || { echo "Error: missing app executable in $APP" >&2; exit 1; }
lipo "${APP}/Airmedy" -verify_arch arm64

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
mkdir -p "${STAGE}/Payload"
ditto "$APP" "${STAGE}/Payload/Airmedy.app"

mkdir -p "$(dirname "$OUTPUT")"
OUTPUT="$(cd "$(dirname "$OUTPUT")" && pwd)/$(basename "$OUTPUT")"
rm -f "$OUTPUT"
(cd "$STAGE" && zip -qry "$OUTPUT" Payload)

echo "Built $OUTPUT"
