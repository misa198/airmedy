#!/usr/bin/env bash
# Bumps the iOS marketing version and build number in mobile/iosApp/Configuration/Config.xcconfig.
# Usage: bash scripts/bump-ios-version.sh <new-version>
# Example: bash scripts/bump-ios-version.sh 1.0.1

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
XCCONFIG="${REPO_ROOT}/mobile/iosApp/Configuration/Config.xcconfig"

if [[ $# -ne 1 ]]; then
    echo "Error: expected exactly one argument" >&2
    echo "Usage: bash scripts/bump-ios-version.sh <new-version>" >&2
    exit 1
fi

NEW_VERSION="$1"

if ! [[ "$NEW_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "Error: version must match X.Y.Z format (got: $NEW_VERSION)" >&2
    exit 1
fi

OLD_VERSION=$(sed -nE 's/^MARKETING_VERSION=([0-9]+\.[0-9]+\.[0-9]+)$/\1/p' "$XCCONFIG")
OLD_BUILD=$(sed -nE 's/^CURRENT_PROJECT_VERSION=([0-9]+)$/\1/p' "$XCCONFIG")

if [[ -z "$OLD_VERSION" || -z "$OLD_BUILD" ]]; then
    echo "Error: could not detect iOS version from $XCCONFIG" >&2
    exit 1
fi

NEW_BUILD=$((OLD_BUILD + 1))

echo "Bumping iOS version: $OLD_VERSION ($OLD_BUILD) → $NEW_VERSION ($NEW_BUILD)"

sedi() {
    if [[ "$(uname)" == "Darwin" ]]; then
        sed -i '' "$@"
    else
        sed -i "$@"
    fi
}

sedi -E "s/^MARKETING_VERSION=.*/MARKETING_VERSION=${NEW_VERSION}/" "$XCCONFIG"
sedi -E "s/^CURRENT_PROJECT_VERSION=.*/CURRENT_PROJECT_VERSION=${NEW_BUILD}/" "$XCCONFIG"

echo "  updated mobile/iosApp/Configuration/Config.xcconfig"
echo ""
echo "Done. iOS version bumped to $NEW_VERSION ($NEW_BUILD)"
