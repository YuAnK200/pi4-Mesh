#!/bin/bash
# MT7916 batman-adv mesh setup script (for drone-5 and drone-16)
# Auto-detects local IP based on hostname
# Channel 36 (5180 MHz), 80MHz, 802.11s mesh mode using phy1 (MT7916)

set -e

echo "=== MT7916 Mesh Setup (channel 36, 80MHz) ==="

if [[ $EUID -ne 0 ]]; then
    echo "This script must be run as root (use sudo)"
    exit 1
fi

# Auto-detect role from hostname
HOST=$(hostname)
case "$HOST" in
    drone-5)
        LOCAL_IP="10.0.0.5"
        PARTNER_IP="10.0.0.16"
        PARTNER_VMAC="00:0a:52:0d:ca:cd"
        INTERFACE="wlan2"
        ;;
    drone-16)
        LOCAL_IP="10.0.0.16"
        PARTNER_IP="10.0.0.5"
        PARTNER_VMAC="00:0a:52:0d:ca:c7"
        INTERFACE="wlp1s0"
        ;;
    *)
        echo "Error: Unknown hostname '$HOST'. Expected 'drone-5' or 'drone-16'."
        exit 1
        ;;
esac

# Subcommand handling
if [ "$1" = "set-bw" ]; then
    BW="$2"
    echo "Setting mesh bandwidth to ${BW}MHz..."
    iw dev mesh0 mesh leave 2>/dev/null || true
    sleep 1
    case "$BW" in
        20)  iw dev mesh0 mesh join batman-net freq 5180 ;;
        40)  iw dev mesh0 mesh join batman-net freq 5180 HT40+ ;;
        80)  iw dev mesh0 mesh join batman-net freq 5180 80MHz ;;
        *) echo "Invalid bandwidth: $BW"; exit 1 ;;
    esac
    sleep 4
    CUR=$(iw dev mesh0 info 2>/dev/null | sed -n 's/.*width:[[:space:]]*\([0-9]*\)[[:space:]]*MHz.*/\1/p' | head -1)
    echo "Current width: ${CUR}MHz"
    exit 0
fi

if [ "$1" = "restore" ]; then
    echo "Restoring mesh to 80MHz..."
    iw dev mesh0 mesh leave 2>/dev/null || true
    sleep 1
    iw dev mesh0 mesh join batman-net freq 5180 80MHz
    sleep 4
    exit 0
fi

# Full setup starts here
echo "=== MT7916 Mesh Setup (channel 36, 80MHz) ==="
echo "Hostname: $HOST"
echo "Local IP: $LOCAL_IP"
echo "Partner: $PARTNER_IP"
echo "Wireless interface: $INTERFACE"

# Cleanup existing
echo ""
echo "=== 1. Cleaning up old configuration ==="
ip link set bat0 down 2>/dev/null || true
iw dev mesh0 del 2>/dev/null || true
ip link del bat0 2>/dev/null || true
modprobe -r batman_adv 2>/dev/null || true
sleep 1

# Load module
echo "=== 2. Loading batman-adv module ==="
modprobe batman_adv
modprobe bridge 2>/dev/null || true

# Regulatory domain
echo "=== 3. Setting regulatory domain ==="
iw reg set TW 2>/dev/null || true

# Configure wireless interface
echo "=== 4. Configuring $INTERFACE for mesh ==="
# Ensure interface exists (phy1 = MT7916)
if ! iw phy | grep -q "phy1"; then
    echo "Error: phy1 (MT7916) not found"
    exit 1
fi

# Remove any existing interface on phy1
ip link set "$INTERFACE" down 2>/dev/null || true
iw dev "$INTERFACE" del 2>/dev/null || true

# Create mesh0 on phy1
iw phy phy1 interface add mesh0 type mp
ip link set mesh0 up

# Join mesh network on channel 36, 80MHz
echo "=== 5. Joining mesh network (ch36, 80MHz) ==="
iw dev mesh0 mesh join batman-net freq 5180 80MHz
sleep 4

echo "=== 6. Verifying mesh0 ==="
iw dev mesh0 info | grep -E "type|channel|ssid|width"

# Setup batman-adv
echo "=== 7. Creating bat0 with unique virtual MAC ==="
# Create bat0 explicitly (instead of auto-created by batctl)
ip link add name bat0 type batadv 2>/dev/null || true
# Compute unique MAC derived from mesh0 MAC (increment last byte by 100)
ORIG_MAC=$(cat /sys/class/net/mesh0/address)
LAST_BYTE=$(echo "$ORIG_MAC" | awk -F: '{print $6}')
NEW_BYTE=$(printf "%02x" $((16#$LAST_BYTE + 100)))
NEW_MAC=$(echo "$ORIG_MAC" | awk -F: -v nb="$NEW_BYTE" '{print $1":"$2":"$3":"$4":"$5":"nb}')
echo "Setting unique virtual MAC for bat0: $NEW_MAC (was: $ORIG_MAC)"
ip link set bat0 address "$NEW_MAC" 2>/dev/null || true
# Add mesh0 as underlying interface
batctl if add mesh0
ip link set bat0 up
sleep 1

# Assign IP addresses
echo "=== 8. Configuring IP addresses ==="
ip addr add "${LOCAL_IP}/24" dev bat0
echo "bat0 IP: $LOCAL_IP"
echo "partner IP: $PARTNER_IP"

# Wait for peer link
echo ""
echo "=== 9. Waiting for peer link (max 30s) ==="
PESTAB=0
for i in $(seq 1 30); do
    plink=$(iw dev mesh0 station dump 2>/dev/null | grep "mesh plink" | awk '{print $3}' | head -1)
    if [ "$plink" = "ESTAB" ]; then
        echo "✓ Peer link ESTAB after ${i}s"
        PESTAB=1
        break
    fi
    echo -n "."
    sleep 1
done
if [ $PESTAB -ne 1 ]; then
    echo "⚠ Warning: Peer link not ESTAB after 30s"
else
    echo "Neighbors:"
    batctl n
fi

# Final check
echo ""
echo "=== Mesh setup complete ==="
echo "bat0 IP: $LOCAL_IP"
echo "partner: $PARTNER_IP"
echo "mesh0 channel: $(iw dev mesh0 info | grep -E 'channel|width' | head -1)"
echo "bat0 MAC: $(cat /sys/class/net/bat0/address)"
echo ""
echo "Testing connectivity..."
# Setup static ARP entry for partner using known virtual MAC mapping
# drone-5 -> partner (drone-16) virtual MAC: 00:0a:52:0d:ca:cd
# drone-16 -> partner (drone-5) virtual MAC: 00:0a:52:0d:ca:c7
if [ "$HOST" = "drone-5" ]; then
    PARTNER_VMAC="00:0a:52:0d:ca:cd"
else
    PARTNER_VMAC="00:0a:52:0d:ca:c7"
fi
echo "Adding static ARP: $PARTNER_IP -> $PARTNER_VMAC on bat0"
arp -i bat0 -s "$PARTNER_IP" "$PARTNER_VMAC" 2>/dev/null || true
sleep 1
if ping -c 2 -W 2 "$PARTNER_IP" >/dev/null 2>&1; then
    echo "✓ Ping OK to $PARTNER_IP"
else
    echo "⚠ Warning: Ping failed. Check ARP: arp -n $PARTNER_IP"
fi
