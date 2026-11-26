#!/usr/bin/env bash
set -euo pipefail

VERSION="2.3.2"
SHA256="3ca2d8afaa7f1cf7f6ed10e511ebc368bfacd6dcaa3dbfa690b89e502e8963dc"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEST="${ROOT}/Packages/NativeTagLib/Sources/TagLibCore"

command -v cmake >/dev/null || { echo "Install CMake before fetching TagLib." >&2; exit 1; }
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

curl --fail --location --retry 3 "https://taglib.org/releases/taglib-${VERSION}.tar.gz" -o "${WORK}/taglib.tar.gz"
echo "${SHA256}  ${WORK}/taglib.tar.gz" | shasum -a 256 -c -
tar -xzf "${WORK}/taglib.tar.gz" -C "$WORK"
SRC="${WORK}/taglib-${VERSION}"
cmake -S "$SRC" -B "${WORK}/config" \
    -DBUILD_SHARED_LIBS=OFF -DBUILD_TESTING=OFF -DBUILD_EXAMPLES=OFF \
    -DBUILD_BINDINGS=ON -DWITH_ZLIB=ON

CORE="${WORK}/TagLibCore"
mkdir -p "${CORE}/include" "${CORE}/bindings"
# Keep only compilation inputs; upstream's CMake files are not SwiftPM resources.
while IFS= read -r file; do
    relative="${file#"${SRC}/"}"
    mkdir -p "${CORE}/$(dirname "$relative")"
    cp "$file" "${CORE}/${relative}"
done < <(find "${SRC}/taglib" -type f \( -name '*.cpp' -o -name '*.h' -o -name '*.tcc' \))
cp "${SRC}/bindings/c/"tag_c.{h,cpp} "${CORE}/bindings/"
mkdir -p "${CORE}/utfcpp"
cp -R "${SRC}/3rdparty/utfcpp/source" "${CORE}/utfcpp/"
sed '/^#define TESTS_DIR /d' "${WORK}/config/config.h" > "${CORE}/config.h"
cp "${WORK}/config/taglib_config.h" "${CORE}/"

while IFS= read -r header; do
    relative="${header#"${CORE}/"}"
    printf '#include "../%s"\n' "$relative" > "${CORE}/include/$(basename "$header")"
done < <(find "${CORE}/taglib" "${CORE}/bindings" -name '*.h' -type f)
printf '#include "../taglib_config.h"\n' > "${CORE}/include/taglib_config.h"
cat > "${CORE}/include/module.modulemap" <<'EOF'
module TagLibCore {
    header "tag_c.h"
    export *
}
EOF

# Fail before replacing an existing checkout if configuration is incomplete.
test -s "${CORE}/taglib/tag.cpp"
test -s "${CORE}/taglib/taglib_export.h"
test -s "${CORE}/utfcpp/source/utf8.h"
grep -Eq '^#define +HAVE_ZLIB +1' "${CORE}/config.h"
rm -rf "$DEST"
mv "$CORE" "$DEST"
echo "TagLib ${VERSION} ready. SwiftPM will compile it when building the app."
