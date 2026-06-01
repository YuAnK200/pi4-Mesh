#!/bin/bash

# MAC addresses (actual from wlan0)
DRONE5_WLAN0="2c:cf:67:ec:9b:5c"
DRONE10_WLAN0="e4:5f:01:f4:a2:74"
DRONE11_WLAN0="e4:5f:01:f4:a2:40"
DRONE15_WLAN0="2c:cf:67:de:47:e4"
DRONE16_WLAN0="2c:cf:67:de:45:74"
LOCAL_MAC="00:c0:ca:b9:6b:ed"  # Local machine

# Get my IP and WLAN interface
MY_IP=$(hostname -I | awk '{print $1}' | cut -d. -f4)
MY_WLAN=$(ip link show | grep -E '^[0-9]+: wlx' | head -1 | cut -d: -f2 | tr -d ' ')
if [ -z "$MY_WLAN" ]; then
    MY_WLAN=$(ip link show | grep -E '^[0-9]+: wlan' | grep -v wlan1 | head -1 | cut -d: -f2 | tr -d ' ')
fi
MY_MAC=$(ip link show $MY_WLAN | grep link | awk '{print $2}')

echo "=== TC Flower Filter Setup (New topology: 15→11→16→5→10) ==="
echo "Node: $MY_IP, WLAN: $MY_WLAN, MAC: $MY_MAC"

flush_tc() {
    echo "Flushing existing TC rules..."
    sudo tc qdisc del dev $MY_WLAN handle ffff: ingress 2>/dev/null || true
}

add_block_rules() {
    local blocks="$1"
    echo "Blocking: $blocks"
    
    sudo tc qdisc add dev $MY_WLAN handle ffff: ingress 2>/dev/null
    
    for mac in $blocks; do
        sudo tc filter add dev $MY_WLAN parent ffff: protocol all flower src_mac $mac action drop 2>/dev/null || true
    done
}

# New topology: 15 → 11 → 16 → 5 → 10
case $MY_IP in
    5)
        echo "=== drone-5: Block 11, 15, local ==="
        echo "Allow: 16, 10"
        flush_tc
        add_block_rules "$DRONE11_WLAN0 $DRONE15_WLAN0 $LOCAL_MAC"
        ;;
    10)
        echo "=== drone-10: Block 11, 15, 16, local ==="
        echo "Allow: 5"
        flush_tc
        add_block_rules "$DRONE11_WLAN0 $DRONE15_WLAN0 $DRONE16_WLAN0 $LOCAL_MAC"
        ;;
    11)
        echo "=== drone-11: Block 5, 10, local ==="
        echo "Allow: 15, 16"
        flush_tc
        add_block_rules "$DRONE5_WLAN0 $DRONE10_WLAN0 $LOCAL_MAC"
        ;;
    15)
        echo "=== drone-15: Block 5, 10, 16, local ==="
        echo "Allow: 11"
        flush_tc
        add_block_rules "$DRONE5_WLAN0 $DRONE10_WLAN0 $DRONE16_WLAN0 $LOCAL_MAC"
        ;;
    16)
        echo "=== drone-16: Block 10, 15, local ==="
        echo "Allow: 11, 5"
        flush_tc
        add_block_rules "$DRONE10_WLAN0 $DRONE15_WLAN0 $LOCAL_MAC"
        ;;
    87)
        echo "=== local: Block 5, 10, 11, 16 ==="
        echo "Allow: drone-15 (10.0.0.15)"
        flush_tc
        add_block_rules "$DRONE5_WLAN0 $DRONE10_WLAN0 $DRONE11_WLAN0 $DRONE16_WLAN0"
        ;;
    *)
        echo "Unknown node: $MY_IP"
        ;;
esac

echo ""
echo "=== Current TC rules ==="
sudo tc -s filter show dev $MY_WLAN ingress 2>/dev/null || echo "No rules"
