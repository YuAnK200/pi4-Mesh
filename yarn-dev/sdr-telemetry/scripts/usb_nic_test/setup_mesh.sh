#!/usr/bin/env bash
# setup_mesh.sh - 切換 mesh 介面 (wlan0 或 wlan2)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/config.sh"

CONFIG="${1:?用法: $0 <A-wlan0|B-wlan2>}"

echo "=== 切換 Mesh 介面: $CONFIG ==="

# 清理並設置單一節點
setup_node() {
    local node_ip="$1"
    local iface="$2"
    local node_name="$3"
    
    echo "  設置 $node_name ($node_ip) 使用 $iface..."
    
    # 清理現有 batman
    ssh_cmd "$node_ip" "sudo ip link set bat0 down 2>/dev/null; sudo batctl if del wlan0 2>/dev/null; sudo batctl if del wlan1 2>/dev/null; sudo batctl if del wlan2 2>/dev/null; sudo ip link del bat0 2>/dev/null; sudo iw dev wlan0 ibss leave 2>/dev/null; sudo iw dev wlan1 ibss leave 2>/dev/null; sudo iw dev wlan2 ibss leave 2>/dev/null; sudo ip link set wlan0 down 2>/dev/null; sudo ip link set wlan1 down 2>/dev/null; sudo ip link set wlan2 down 2>/dev/null" || true
    
    sleep 1
    
    # 載入 batman-adv
    ssh_cmd "$node_ip" "sudo modprobe batman-adv 2>/dev/null" || true
    
    # 設置介面
    ssh_cmd "$node_ip" "sudo ip link set $iface down; sudo iw reg set TW 2>/dev/null; sudo iw dev $iface set type ibss; sudo ip link set $iface up; sudo iw dev $iface ibss join $ESSID $FREQ fixed-freq" || true
    
    sleep 2
    
    # 建立 bat0
    ssh_cmd "$node_ip" "sudo ip link add name bat0 type batadv; sudo batctl if add $iface; sudo ip link set bat0 up" || true
    
    # 設定 IP
    local bat_ip=$(get_bat_ip "$node_ip")
    ssh_cmd "$node_ip" "sudo ip addr add ${bat_ip}/24 dev bat0 2>/dev/null" || true
    
    echo "    ✓ $node_name 使用 $iface"
}

case "$CONFIG" in
    A-wlan0)
        echo "使用內建 Broadcom wlan0"
        setup_node "$SRC" "$IFACE_A_SRC" "drone-15"
        setup_node "$RELAY" "$IFACE_A_RELAY" "drone-11"
        setup_node "$DST" "$IFACE_A_DST" "drone-16"
        ;;
    B-wlan2)
        echo "使用 USB MediaTek MT7921U wlan2"
        setup_node "$SRC" "$IFACE_B_SRC" "drone-15"
        setup_node "$RELAY" "$IFACE_B_RELAY" "drone-11"
        setup_node "$DST" "$IFACE_B_DST" "drone-16"
        ;;
    *)
        echo "未知配置: $CONFIG"
        echo "可用: A-wlan0, B-wlan2"
        exit 1
        ;;
esac

# 等待穩定
echo ""
echo "等待 mesh 穩定 (10s)..."
sleep 10

# 驗證連通
echo ""
echo "=== 驗證連通 ==="
for node_ip in $SRC $RELAY $DST; do
    bat_ip=$(get_bat_ip "$node_ip")
    echo -n "  $node_ip → $bat_ip: "
    if ssh_cmd "$node_ip" "ping -c 2 -W 2 $bat_ip" | grep -q "received"; then
        echo "✓"
    else
        echo "✗ (等待...)"
        sleep 5
        if ssh_cmd "$node_ip" "ping -c 2 -W 2 $bat_ip" | grep -q "received"; then
            echo "    ✓ 恢復"
        else
            echo "    ✗ 失敗"
        fi
    fi
done

# 驗證 2-hop 路徑
echo ""
echo "=== 驗證路由 ==="
TR=$(ssh_cmd "$SRC" "sudo batctl tr $DST_BAT" 2>/dev/null || echo "")
if [ -n "$TR" ]; then
    echo "$TR"
    HOPS=$(echo "$TR" | grep -c "^[[:space:]]*[0-9]:" || true)
    echo "路徑: ${HOPS} hop"
else
    echo "⚠️  無法取得 traceroute"
fi

echo ""
echo "=== Mesh 介面切換完成: $CONFIG ==="
