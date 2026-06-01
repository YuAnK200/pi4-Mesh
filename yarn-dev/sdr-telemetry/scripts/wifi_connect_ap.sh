#!/bin/bash

WLAN_IFACE="${1:-wlan1}"
SSID="${2:-batman-2g}"
PASSWORD="${3:-12345678}"
CLIENT_IP="${4:-192.168.2.16}"
AP_IP="192.168.2.1"
NETMASK="24"

echo "=== WiFi AP Connection Script ==="
echo "Interface: $WLAN_IFACE"
echo "SSID: $SSID"
echo "AP IP: $AP_IP"
echo "Client IP: $CLIENT_IP"

echo ""
echo "[1/5] Stopping wpa_supplicant..."
sudo pkill -f "wpa_supplicant.*$WLAN_IFACE" 2>/dev/null
sudo rm -f /run/wpa_supplicant/$WLAN_IFACE 2>/dev/null

echo "[2/5] Bringing interface down..."
sudo ip link set $WLAN_IFACE down

echo "[3/5] Bringing interface up..."
sudo ip link set $WLAN_IFACE up

echo "[4/5] Connecting to $SSID..."
cat > /tmp/wpa_${WLAN_IFACE}.conf << EOF
ctrl_interface=/run/wpa_supplicant
network={
    ssid="$SSID"
    psk="$PASSWORD"
    key_mgmt=WPA-PSK
}
EOF

sudo wpa_supplicant -B -i $WLAN_IFACE -D nl80211 -c /tmp/wpa_${WLAN_IFACE}.conf

echo "[5/5] Waiting for connection..."
MAX_WAIT=15
for i in $(seq 1 $MAX_WAIT); do
    if sudo iw dev $WLAN_IFACE link 2>&1 | grep -q "Connected to"; then
        echo "Connected!"
        break
    fi
    echo "Waiting... ($i/$MAX_WAIT)"
    sleep 1
done

CONN_STATUS=$(sudo iw dev $WLAN_IFACE link 2>&1)
if echo "$CONN_STATUS" | grep -q "Connected to"; then
    echo ""
    echo "Connection details:"
    echo "$CONN_STATUS" | grep -E "Connected|SSID|signal|freq"
else
    echo "Failed to connect!"
    exit 1
fi

echo ""
echo "[6/7] Setting IP address..."
sudo ip addr add $CLIENT_IP/$NETMASK dev $WLAN_IFACE

echo "[7/7] Testing connectivity to $AP_IP..."
if ping -c 3 -W 2 $AP_IP > /dev/null 2>&1; then
    echo "Success! Can ping $AP_IP"
    exit 0
else
    echo "Failed to ping $AP_IP"
    exit 1
fi
