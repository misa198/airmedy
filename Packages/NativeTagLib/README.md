# NativeTagLib

Pinned upstream TagLib 2.3.2 from https://taglib.org/releases/taglib-2.3.2.tar.gz.
Archive SHA-256: 3ca2d8afaa7f1cf7f6ed10e511ebc368bfacd6dcaa3dbfa690b89e502e8963dc.

Run `./scripts/fetch-taglib.sh` from the repository root before opening Xcode or
building. Requires macOS, Xcode command-line tools and CMake on PATH. The script
downloads and verifies the pinned archive, generates macOS configuration with zlib
enabled, and prepares sources, utfcpp headers and forwarding headers under
`Sources/TagLibCore/`. This directory is generated and ignored by Git; rerunning
the script replaces it only after download, verification and configuration succeed.

Only the package manifest, app C ABI wrapper and attribution are maintained here.
SwiftPM compiles the fetched sources for the selected architecture, with no
Homebrew runtime or external executable. The application imports only our C ABI.

TagLib is dual licensed under LGPL 2.1 / MPL 1.1; see COPYING files and AUTHORS.
The upstream source files retain their notices. utfcpp retains its header notices.

The C ABI also exposes picture replacement for explicit metadata saves. Text
property patching and save use the official TagLib C functions. The Swift writer
works on a temporary sibling and verifies its round-trip before replacement;
unsupported writes fail without changing the original. See
[metadata editing](../../catalog/metadata/README.md#explicit-metadata-editing).
