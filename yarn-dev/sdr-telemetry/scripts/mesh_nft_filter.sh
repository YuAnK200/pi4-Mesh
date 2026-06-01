#!/bin/bash

DRONE5_WLAN0="2c:cf:67:ec:9b:5c"
DRONE10_WLAN0="e4:5f:01:f4:a2:74"
DRONE11_WLAN0="e4:5f:01:f4:a2:40"
DRONE16_WLAN0="2c:cf:67:de:45:74"

MY_IP=$(hostname -I | awk '{print $1}' | cut -d. -f4)
MY_WLAN=$(ip link show | grep -E '^[0-9]+: wlan' | head -1 | cut -d: -f2 | tr -d ' ')

echo "Setting up nftables MAC filter on $(hostname) (IP: $MY_IP, wlan: $MY_WLAN)"

flush_nft() {
    sudo nft delete table netdev bat_filter 2>/dev/null
}

case $MY_IP in
    5)
        echo "=== drone-5: Only allow drone-10 ==="
        flush_nft
        sudo nft add table netdev bat_filter
        sudo nft add chain netdev bat_filter input { type filter hook ingress device $MY_WLAN priority -1000\; policy accept\; }
        sudo nft add rule netdev bat_filter input ether saddr $DRONE5_WLAN0 accept
        sudo nft add rule netdev bat_filter input ether saddr $DRONE10_WLAN0 accept
        sudo nft add rule netdev bat_filter input ether saddr ff:ff:ff:ff:ff:ff accept
        sudo nft add rule netdev bat_filter input drop
        echo "drone-5: Done - only $DRONE10_WLAN0 allowed"
        ;;
    10)
        echo "=== drone-10: Only allow drone-11 ==="
        flush_nft
        sudo nft add table netdev bat_filter
        sudo nft add chain netdev bat_filter input { type filter hook ingress device $MY_WLAN priority -1000\; policy accept\; }
        sudo nft add rule netdev bat_filter input ether saddr $DRONE10_WLAN0 accept
        sudo nft add rule netdev bat_filter input ether saddr $DRONE11_WLAN0 accept
        sudo nft add rule netdev bat_filter input ether saddr ff:ff:ff:ff:ff:ff accept
        sudo nft add rule netdev bat_filter input drop
        echo "drone-10: Done - only $DRONE11_WLAN0 allowed"
        ;;
    11)
        echo "=== drone-11: Allow all (gateway) ==="
        flush_nft
        echo "drone-11: No filter"
        ;;
    16)
        echo "=== drone-16: VXLAN mode ==="
        flush_nft
        echo "drone-16: No filter"
        ;;
    *)
        echo "Unknown node"
        ;;
esac

echo ""
echo "=== Current nft rules ==="
sudo nft list ruleset 2>/dev/null | grep -A 10 "bat_filter" || echo "No rules"
