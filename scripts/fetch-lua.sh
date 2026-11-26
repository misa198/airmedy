#!/usr/bin/env bash
set -euo pipefail

VERSION="5.4.7"
SHA256="9fbf5e28ef86c69858f6d3d34eccc32e911c1a28b4120ff3e84aaa70cfbf1e30"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEST="${1:-${ROOT}/Packages/NativeLua/Sources/NativeLua/lua}"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

curl --fail --location --retry 3 "https://www.lua.org/ftp/lua-${VERSION}.tar.gz" -o "${WORK}/lua.tar.gz"
echo "${SHA256}  ${WORK}/lua.tar.gz" | shasum -a 256 -c -
tar -xzf "${WORK}/lua.tar.gz" -C "$WORK"
SRC="${WORK}/lua-${VERSION}/src"

# Keep the core and the libraries the plugin sandbox opens (base, table, string, math).
# The standalone interpreter/compiler and io, os, package, debug, coroutine and utf8
# libraries are never compiled into the app.
OUT="${WORK}/lua"
mkdir -p "$OUT"
for file in "${SRC}"/*.c "${SRC}"/*.h; do
    case "$(basename "$file")" in
        lua.c|luac.c|linit.c|liolib.c|loslib.c|loadlib.c|ldblib.c|lcorolib.c|lutf8lib.c) ;;
        *) cp "$file" "$OUT/" ;;
    esac
done

# Fail before replacing an existing checkout if the archive layout changed.
for required in lapi.c lauxlib.h lbaselib.c lmathlib.c lstrlib.c ltablib.c lua.h luaconf.h lualib.h; do
    test -s "${OUT}/${required}"
done
rm -rf "$DEST"
mv "$OUT" "$DEST"
echo "Lua ${VERSION} ready."
