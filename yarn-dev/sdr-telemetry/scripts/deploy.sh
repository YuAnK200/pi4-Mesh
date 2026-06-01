#!/bin/bash
# Deploy script for sdr-telemetry
set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"
BUILD_DIR="${PROJECT_DIR}/build"

# Default values
TARGET_HOST="${1:-drone}"
TARGET_DIR="${2:-/usr/local/bin}"
CONFIG_DIR="${3:-/etc/sdr-telemetry}"

echo "=== SDR Telemetry Deploy ==="
echo "  Target Host: $TARGET_HOST"
echo "  Target Dir:  $TARGET_DIR"
echo "  Config Dir:  $CONFIG_DIR"
echo "============================"

# Check binaries exist
if [[ ! -f "$BUILD_DIR/bin/sdr_server" ]] || [[ ! -f "$BUILD_DIR/bin/sdr_client" ]]; then
    echo "ERROR: Binaries not found. Run build.sh first."
    exit 1
fi

echo "Creating target directories..."
ssh "$TARGET_HOST" "mkdir -p $TARGET_DIR $CONFIG_DIR"

echo "Copying binaries..."
scp "$BUILD_DIR/bin/sdr_server" "$TARGET_HOST:$TARGET_DIR/"
scp "$BUILD_DIR/bin/sdr_client" "$TARGET_HOST:$TARGET_DIR/"

echo "Copying configs..."
scp "$PROJECT_DIR/configs/server.json" "$TARGET_HOST:$CONFIG_DIR/"
scp "$PROJECT_DIR/configs/client.json" "$TARGET_HOST:$CONFIG_DIR/"

echo ""
echo "Deploy complete!"
echo ""
echo "Usage on target:"
echo "  Start server:"
echo "    $TARGET_DIR/sdr_server --config $CONFIG_DIR/server.json"
echo ""
echo "  Start client:"
echo "    $TARGET_DIR/sdr_client --config $CONFIG_DIR/client.json"
