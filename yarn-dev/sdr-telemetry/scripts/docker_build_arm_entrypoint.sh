#!/bin/bash
# Entrypoint script run INSIDE the Docker container
set -e

BUILD_TYPE="${BUILD_TYPE:-Release}"

# Default UID/GID if not provided
HOST_UID=${HOST_UID:-1000}
HOST_GID=${HOST_GID:-1000}

echo "Inside container: Building sdr_client + sdr_server for aarch64..."

# Clean previous build
rm -rf build_arm
mkdir -p build_arm
cd build_arm

# Set PKG_CONFIG_PATH to find ARM ZMQ first (before system paths)
export PKG_CONFIG_PATH="/usr/aarch64-linux-gnu/lib/pkgconfig:/usr/lib/aarch64-linux-gnu/pkgconfig:$PKG_CONFIG_PATH"

# Verify we have the right ZMQ
echo "ZMQ version: $(pkg-config --modversion libzmq)"
echo "ZMQ libs: $(pkg-config --libs libzmq)"
echo "ZMQ libdir: $(pkg-config --variable=libdir libzmq)"

cmake \
    -DCMAKE_BUILD_TYPE="$BUILD_TYPE" \
    -DCMAKE_C_COMPILER=aarch64-linux-gnu-gcc \
    -DCMAKE_CXX_COMPILER=aarch64-linux-gnu-g++ \
    -DCMAKE_PREFIX_PATH=/usr/aarch64-linux-gnu \
    -DCMAKE_EXE_LINKER_FLAGS="-L/usr/aarch64-linux-gnu/lib" \
    -DCMAKE_PREFIX_PATH="/usr/aarch64-linux-gnu" \
    -DBUILD_SERVER=ON \
    -DBUILD_CLIENT=ON \
    -DBUILD_TESTING=OFF \
    ..

make clean 2>/dev/null || true
make -j"$(nproc)"

# Fix permissions for the generated files so the host user can access/delete them
echo "Changing ownership of build_arm directory to $HOST_UID:$HOST_GID..."
chown -R "$HOST_UID:$HOST_GID" .
