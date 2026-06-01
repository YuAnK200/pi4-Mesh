#!/bin/bash
# Install SDR Client as systemd service

set -e

SERVICE_FILE="sdr-client.service"
SERVICE_PATH="/etc/systemd/system/$SERVICE_FILE"
APP_DIR="/home/k200/workspace/yarn/sdr-telemetry"

echo "=== Installing SDR Client systemd service ==="

# Check if running as root or with sudo
if [ "$EUID" -ne 0 ]; then
    echo "Please run with sudo: sudo $0"
    exit 1
fi

# Copy service file
cp "$APP_DIR/deploy/$SERVICE_FILE" "$SERVICE_PATH"
chmod 644 "$SERVICE_PATH"

# Reload systemd
systemctl daemon-reload

# Enable service
systemctl enable sdr-client

# Start service
systemctl start sdr-client

# Check status
echo ""
echo "=== Service Status ==="
systemctl status sdr-client --no-pager

echo ""
echo "=== Installation complete ==="
echo "Commands:"
echo "  Start:   sudo systemctl start sdr-client"
echo "  Stop:    sudo systemctl stop sdr-client"
echo "  Restart: sudo systemctl restart sdr-client"
echo "  Status:  sudo systemctl status sdr-client"
echo "  Logs:    sudo journalctl -u sdr-client -f"
