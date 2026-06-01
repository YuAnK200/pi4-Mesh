#!/usr/bin/env bash
# 05_run_test.sh - 執行單次測試（tcpdump + ping + stop/start）
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/config.sh"

METHOD="${1:?用法: $0 <A|B> [run_num]}"
RUN_NUM="${2:-1}"

METHOD_NAME=$(get_method_name)
STOP_CMD=$(get_stop_cmd)
START_CMD=$(get_start_cmd)
PREFIX="${OUTDIR}/${METHOD_NAME}_${RUN_NUM}"

echo "=== 測試 ${METHOD_NAME} Run ${RUN_NUM} ==="

# 1. 清理
ssh_cmd "$SRC" "pkill -9 ping; sudo pkill -9 tcpdump" || true
ssh_cmd "$DST" "sudo pkill -9 iperf3" || true
sleep 2

# 1.5 確認 mesh 連通
if ! ssh_cmd "$SRC" "ping -c 1 -W 2 $DST_BAT" | grep -q "1 received"; then
    echo "  ❌ mesh 未連通，嘗試等待..."
    sleep 5
    if ! ssh_cmd "$SRC" "ping -c 1 -W 2 $DST_BAT" | grep -q "1 received"; then
        echo "  ❌ mesh 異常"
        echo "MESH_DOWN"
        exit 1
    fi
fi

# 2. 啟動 tcpdump
ssh_cmd "$SRC" "mkdir -p $OUTDIR"
ssh_cmd "$SRC" "sudo tcpdump -i wlan0 -n -w ${PREFIX}_wlan0.pcap 'ether proto 0x4305 or arp or icmp' > /dev/null 2>&1 &"
ssh_cmd "$SRC" "sudo tcpdump -i bat0 -n -w ${PREFIX}_bat0.pcap 'arp or icmp' > /dev/null 2>&1 &"

# 3. 啟動 ping
ssh_cmd "$SRC" "nohup ping -D -O -i $PING_INTERVAL -W 1 $DST_BAT > ${PREFIX}_ping.log 2>&1 &"

# 4. Baseline
echo "  baseline ${BASELINE_WAIT}s..."
sleep "$BASELINE_WAIT"

# 確認 ping 有在運作
PING_CNT=$(ssh_cmd "$SRC" "grep 'bytes from' ${PREFIX}_ping.log | wc -l")
if [ "$PING_CNT" -lt 5 ]; then
    echo "  ❌ ping 未運作（$PING_CNT pings）"
    ssh_cmd "$SRC" "sudo pkill -2 tcpdump; sudo pkill -2 tcpdump; pkill -9 ping" || true
    echo "MESH_DOWN"
    exit 1
fi
echo "  baseline: $PING_CNT pings OK"

# 5. Stop
echo "  stop..."
ssh_cmd "$RELAY" "$STOP_CMD" > /dev/null
sleep "$STOP_WAIT"

# 6. Start（記錄 T_batman_up）
echo "  start..."
T_UP=$(date +%s.%N)
ssh_cmd "$RELAY" "$START_CMD" > /dev/null

# 7. Recovery wait
echo "  recovery wait ${RECOVERY_WAIT}s..."
sleep "$RECOVERY_WAIT"

# 8. 停止 tcpdump + ping
ssh_cmd "$SRC" "sudo pkill -2 tcpdump; sudo pkill -2 tcpdump; pkill -9 ping" || true
sleep 1

# 9. 複製檔案到本地
scp -q -o StrictHostKeyChecking=no "$SRC:${PREFIX}_wlan0.pcap" "$PREFIX"_wlan0.pcap 2>/dev/null || true
scp -q -o StrictHostKeyChecking=no "$SRC:${PREFIX}_bat0.pcap" "$PREFIX"_bat0.pcap 2>/dev/null || true
scp -q -o StrictHostKeyChecking=no "$SRC:${PREFIX}_ping.log" "$PREFIX"_ping.log 2>/dev/null || true

# 10. 計算 recovery
FIRST_PING=$(grep 'bytes from' "$PREFIX"_ping.log 2>/dev/null | awk -F'[][]' -v t="$T_UP" '{if ($2 > t) print $2; exit}')
if [ -n "$FIRST_PING" ]; then
    REC=$(python3 -c "print(f'{$FIRST_PING - $T_UP:.2f}')")
else
    # Gap-based fallback
    REC=$(grep 'bytes from' "$PREFIX"_ping.log 2>/dev/null | awk -F'[][]' '{print $2}' | python3 -c "
import sys
ts = [float(x.strip()) for x in sys.stdin if x.strip()]
if len(ts) < 2: print('X'); sys.exit()
max_gap = 0
for i in range(1, len(ts)):
    gap = ts[i] - ts[i-1]
    if gap > max_gap:
        max_gap = gap
        gap_end = ts[i]
        gap_start = ts[i-1]
t_up = float('$T_UP')
rec = gap_end - t_up
if rec < 0: rec = 0
print(f'{rec:.2f}')
" 2>/dev/null || echo "X")
fi

echo "  T_batman_up=$T_UP"
echo "  RECOVERY=$REC"
echo "  FILES: ${PREFIX}_*.pcap ${PREFIX}_ping.log"
