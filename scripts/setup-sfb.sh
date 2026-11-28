#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
source_dir="${1:-$repo_root/internal/infra/audio/sfb_libs}"
target_dir="$repo_root/Packages/NativeSFB/vendor"
mkdir -p "$target_dir"
for name in SFBAudioEngine FLAC mpg123 ogg opus vorbis wavpack; do
    test -d "$source_dir/$name.xcframework" || { echo "Missing $name.xcframework" >&2; exit 1; }
    rm -rf "$target_dir/$name.xcframework"
    ditto "$source_dir/$name.xcframework" "$target_dir/$name.xcframework"
done

# The desktop build script produces both framework slices but omits this root manifest.
if test ! -f "$target_dir/SFBAudioEngine.xcframework/Info.plist"; then
    sfb="$target_dir/SFBAudioEngine.xcframework"
    mkdir -p "$sfb/macos-arm64_x86_64"
    ditto "$sfb/macos-arm64/SFBAudioEngine.framework" "$sfb/macos-arm64_x86_64/SFBAudioEngine.framework"
    lipo -create "$sfb/macos-arm64/SFBAudioEngine.framework/SFBAudioEngine" \
        "$sfb/macos-x86_64/SFBAudioEngine.framework/SFBAudioEngine" \
        -output "$sfb/macos-arm64_x86_64/SFBAudioEngine.framework/Versions/A/SFBAudioEngine"
    rm -rf "$sfb/macos-arm64" "$sfb/macos-x86_64"
    cat > "$target_dir/SFBAudioEngine.xcframework/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundlePackageType</key><string>XFWK</string>
<key>XCFrameworkFormatVersion</key><string>1.0</string>
<key>AvailableLibraries</key><array>
<dict><key>LibraryIdentifier</key><string>macos-arm64_x86_64</string><key>LibraryPath</key><string>SFBAudioEngine.framework</string><key>SupportedArchitectures</key><array><string>arm64</string><string>x86_64</string></array><key>SupportedPlatform</key><string>macos</string></dict>
</array></dict></plist>
PLIST
fi
# The prebuilt binary Swift module has no .swiftinterface and only loads in the
# exact compiler/SDK that built it. Swift imports SFBAudioEngine's Objective-C API
# through module.modulemap instead.
rm -rf "$target_dir/SFBAudioEngine.xcframework/macos-arm64_x86_64/SFBAudioEngine.framework/Versions/A/Modules/SFBAudioEngine.swiftmodule"
plutil -lint "$target_dir/SFBAudioEngine.xcframework/Info.plist"

# XCTest can load the build-products copies before the app's signed embedded copies.
for name in SFBAudioEngine FLAC mpg123 ogg opus vorbis wavpack; do
    for framework in "$target_dir/$name.xcframework"/*/"$name.framework"; do
        codesign --force --sign - "$framework"
        codesign --verify --strict --all-architectures "$framework"
    done
done
