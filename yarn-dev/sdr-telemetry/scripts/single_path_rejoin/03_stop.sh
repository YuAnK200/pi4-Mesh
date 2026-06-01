#!/usr/bin/env bash
# 03_stop.sh - 執行 stop（A=batman_setup.sh / B=mesh_rejoin.sh）
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/config.sh"

METHOD="${1:?用法: $0 <A|B>}"
NODE="${2:-$RELAY}"   # 預設操作 relay（drone-11），也可指定 DST（drone-16）

STOP_CMD=$(get_stop_cmd)
echo "Stop $NODE (method $METHOD)..."
ssh_cmd "$NODE" "$STOP_CMD"
echo "done"
