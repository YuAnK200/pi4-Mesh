#!/usr/bin/env bash
# 01_setup_env.sh - 建立 single path rejoin 測試環境
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/config.sh"

echo "=== 建立測試環境 ==="

# 1. 清理所有節點
echo "1. 清理..."
for m in $NODES; do
    ssh_cmd "$m" "sudo pkill -9 iperf3; pkill -9 ping; sudo pkill -9 tcpdump; sudo ip link del bat0 2>/dev/null" || true
done

# 2. 建立 batman（使用 batman_setup.sh）
echo "2. 建立 batman..."
for m in $NODES; do
    ssh_cmd "$m" "sudo /home/k200/scripts/batman_setup.sh setup" | tail -1
done
sleep "$STABILIZE_WAIT"

# 3. 設定 OGM interval
echo "3. 設定 OGM=${OGM_INTERVAL}ms..."
for m in $NODES; do
    ssh_cmd "$m" "sudo batctl it $OGM_INTERVAL" || true
done

# 4. 設定 hop_penalty
echo "4. 設定 hop_penalty=${HOP_PENALTY}..."
for m in $NODES; do
    ssh_cmd "$m" "sudo batctl -m bat0 hop_penalty $HOP_PENALTY" 2>/dev/null || true
done

# 5. 驗證連通
echo "5. 驗證連通..."
sleep 3
if ssh_cmd "$SRC" "ping -c 3 -W 2 $DST_BAT" | grep -q "3 received"; then
    echo "   ✅ ping $SRC → $DST_BAT 正常"
else
    echo "   ❌ ping 失敗，等待更多時間..."
    sleep 10
    if ssh_cmd "$SRC" "ping -c 3 -W 2 $DST_BAT" | grep -q "received"; then
        echo "   ✅ ping 恢復"
    else
        echo "   ❌ ping 仍然失敗，請檢查節點"
        exit 1
    fi
fi

# 6. 驗證 2-hop
echo "6. 驗證 traceroute..."
TR=$(ssh_cmd "$SRC" "sudo batctl tr $DST_BAT")
echo "$TR"
HOPS=$(echo "$TR" | grep -c "^[[:space:]]*[0-9]:" || true)
if [ "$HOPS" -eq 2 ]; then
    echo "   ✅ 確認 2-hop 路徑"
else
    echo "   ⚠️  路徑為 ${HOPS} hop（預期 2），請檢查 TC filter"
fi

echo ""
echo "環境建置完成"
