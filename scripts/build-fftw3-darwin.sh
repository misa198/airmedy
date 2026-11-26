#!/usr/bin/env bash
# Build a static FFTW3F (single precision) library for macOS (arm64 + x86_64).
# Output: Packages/NativeAnalysis/.build/fftw3/darwin/{arm64,amd64}/libfftw3f.a
#         Packages/NativeAnalysis/.build/fftw3/include/  (fftw3.h)
#
# Used by aubio's tempo/onset pipeline to replace its bundled Ooura FFT path.
#
# Requirements: Xcode command line tools (clang, make).
#
# Usage:
#   bash scripts/build-fftw3-darwin.sh          # build host arch only (default)
#   bash scripts/build-fftw3-darwin.sh all      # build both arm64 and amd64
#   bash scripts/build-fftw3-darwin.sh arm64    # arm64 only
#   bash scripts/build-fftw3-darwin.sh amd64    # amd64 only

set -euo pipefail

FFTW_VERSION="3.3.11"
FFTW_URL="https://www.fftw.org/fftw-${FFTW_VERSION}.tar.gz"
FFTW_SHA256="5630c24cdeb33b131612f7eb4b1a9934234754f9f388ff8617458d0be6f239a1"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
OUT_BASE="${REPO_ROOT}/Packages/NativeAnalysis/.build/fftw3/darwin"
INCLUDE_OUT="${REPO_ROOT}/Packages/NativeAnalysis/.build/fftw3/include"
PKGCONFIG_BASE="${REPO_ROOT}/Packages/NativeAnalysis/.build/fftw3/pkgconfig/darwin"
BUILD_DIR="${TMPDIR:-/tmp}/fftw3-build-airmedy-darwin-${FFTW_VERSION}"
MIN_MACOS="14.0"

HOST_ARCH="$(uname -m)"
case "${HOST_ARCH}" in
    arm64)  HOST_OUT_ARCH="arm64" ;;
    x86_64) HOST_OUT_ARCH="amd64" ;;
    *) echo "ERROR: unsupported host arch ${HOST_ARCH}" >&2; exit 1 ;;
esac

build_arch() {
    local OUT_ARCH="$1"
    local CLANG_ARCH HOST_TRIPLE
    case "${OUT_ARCH}" in
        arm64) CLANG_ARCH="arm64"; HOST_TRIPLE="aarch64-apple-darwin" ;;
        amd64) CLANG_ARCH="x86_64"; HOST_TRIPLE="x86_64-apple-darwin" ;;
        *) echo "ERROR: unknown arch ${OUT_ARCH}" >&2; exit 1 ;;
    esac

    local SRC_DIR="${BUILD_DIR}/src"
    local WORK_DIR="${BUILD_DIR}/work-${OUT_ARCH}"
    local INSTALL_DIR="${BUILD_DIR}/install-${OUT_ARCH}"

    echo "==> Building FFTW3F ${FFTW_VERSION} static lib for darwin/${OUT_ARCH}..."
    rm -rf "${WORK_DIR}"
    cp -R "${SRC_DIR}" "${WORK_DIR}"
    cd "${WORK_DIR}"

    local FLAGS="-arch ${CLANG_ARCH} -mmacosx-version-min=${MIN_MACOS} -O2 -fPIC"
    export CC="clang"
    export CFLAGS="${FLAGS}"
    export LDFLAGS="${FLAGS}"

    rm -rf "${INSTALL_DIR}"
    ./configure --host="${HOST_TRIPLE}" --prefix="${INSTALL_DIR}" \
        --disable-shared --enable-static --with-pic \
        --enable-single --disable-fortran --disable-doc >/dev/null
    make -j"$(sysctl -n hw.ncpu)" >/dev/null
    make install >/dev/null

    local LIB="${INSTALL_DIR}/lib/libfftw3f.a"
    if [[ ! -f "${LIB}" ]]; then
        echo "    ERROR: libfftw3f.a not produced" >&2
        exit 1
    fi

    mkdir -p "${OUT_BASE}/${OUT_ARCH}"
    cp "${LIB}" "${OUT_BASE}/${OUT_ARCH}/libfftw3f.a"
    echo "    copied libfftw3f.a -> fftw3_libs/darwin/${OUT_ARCH}/"

    verify_fftw3 "${OUT_BASE}/${OUT_ARCH}/libfftw3f.a"
    write_pkgconfig "${OUT_ARCH}"

    mkdir -p "${INCLUDE_OUT}"
    cp "${INSTALL_DIR}/include/fftw3.h" "${INCLUDE_OUT}/fftw3.h"
    printf '%s\n' "${FFTW_VERSION}" > "${OUT_BASE}/${OUT_ARCH}/VERSION"
}

verify_fftw3() {
    local LIB="$1"
    echo "==> Verifying fftwf_plan_dft_1d in $(basename "${LIB}")..."
    local SYMS
    SYMS="$(nm "${LIB}" 2>/dev/null || true)"
    grep -q "_fftwf_plan_dft_1d" <<<"${SYMS}" || { echo "    ERROR: fftwf_plan_dft_1d missing from libfftw3f.a"; exit 1; }
    echo "    OK: fftwf_plan_dft_1d present in libfftw3f.a"
}

write_pkgconfig() {
    local OUT_ARCH="$1"
    local PC_DIR="${PKGCONFIG_BASE}/${OUT_ARCH}"
    mkdir -p "${PC_DIR}"
    cat > "${PC_DIR}/fftw3f.pc" <<EOF
prefix=${OUT_BASE}/${OUT_ARCH}
exec_prefix=\${prefix}
libdir=\${prefix}
includedir=${INCLUDE_OUT}

Name: FFTW3F
Description: Fast Fourier Transform library
Version: ${FFTW_VERSION}
Libs: -L\${libdir} -lfftw3f
Cflags: -I\${includedir}
EOF
}

mkdir -p "${BUILD_DIR}/src"
if [[ ! -f "${BUILD_DIR}/fftw3.tar.gz" ]]; then
    echo "==> Downloading FFTW3 ${FFTW_VERSION}..."
    curl -fL "${FFTW_URL}" -o "${BUILD_DIR}/fftw3.tar.gz"
fi
echo "${FFTW_SHA256}  ${BUILD_DIR}/fftw3.tar.gz" | shasum -a 256 -c -
echo "==> Extracting..."
rm -rf "${BUILD_DIR}/src"
mkdir -p "${BUILD_DIR}/src"
tar -xzf "${BUILD_DIR}/fftw3.tar.gz" -C "${BUILD_DIR}/src" --strip-components=1

TARGET="${1:-host}"
case "${TARGET}" in
    host)  build_arch "${HOST_OUT_ARCH}" ;;
    arm64) build_arch "arm64" ;;
    amd64) build_arch "amd64" ;;
    all)
        build_arch "arm64"
        build_arch "amd64"
        ;;
    *)
        echo "Usage: $0 [host|all|arm64|amd64]" >&2
        exit 1
        ;;
esac

echo ""
echo "==> Done. Output:"
du -sh "${OUT_BASE}"/* 2>/dev/null || true
