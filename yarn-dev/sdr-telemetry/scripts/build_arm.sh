#!/bin/bash
# Wrapper script to build sdr_client for ARM (aarch64) using Docker
set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"

BUILD_TYPE="${1:-Release}"
DOCKER_IMAGE_NAME="sdr-telemetry-cross-arm64"

echo "=== SDR Telemetry ARM Cross-Compile ==="
echo "  Project Dir: $PROJECT_DIR"
echo "  Build Type:  $BUILD_TYPE"
echo "======================================="

cd "$PROJECT_DIR"

# Build the Docker builder image if it doesn't exist or needs an update
echo "==> Building Docker cross-compile image..."
docker build --network=host -t "$DOCKER_IMAGE_NAME" -f Dockerfile.cross-arm64 .

# Create the output directory on the host
mkdir -p build_arm

# Run the compilaton inside the Docker container
# We map the current project directory to /workspace in the container.
# We pass the UID and GID so the resulting files are owned by the host user.
echo "==> Running cross-compilation in Docker..."
docker run --rm --network=host \
    -v "$PROJECT_DIR:/workspace" \
    -e BUILD_TYPE="$BUILD_TYPE" \
    -e HOST_UID="$(id -u)" \
    -e HOST_GID="$(id -g)" \
    "$DOCKER_IMAGE_NAME"

echo ""
echo "Cross-compile build complete! Binaries are in: $PROJECT_DIR/build_arm/bin/"
ls -la "$PROJECT_DIR/build_arm/bin/"
