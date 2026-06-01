#!/usr/bin/env bash
# config.sh - 共用設定（所有 script source 這個檔案）

# === 節點 ===
SRC="10.101.129.15"          # drone-15 (source)
RELAY="10.101.129.11"        # drone-11 (relay, 被測節點)
DST="10.101.129.16"          # drone-16 (destination)
NODES="$SRC $RELAY $DST"

DST_BAT="10.0.0.16"          # drone-16 的 batman IP

# === 參數 ===
OGM_INTERVAL=200             # ms
HOP_PENALTY=30
PING_INTERVAL=0.2            # 秒
BASELINE_WAIT=5              # 秒（stop 前等待）
STOP_WAIT=5                  # 秒（stop 後等待）
RECOVERY_WAIT=12             # 秒（start 後等待）
STABILIZE_WAIT=15            # 秒（環境建置後等待穩定）
RUNS=3                       # 每種方法跑幾次

# === 輸出目錄 ===
OUTDIR="/tmp/single_path_rejoin"
mkdir -p "$OUTDIR"

# === Script 路徑 ===
BATMAN_SETUP="/home/k200/scripts/batman_setup.sh"
MESH_REJOIN="/home/k200/scripts/mesh_rejoin.sh"

# === 函數 ===
ssh_cmd() {
    local host="$1"; shift
    ssh -o ConnectTimeout=5 -o StrictHostKeyChecking=no "$host" "$@" 2>/dev/null
}

# 方法選擇
get_stop_cmd() {
    case "$METHOD" in
        A) echo "sudo $BATMAN_SETUP stop" ;;
        B) echo "sudo $MESH_REJOIN stop" ;;
        *) echo "未知方法: $METHOD"; exit 1 ;;
    esac
}

get_start_cmd() {
    case "$METHOD" in
        A) echo "sudo $BATMAN_SETUP start && sudo batctl it $OGM_INTERVAL" ;;
        B) echo "sudo $MESH_REJOIN start && sudo batctl it $OGM_INTERVAL" ;;
        *) echo "未知方法: $METHOD"; exit 1 ;;
    esac
}

get_method_name() {
    case "$METHOD" in
        A) echo "batman_setup" ;;
        B) echo "mesh_rejoin" ;;
        *) echo "unknown" ;;
    esac
}
