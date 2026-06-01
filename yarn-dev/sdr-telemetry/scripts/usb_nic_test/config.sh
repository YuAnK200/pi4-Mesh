#!/usr/bin/env bash
# config.sh - USB NIC test 共用設定

# === 節點 ===
SRC="10.101.129.15"          # drone-15
RELAY="10.101.129.11"        # drone-11
DST="10.101.129.16"          # drone-16
NODES="$SRC $RELAY $DST"

SRC_BAT="10.0.0.15"
RELAY_BAT="10.0.0.11"
DST_BAT="10.0.0.16"

# === 無線介面 (udev 固定命名) ===
# 所有節點一致:
#   wlan0 = Broadcom BCM4345 (內建, SDIO)
#   wlan1 = Intel (不支援 ad-hoc, 不用)
#   wlan2 = MediaTek MT7921U (USB)
#
# drone-11 只有 wlan0 (Broadcom), 沒有 USB 網卡

# Config A: 內建 Broadcom (wlan0)
IFACE_A_SRC="wlan0"
IFACE_A_RELAY="wlan0"
IFACE_A_DST="wlan0"

# Config B: USB MediaTek MT7921U (wlan2)
IFACE_B_SRC="wlan2"
IFACE_B_RELAY="wlan0"    # drone-11 沒有 USB，用 wlan0
IFACE_B_DST="wlan2"

# === 測試參數 ===
PING_COUNT=100
PING_INTERVAL=0.1
IPERF_DURATION=30
IPERF_PORT=5201
ROUNDS=5

# === 頻率設定 ===
FREQ="5745"
ESSID="batman-net"
CHANNEL="149"

# === 輸出目錄 ===
OUTDIR="/tmp/usb_nic_test_$(date +%Y%m%d_%H%M%S)"
mkdir -p "$OUTDIR"

# === 函數 ===
ssh_cmd() {
    local host="$1"; shift
    ssh -o ConnectTimeout=5 -o StrictHostKeyChecking=no "$host" "$@" 2>/dev/null
}

# 獲取節點對應的 mesh 介面
get_iface() {
    local config="$1"
    local node="$2"
    case "$config" in
        A-wlan0)
            case "$node" in
                $SRC) echo "$IFACE_A_SRC" ;;
                $RELAY) echo "$IFACE_A_RELAY" ;;
                $DST) echo "$IFACE_A_DST" ;;
            esac
            ;;
        B-wlan2)
            case "$node" in
                $SRC) echo "$IFACE_B_SRC" ;;
                $RELAY) echo "$IFACE_B_RELAY" ;;
                $DST) echo "$IFACE_B_DST" ;;
            esac
            ;;
    esac
}

# 獲取 batman IP
get_bat_ip() {
    local node="$1"
    case "$node" in
        $SRC) echo "$SRC_BAT" ;;
        $RELAY) echo "$RELAY_BAT" ;;
        $DST) echo "$DST_BAT" ;;
    esac
}

# 獲取管理 IP (用於 SSH)
get_mgmt_ip() {
    echo "$1"
}
