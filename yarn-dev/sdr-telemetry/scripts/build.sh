#!/bin/bash
# Local build script for sdr-telemetry
set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"

BUILD_TYPE="${1:-Release}"
BUILD_TESTS="${2:-ON}"

# ---------------------------------------------------------
# Install build dependencies
# ---------------------------------------------------------
REQUIRED_PKGS=(build-essential cmake pkg-config libzmq3-dev git)
MISSING_PKGS=()
for pkg in "${REQUIRED_PKGS[@]}"; do
    if ! dpkg -s "$pkg" &>/dev/null; then
        MISSING_PKGS+=("$pkg")
    fi
done

if [ ${#MISSING_PKGS[@]} -gt 0 ]; then
    echo "Installing missing dependencies: ${MISSING_PKGS[*]}"
    sudo apt-get update -qq
    sudo apt-get install -y -qq "${MISSING_PKGS[@]}"
fi

echo "=== SDR Telemetry Build ==="
echo "  Project Dir: $PROJECT_DIR"
echo "  Build Type:  $BUILD_TYPE"
echo "  Build Tests: $BUILD_TESTS"
echo "==========================="

cd "$PROJECT_DIR"
mkdir -p build
cd build

cmake \
    -DCMAKE_BUILD_TYPE="$BUILD_TYPE" \
    -DBUILD_TESTING="$BUILD_TESTS" \
    ..

make clean
make -j"$(nproc)"

echo ""
echo "Build complete! Binaries are in: $PROJECT_DIR/build/bin/"
ls -la "$PROJECT_DIR/build/bin/"
