#!/bin/bash
# Simple Network Setup for drone-16
# Uses wlan2 (connected to local AP) with simple routing - NO batman-adv
# This allows drone-16 to be reachable while still connecting to the AP

set -e

BATMAN_IP="10.0.0.16"
BATMAN_NETMASK="255.255.255.0"

MESH_IFACE="wlan2"

CLEANUP=false
if [ "$1" = "cleanup" ]; then
    CLEANUP=true
fi

echo "=== Drone-16 Network Setup ==="
if $CLEANUP; then
    echo "Mode: CLEANUP"
else
    echo "Mode: SETUP"
    echo "  IP: $BATMAN_IP"
    echo "  Interface: $MESH_IFACE"
fi
echo ""

if [[ $EUID -ne 0 ]]; then
    echo "This script must be run as root (use sudo)"
    exit 1
fi

if $CLEANUP; then
    echo "Cleaning up..."
    # Remove the bat0 if it exists
    ip link set bat0 down 2>/dev/null || true
    batctl if del wlan2 2>/dev/null || true
    ip link del bat0 2>/dev/null || true
    echo "✓ Cleanup completed"
    exit 0
fi

# Check if wlan2 is connected to AP
if ! ip addr show "$MESH_IFACE" | grep -q "inet "; then
    echo "ERROR: $MESH_IFACE has no IP address (not connected to AP)"
    exit 1
fi

# Get the current IP on wlan2
CURRENT_IP=$(ip addr show "$MESH_IFACE" | grep "inet " | awk '{print $2}' | cut -d'/' -f1)
echo "Current IP on $MESH_IFACE: $CURRENT_IP"

# Add the 10.0.0.16 IP to wlan2 (don't use batman-adv)
echo "Adding $BATMAN_IP to $MESH_IFACE..."
ip addr add "$BATMAN_IP/$BATMAN_NETMASK" dev "$MESH_IFACE" 2>/dev/null || true

# Remove conflicting route that would override batman-adv
ip route del 10.0.0.0/24 dev "$MESH_IFACE" 2>/dev/null || true

echo ""
echo "=== Status ==="
echo "IP: $BATMAN_IP"
echo "Interface: $MESH_IFACE"
ip addr show "$MESH_IFACE" | grep "inet "
echo ""
echo "Setup completed!"
