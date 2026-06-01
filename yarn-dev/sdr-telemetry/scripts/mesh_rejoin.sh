#!/bin/bash
# mesh_rejoin.sh - mesh rejoin script (v2)
# 用 batctl if del/add 保留 bat0 介面，不重置 OGM sequence counter
#
# 用法:
#   sudo ./mesh_rejoin.sh stop     # 移除 wlan0 from bat0（保留 bat0）
#   sudo ./mesh_rejoin.sh start    # 重新加入 wlan0 to bat0
#   sudo ./mesh_rejoin.sh status   # 檢查狀態

set -e

INTERFACE="wlan0"

get_batman_ip() {
    ip addr show bat0 2>/dev/null | grep 'inet ' | awk '{print $2}' | cut -d/ -f1
}

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
BATMAN_SETUP="$SCRIPT_DIR/batman_setup.sh"

case "${1:-status}" in
    stop)
        echo "=== mesh_rejoin: STOP ==="
        BATMAN_IP=$(get_batman_ip)

        if ! ip link show bat0 &>/dev/null; then
            echo "bat0 不存在，無需 stop"
            exit 0
        fi

        # 移除 IP
        if [ -n "$BATMAN_IP" ]; then
            ip addr del "$BATMAN_IP/24" dev bat0 2>/dev/null || true
        fi

        # 移除 wlan0 from bat0（保留 bat0 介面，sequence counter 不重置）
        batctl -m bat0 if del "$INTERFACE" 2>/dev/null || true

        # 讓 bat0 進入 down 狀態
        ip link set bat0 down

        echo "✓ wlan0 已從 bat0 移除，bat0 介面保留（sequence 保留）"
        ;;

    start)
        echo "=== mesh_rejoin: START ==="

        if ! ip link show "$INTERFACE" &>/dev/null; then
            echo "錯誤: $INTERFACE 不存在"
            exit 1
        fi

        # 確認 bat0 存在（如果不存在，需要第一次建立）
        if ! ip link show bat0 &>/dev/null; then
            echo "bat0 不存在，首次建立..."
            if ! lsmod | grep -q "batman_adv"; then
                modprobe batman-adv
            fi
            if [ -f "$BATMAN_SETUP" ]; then
                BATMAN_IP=$(grep 'BATMAN_IP=' "$BATMAN_SETUP" | head -1 | cut -d'"' -f2)
            fi
            if [ -z "$BATMAN_IP" ]; then
                echo "錯誤: 無法取得 BATMAN_IP"
                exit 1
            fi
            ip link add name bat0 address "02:00:00:00:$(printf '00:%02x' $(echo $BATMAN_IP | awk -F. '{print $NF}'))" type batadv
        fi

        # 重新加入 wlan0 to bat0
        batctl -m bat0 if add "$INTERFACE" 2>/dev/null || true
        ip link set bat0 up

        # 設定 IP
        BATMAN_IP=$(grep 'BATMAN_IP=' "$BATMAN_SETUP" 2>/dev/null | head -1 | cut -d'"' -f2)
        if [ -n "$BATMAN_IP" ]; then
            ip addr add "$BATMAN_IP/24" dev bat0 2>/dev/null || true
        fi

        echo "✓ wlan0 已加入 bat0，bat0 介面保持（sequence 保留）"
        ;;

    status)
        echo "=== mesh_rejoin: STATUS ==="
        echo ""
        echo "wlan0: $(ip link show $INTERFACE 2>/dev/null | grep -o 'state [A-Z]*' || echo '不存在')"
        echo "bat0:  $(ip link show bat0 2>/dev/null | grep -o 'state [A-Z]*' || echo '不存在')"
        echo "bat0 in batman: $(batctl -m bat0 if 2>/dev/null || echo '無')"

        if ip link show bat0 &>/dev/null; then
            echo "bat0 MAC: $(cat /sys/class/net/bat0/address 2>/dev/null)"
            echo "bat0 IP:  $(get_batman_ip || echo '無')"
            echo ""
            echo "Batman neighbors:"
            batctl -m bat0 o 2>/dev/null || echo "  無"
        fi
        ;;

    *)
        echo "用法: $0 {stop|start|status}"
        exit 1
        ;;
esac
