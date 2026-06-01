#!/bin/bash

DRONE5_WLAN0="2c:cf:67:ec:9b:5c"
DRONE10_WLAN0="e4:5f:01:f4:a2:74"
DRONE11_WLAN0="e4:5f:01:f4:a2:40"
DRONE16_WLAN0="2c:cf:67:de:45:74"

MY_IP=$(hostname -I | awk '{print $1}' | cut -d. -f4)
MY_WLAN=$(ip link show | grep -E '^[0-9]+: wlan' | head -1 | cut -d: -f2 | tr -d ' ')

echo "Setting up MAC filtering on $(hostname) (IP: ending $MY_IP, wlan: $MY_WLAN)"

flush_ebtables() {
    sudo ebtables -F INPUT 2>/dev/null
    sudo ebtables -F FORWARD 2>/dev/null
    sudo ebtables -t filter -Z 2>/dev/null
}

case $MY_IP in
    5)
        echo "=== drone-5: Allow broadcast + batman + drone-10 ==="
        flush_ebtables
        sudo ebtables -A INPUT -i $MY_WLAN -p 0x8930 -j ACCEPT
        sudo ebtables -A INPUT -i $MY_WLAN -p 0x0806 -j ACCEPT
        sudo ebtables -A INPUT -i $MY_WLAN -p 0x0800 -j ACCEPT
        sudo ebtables -A INPUT -i $MY_WLAN -s $DRONE10_WLAN0 -j ACCEPT
        sudo ebtables -A INPUT -i $MY_WLAN -s ff:ff:ff:ff:ff:ff -j ACCEPT
        sudo ebtables -A INPUT -i $MY_WLAN -j DROP
        echo "drone-5: Done"
        ;;
    10)
        echo "=== drone-10: Allow broadcast + batman + drone-11 ==="
        flush_ebtables
        sudo ebtables -A INPUT -i $MY_WLAN -p 0x8930 -j ACCEPT
        sudo ebtables -A INPUT -i $MY_WLAN -p 0x0806 -j ACCEPT
        sudo ebtables -A INPUT -i $MY_WLAN -p 0x0800 -j ACCEPT
        sudo ebtables -A INPUT -i $MY_WLAN -s $DRONE11_WLAN0 -j ACCEPT
        sudo ebtables -A INPUT -i $MY_WLAN -s ff:ff:ff:ff:ff:ff -j ACCEPT
        sudo ebtables -A INPUT -i $MY_WLAN -j DROP
        echo "drone-10: Done"
        ;;
    11)
        echo "=== drone-11: Allow all (gateway) ==="
        flush_ebtables
        sudo ebtables -A INPUT -i bat0 -j ACCEPT
        sudo ebtables -A INPUT -i $MY_WLAN -j ACCEPT
        echo "drone-11: Done"
        ;;
    16)
        echo "=== drone-16: VXLAN mode ==="
        flush_ebtables
        sudo ebtables -A INPUT -i $MY_WLAN -j ACCEPT
        echo "drone-16: Done"
        ;;
    *)
        echo "Unknown node"
        ;;
esac

echo ""
echo "=== Current ebtables rules ==="
sudo ebtables -L INPUT 2>/dev/null || echo "No rules"
