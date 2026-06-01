#!/usr/bin/env bash
# 02_verify_env.sh - 驗證測試環境
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/config.sh"

PASS=0
FAIL=0

check() {
    local desc="$1"
    local result="$2"
    if [ "$result" = "PASS" ]; then
        echo "  ✅ $desc"
        PASS=$((PASS+1))
    else
        echo "  ❌ $desc"
        FAIL=$((FAIL+1))
    fi
}

echo "=== 驗證測試環境 ==="
echo ""

# 1. 節點連通
echo "1. 節點連通（management）"
for m in $NODES; do
    if ssh_cmd "$m" "echo ok" | grep -q "ok"; then
        check "$m management" "PASS"
    else
        check "$m management" "FAIL"
    fi
done

# 2. batman 連通
echo ""
echo "2. Batman 連通"
if ssh_cmd "$SRC" "ping -c 2 -W 2 $DST_BAT" | grep -q "2 received"; then
    check "ping $SRC → $DST_BAT" "PASS"
else
    check "ping $SRC → $DST_BAT" "FAIL"
fi

# 3. 2-hop 驗證
echo ""
echo "3. Traceroute（確認 2-hop）"
TR=$(ssh_cmd "$SRC" "sudo batctl tr $DST_BAT")
echo "  $TR" | sed 's/^/  /'
HOPS=$(echo "$TR" | grep -c "^[[:space:]]*[0-9]:" || true)
if [ "$HOPS" -eq 2 ]; then
    check "2-hop 路徑" "PASS"
else
    check "2-hop 路徑（實際 ${HOPS} hop）" "FAIL"
fi

# 4. OGM interval
echo ""
echo "4. OGM interval"
for m in $NODES; do
    val=$(ssh_cmd "$m" "sudo batctl it" 2>/dev/null || echo "?")
    if [ "$val" = "$OGM_INTERVAL" ]; then
        check "$m OGM=$val" "PASS"
    else
        check "$m OGM=$val（預期 $OGM_INTERVAL）" "FAIL"
    fi
done

# 5. hop_penalty
echo ""
echo "5. hop_penalty"
for m in $NODES; do
    val=$(ssh_cmd "$m" "sudo batctl -m bat0 hop_penalty" 2>/dev/null | tail -1 || echo "?")
    if [ "$val" = "$HOP_PENALTY" ]; then
        check "$m penalty=$val" "PASS"
    else
        check "$m penalty=$val（預期 $HOP_PENALTY）" "FAIL"
    fi
done

# 6. TC filter
echo ""
echo "6. TC filter（強制 2-hop）"
d15_blocks_d16=$(ssh_cmd "$SRC" "sudo tc filter show dev wlan0 ingress" | grep -c "2c:cf:67:de:45:74" || true)
d16_blocks_d15=$(ssh_cmd "$DST" "sudo tc filter show dev wlan0 ingress" | grep -c "2c:cf:67:de:47:e4" || true)
if [ "$d15_blocks_d16" -gt 0 ]; then
    check "drone-15 封鎖 drone-16" "PASS"
else
    check "drone-15 封鎖 drone-16" "FAIL"
fi
if [ "$d16_blocks_d15" -gt 0 ]; then
    check "drone-16 封鎖 drone-15" "PASS"
else
    check "drone-16 封鎖 drone-15" "FAIL"
fi

# 7. batman_setup.sh 和 mesh_rejoin.sh 存在
echo ""
echo "7. Script 檔案"
for m in $RELAY $DST; do
    if ssh_cmd "$m" "test -f $BATMAN_SETUP" ; then
        check "$m batman_setup.sh" "PASS"
    else
        check "$m batman_setup.sh" "FAIL"
    fi
    if ssh_cmd "$m" "test -f $MESH_REJOIN" ; then
        check "$m mesh_rejoin.sh" "PASS"
    else
        check "$m mesh_rejoin.sh" "FAIL"
    fi
done

echo ""
echo "=== 結果: $PASS PASS / $FAIL FAIL ==="
if [ "$FAIL" -gt 0 ]; then
    echo "有失敗項目，請修正後再測試"
    exit 1
fi
