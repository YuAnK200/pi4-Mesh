#!/bin/bash

# MAC addresses
DRONE5_WLAN0="2c:cf:67:ec:9b:5c"
DRONE10_WLAN0="e4:5f:01:f4:a2:74"
DRONE11_WLAN0="e4:5f:01:f4:a2:40"
DRONE16_WLAN0="2c:cf:67:de:45:74"

# Get this node's IP
MY_IP=$(hostname -I | awk '{print $1}' | cut -d. -f4)

echo "Setting up mesh neighbor restrictions on $(hostname) (IP ending: $MY_IP)"

case $MY_IP in
    5)
        echo "=== drone-5: Only connect to drone-10 ==="
        # Disable automatic mesh neighbor discovery
        sudo batctl -m bat0 hard_iface wlan0 mesh_iface no
        # Clear existing neighbors
        sudo batctl -m bat0 neighbors del $DRONE10_WLAN0 wlan0 2>/dev/null
        # Add static neighbor (drone-10)
        sudo batctl -m bat0 neighbors add $DRONE10_WLAN0 wlan0
        echo "drone-5 configured: only neighbor -> drone-10 ($DRONE10_WLAN0)"
        ;;
    10)
        echo "=== drone-10: Only connect to drone-11 ==="
        sudo batctl -m bat0 hard_iface wlan0 mesh_iface no
        sudo batctl -m bat0 neighbors del $DRONE11_WLAN0 wlan0 2>/dev/null
        sudo batctl -m bat0 neighbors add $DRONE11_WLAN0 wlan0
        echo "drone-10 configured: only neighbor -> drone-11 ($DRONE11_WLAN0)"
        ;;
    11)
        echo "=== drone-11: Connect to local gateway ==="
        # drone-11 可以直接連到 local
        sudo batctl -m bat0 hard_iface wlan0 mesh_iface no
        # 讓 batman 自動發現 local
        sudo batctl -m bat0 hard_iface wlan0 mesh_iface yes
        echo "drone-11 configured: auto mesh to local"
        ;;
    16)
        echo "=== drone-16: Use VXLAN - restrict to drone-5 ==="
        # drone-16 通過 vxlan0 連接，vxlan0 應該只連到 drone-5
        # 檢查 vxlan0 狀態
        sudo ip link show vxlan0 2>/dev/null || echo "Warning: vxlan0 not found"
        # 禁用 wlan0 mesh（如果有）
        sudo batctl -m bat0 hard_iface wlan0 mesh_iface no 2>/dev/null
        echo "drone-16 configured: VXLAN tunnel should connect to drone-5"
        ;;
    *)
        echo "Unknown node, skipping..."
        ;;
esac

echo ""
echo "=== Current neighbors ==="
sudo batctl -m bat0 neighbors 2>/dev/null || echo "No neighbors configured"
