#!/bin/bash
# Start hostapd for local machine (AP mode)

sudo pkill hostapd 2>/dev/null || true
sleep 1

sudo hostapd -B /etc/hostapd.conf 2>&1 || echo "Failed to start hostapd"
sleep 2

# Check status
if iw dev wlp3s0 link | grep -q "Connected to"; then
    echo "AP is running"
    iw dev wlp3s0 link
else
    echo "AP might not have clients yet"
fi
