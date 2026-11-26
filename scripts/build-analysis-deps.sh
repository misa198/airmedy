#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PACKAGE="${ROOT}/Packages/NativeAnalysis"
BUILD="${PACKAGE}/.build"

for tool in clang curl lipo make nm python3 shasum; do
    command -v "$tool" >/dev/null || { echo "Missing build tool: $tool" >&2; exit 1; }
done

if [[ "${1:-}" == "--rebuild" ]]; then
    rm -rf "$BUILD"
elif [[ $# -ne 0 ]]; then
    echo "Usage: $0 [--rebuild]" >&2
    exit 1
fi

ready() {
    local group="$1"
    shift
    local arch name
    for arch in arm64 amd64; do
        for name in "$@"; do
            test -s "${BUILD}/${group}/darwin/${arch}/lib${name}.a" || return 1
        done
    done
}

if ! ready fftw3 fftw3f || [[ ! -s "${BUILD}/fftw3/include/fftw3.h" ]]; then
    bash "${ROOT}/scripts/build-fftw3-darwin.sh" all
fi
if ! ready aubio aubio || [[ ! -s "${BUILD}/aubio/include/aubio/aubio.h" ]]; then
    bash "${ROOT}/scripts/build-aubio-darwin.sh" all
fi
if ! ready ffmpeg avfilter avformat avcodec swresample avutil || [[ ! -s "${BUILD}/ffmpeg/include/libavfilter/avfilter.h" ]]; then
    bash "${ROOT}/scripts/build-ffmpeg-darwin.sh" all
fi

STAGE="$(mktemp -d "${BUILD}/stage.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
mkdir -p "${STAGE}/include" "${STAGE}/lib"
cp -R "${BUILD}/ffmpeg/include/." "${STAGE}/include/"
cp -R "${BUILD}/aubio/include/." "${STAGE}/include/"

for entry in \
    ffmpeg:avfilter ffmpeg:avformat ffmpeg:avcodec ffmpeg:swresample ffmpeg:avutil \
    aubio:aubio fftw3:fftw3f; do
    group="${entry%%:*}"
    name="${entry#*:}"
    arm="${BUILD}/${group}/darwin/arm64/lib${name}.a"
    intel="${BUILD}/${group}/darwin/amd64/lib${name}.a"
    test -s "$arm" && test -s "$intel" || { echo "Missing ${name} archive" >&2; exit 1; }
    lipo -create "$arm" "$intel" -output "${STAGE}/lib/lib${name}.a"
    lipo -verify_arch arm64 "${STAGE}/lib/lib${name}.a"
    lipo -verify_arch x86_64 "${STAGE}/lib/lib${name}.a"
done

rm -rf "${PACKAGE}/Sources/NativeAnalysis/vendor/include" "${PACKAGE}/vendor/lib"
mkdir -p "${PACKAGE}/Sources/NativeAnalysis/vendor" "${PACKAGE}/vendor"
mv "${STAGE}/include" "${PACKAGE}/Sources/NativeAnalysis/vendor/include"
mv "${STAGE}/lib" "${PACKAGE}/vendor/lib"
echo "Native Analysis dependencies ready for arm64 and x86_64."
