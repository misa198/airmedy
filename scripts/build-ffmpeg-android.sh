#!/usr/bin/env bash
# Builds the Android FFmpeg decoder used by mobile/androidApp.
# Source is downloaded to a temporary cache exactly like the desktop scripts;
# no FFmpeg source or generated library is committed to this repository.
#
# Usage: bash scripts/build-ffmpeg-android.sh [arm64-v8a]
set -euo pipefail

FFMPEG_VERSION="9.0.2"
FFMPEG_URL="https://ffmpeg.org/releases/ffmpeg-${FFMPEG_VERSION}.tar.gz"
FFMPEG_SHA256="84960df915059e8754fef2cd7c9afeb614062b1b5458ec471eecee619ee04e98"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
ANDROID_DIR="${REPO_ROOT}/mobile/androidApp"
SDK_DIR="$(awk -F= '/^sdk.dir=/{print $2}' "${REPO_ROOT}/mobile/local.properties")"
NDK_VERSION="30.0.16248370"
NDK="${SDK_DIR}/ndk/${NDK_VERSION}"
case "$(uname -s)" in
    Darwin) HOST_TAG=darwin-x86_64 ;;
    Linux) HOST_TAG=linux-x86_64 ;;
    *) echo "FFmpeg Android builds require macOS or x64 Linux" >&2; exit 1 ;;
esac
TOOLCHAIN="${NDK}/toolchains/llvm/prebuilt/${HOST_TAG}"
BUILD_DIR="${TMPDIR:-/tmp}/ffmpeg-build-airmedy-android-${FFMPEG_VERSION}"
JNI_OUT="${ANDROID_DIR}/src/main/jniLibs"
INCLUDE_OUT="${ANDROID_DIR}/build/ffmpeg/include"
API=31

[[ -x "${TOOLCHAIN}/bin/clang" ]] || { echo "Android NDK ${NDK_VERSION} is required at ${NDK}" >&2; exit 1; }

# FFmpeg is the sole decoder. Enable its complete decoder, demuxer and parser
# registry so every music format supported by the pinned upstream source stays
# supported without maintaining a fragile allow-list. Programs, encoders,
# muxers, filters, devices and network protocols remain excluded.

download_source() (
    local archive="${BUILD_DIR}/ffmpeg.tar.gz" download
    mkdir -p "${BUILD_DIR}"
    if [[ -f "${archive}" ]] && shasum -a 256 --check --status <<<"${FFMPEG_SHA256}  ${archive}"; then
        return
    fi

    echo "==> Downloading FFmpeg ${FFMPEG_VERSION}..."
    download="$(mktemp "${archive}.XXXXXX")"
    trap 'rm -f "${download}"' EXIT
    curl --fail --location --retry 3 "${FFMPEG_URL}" -o "${download}"
    shasum -a 256 --check <<<"${FFMPEG_SHA256}  ${download}"
    mv -f "${download}" "${archive}"
)

build_arch() {
    local ABI="$1" ARCH TRIPLE
    case "${ABI}" in
        arm64-v8a) ARCH="aarch64"; TRIPLE="aarch64-linux-android" ;;
        *) echo "Unsupported ABI: ${ABI}" >&2; exit 1 ;;
    esac
    local SRC="${BUILD_DIR}/src-${ABI}" INSTALL="${BUILD_DIR}/install-${ABI}"
    rm -rf "${SRC}" "${INSTALL}"
    mkdir -p "${SRC}" "${INSTALL}"
    tar -xzf "${BUILD_DIR}/ffmpeg.tar.gz" -C "${SRC}" --strip-components=1
    echo "==> Building FFmpeg ${FFMPEG_VERSION} for ${ABI}..."
    pushd "${SRC}" >/dev/null
    ./configure \
        --prefix="${INSTALL}" \
        --target-os=android --arch="${ARCH}" --enable-cross-compile \
        --cc="${TOOLCHAIN}/bin/${TRIPLE}${API}-clang" \
        --cxx="${TOOLCHAIN}/bin/${TRIPLE}${API}-clang++" \
        --ar="${TOOLCHAIN}/bin/llvm-ar" --ranlib="${TOOLCHAIN}/bin/llvm-ranlib" --strip="${TOOLCHAIN}/bin/llvm-strip" \
        --disable-everything --disable-autodetect --disable-programs --disable-doc --disable-debug --disable-network \
        --enable-shared --disable-static --enable-small --enable-pic \
        --enable-avutil --enable-avcodec --enable-avformat --enable-swresample \
        --enable-protocol=file --enable-decoders --enable-demuxers --enable-parsers \
        --disable-avdevice --disable-avfilter --disable-swscale \
        --extra-cflags="-Oz -ffunction-sections -fdata-sections" \
        --extra-ldflags="-Wl,--gc-sections -Wl,-z,max-page-size=16384"
    make -j"$(getconf _NPROCESSORS_ONLN)"
    make install
    popd >/dev/null
    mkdir -p "${JNI_OUT}/${ABI}"
    for lib in libavutil libswresample libavcodec libavformat; do
        cp -L "${INSTALL}/lib/${lib}.so" "${JNI_OUT}/${ABI}/${lib}.so"
    done
    rm -rf "${INCLUDE_OUT}"
    mkdir -p "$(dirname "${INCLUDE_OUT}")"
    cp -R "${INSTALL}/include" "${INCLUDE_OUT}"
}

download_source
case "${1:-arm64-v8a}" in
    arm64-v8a) build_arch arm64-v8a ;;
    *) echo "Usage: $0 [arm64-v8a]" >&2; exit 1 ;;
esac
echo "==> Done. Generated FFmpeg libraries are in ${JNI_OUT}."
