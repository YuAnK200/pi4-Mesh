#!/bin/bash
# Pre-startup script for hostapd

INTERFACE="wlp3s0"

# Kill any existing wpa_supplicant
pkill -f wpa_supplicant 2>/dev/null || true

# Bring interface down
ip link set $INTERFACE down 2>/dev/null || true

# Set to AP mode using iw
iw dev $INTERFACE set type __ap 2>/dev/null || true

# Bring interface up
ip link set $INTERFACE up 2>/dev/null || true

exit 0
