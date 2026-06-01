#!/usr/bin/env bash
# 04_start.sh - 執行 start（A=batman_setup.sh / B=mesh_rejoin.sh）
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/config.sh"

METHOD="${1:?用法: $0 <A|B>}"
NODE="${2:-$RELAY}"

START_CMD=$(get_start_cmd)
echo "Start $NODE (method $METHOD)..."
ssh_cmd "$NODE" "$START_CMD"
echo "done"
