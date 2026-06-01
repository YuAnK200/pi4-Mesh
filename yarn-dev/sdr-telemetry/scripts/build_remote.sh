#!/bin/bash
# Remote build script for Buildroot cross-compilation
# This script demonstrates how to cross-compile for embedded targets
set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"

# Buildroot toolchain settings (adjust these for your environment)
BUILDROOT_DIR="${BUILDROOT_DIR:-/path/to/buildroot}"
TARGET="${TARGET:-arm-buildroot-linux-gnueabihf}"
SYSROOT="${BUILDROOT_DIR}/output/host/usr/${TARGET}/sysroot"
TOOLCHAIN_FILE="${PROJECT_DIR}/cmake/toolchain-buildroot.cmake"

echo "=== SDR Telemetry Remote Build ==="
echo "  Buildroot Dir: $BUILDROOT_DIR"
echo "  Target:        $TARGET"
echo "=================================="

# Check if toolchain exists
if [[ ! -d "$BUILDROOT_DIR/output/host" ]]; then
    echo "ERROR: Buildroot toolchain not found at $BUILDROOT_DIR"
    echo "Please set BUILDROOT_DIR environment variable"
    exit 1
fi

# Generate toolchain file if not exists
if [[ ! -f "$TOOLCHAIN_FILE" ]]; then
    echo "Generating toolchain file..."
    cat > "$TOOLCHAIN_FILE" <<EOF
set(CMAKE_SYSTEM_NAME Linux)
set(CMAKE_SYSTEM_PROCESSOR arm)

set(BUILDROOT_HOST "$BUILDROOT_DIR/output/host")
set(CMAKE_SYSROOT "$SYSROOT")

set(CMAKE_C_COMPILER "\${BUILDROOT_HOST}/bin/${TARGET}-gcc")
set(CMAKE_CXX_COMPILER "\${BUILDROOT_HOST}/bin/${TARGET}-g++")

set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_PACKAGE ONLY)
EOF
fi

cd "$PROJECT_DIR"
mkdir -p build-remote
cd build-remote

cmake \
    -DCMAKE_TOOLCHAIN_FILE="$TOOLCHAIN_FILE" \
    -DCMAKE_BUILD_TYPE=Release \
    -DBUILD_TESTING=OFF \
    ..

make -j"$(nproc)"

echo ""
echo "Cross-compile complete! Binaries are in: $PROJECT_DIR/build-remote/bin/"
ls -la "$PROJECT_DIR/build-remote/bin/"
