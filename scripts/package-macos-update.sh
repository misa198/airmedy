#!/usr/bin/env bash
set -euo pipefail

if [[ $# != 5 || ! "$1" =~ ^macos-v[0-9]+\.[0-9]+\.[0-9]+$ || ! "$2" =~ ^(arm64|x86_64)$ ]]; then
    echo "Usage: bash scripts/package-macos-update.sh macos-vX.Y.Z arm64|x86_64 extracted-build-directory sign-update-tool output-directory" >&2
    exit 1
fi
tag="$1"
arch="$2"
archive="$3"
sign_update="$4"
output="$5"
: "${AIRMEDY_SPARKLE_PUBLIC_KEY:?Set the Sparkle public key used by release builds}"
: "${AIRMEDY_SPARKLE_PRIVATE_KEY:?Set the Sparkle private key for the packaging step}"
# Keep the key out of child process environments. sign_update reads it on stdin.
sparkle_secret="$AIRMEDY_SPARKLE_PRIVATE_KEY"
unset AIRMEDY_SPARKLE_PRIVATE_KEY

mkdir -p "$output"
stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT

app="$archive/Airmedy.app"
plist="$app/Contents/Info.plist"
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist")"
build="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$plist")"
minimum="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$plist")"
public_key="$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$plist")"
if [[ "$tag" != "macos-v$version" || ! "$build" =~ ^[1-9][0-9]*$ || "$public_key" != "$AIRMEDY_SPARKLE_PUBLIC_KEY" ]]; then
    echo "Unexpected version, build number or Sparkle key in Airmedy.app" >&2
    exit 1
fi
if [[ "$minimum" =~ ^[0-9]+\.[0-9]+$ ]]; then
    minimum="$minimum.0"
fi
[[ "$minimum" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
if [[ "$(lipo -archs "$app/Contents/MacOS/Airmedy")" != "$arch" ]]; then
    echo "Expected an Airmedy executable for $arch" >&2
    exit 1
fi
test -x "$app/Contents/Frameworks/Sparkle.framework/Versions/B/Autoupdate"
codesign --verify --deep --strict --all-architectures "$app"

mkdir "$stage/dmg"
ditto "$app" "$stage/dmg/Airmedy.app"
ln -s /Applications "$stage/dmg/Applications"
cp "$archive/Sparkle License.txt" "$stage/dmg/Sparkle License.txt"
dmg="$output/Airmedy-$version-$arch.dmg"
hdiutil create -ov -format UDZO -volname Airmedy -srcfolder "$stage/dmg" "$dmg"

signature="$(printf '%s\n' "$sparkle_secret" | "$sign_update" --ed-key-file - -p "$dmg")"
unset sparkle_secret

node - "$dmg" "$arch" "$version" "$build" "$minimum" "$public_key" "$signature" <<'NODE'
const { createHash, createPublicKey, verify } = require('node:crypto')
const { readFileSync, writeFileSync } = require('node:fs')
const { basename, dirname, join } = require('node:path')
const [dmg, arch, version, build, minimumSystemVersion, publicKey, signature] = process.argv.slice(2)
const bytes = readFileSync(dmg)
const rawPublicKey = Buffer.from(publicKey, 'base64')
if (rawPublicKey.length !== 32 || rawPublicKey.toString('base64') !== publicKey) {
    throw new Error('Invalid Sparkle public key')
}
const key = createPublicKey({
    key: Buffer.concat([Buffer.from('302a300506032b6570032100', 'hex'), rawPublicKey]),
    format: 'der', type: 'spki',
})
if (!verify(null, bytes, key, Buffer.from(signature, 'base64'))) {
    throw new Error('Sparkle signing key does not match the public key in Airmedy.app')
}
const metadata = {
    arch, version, build, minimumSystemVersion, name: basename(dmg), size: bytes.length,
    sha256: createHash('sha256').update(bytes).digest('hex'), signature,
}
writeFileSync(join(dirname(dmg), `sparkle-update-${arch}.json`), JSON.stringify(metadata, null, 2) + '\n')
NODE
