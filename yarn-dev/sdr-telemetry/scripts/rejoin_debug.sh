#!/usr/bin/env bash
# rejoin_debug.sh
# 找出影響 rejoin recovery 的因素
#
# 用法:
#   ./rejoin_debug.sh                     # 預設：只測基本 stop/start
#   ./rejoin_debug.sh --with-iperf        # 加上 iperf
#   ./rejoin_debug.sh --with-tcpdump      # 加上 tcpdump
#   ./rejoin_debug.sh --with-all          # iperf + tcpdump (模擬 test_runner)
#   ./rejoin_debug.sh --baseline 3        # 改 baseline 等待時間
#   ./rejoin_debug.sh --reset             # 先重置 mesh

set -euo pipefail

DRONE15="10.101.129.15"
DRONE11="10.101.129.11"
DRONE16="10.101.129.16"

# 預設值
RUNS=5
WITH_IPERF=false
WITH_TCPDUMP=false
BASELINE_WAIT=5
RECOVERY_WAIT=15
STOP_WAIT=5
DO_RESET=false
OGM=200
PENALTY=30

while [[ $# -gt 0 ]]; do
    case $1 in
        --runs) RUNS="$2"; shift 2 ;;
        --with-iperf) WITH_IPERF=true; shift ;;
        --with-tcpdump) WITH_TCPDUMP=true; shift ;;
        --with-all) WITH_IPERF=true; WITH_TCPDUMP=true; shift ;;
        --baseline) BASELINE_WAIT="$2"; shift 2 ;;
        --reset) DO_RESET=true; shift ;;
        *) echo "未知: $1"; exit 1 ;;
    esac
done

run_on() { ssh -o ConnectTimeout=5 -o StrictHostKeyChecking=no "$1" "${@:2}" 2>/dev/null; }

reset_mesh() {
    echo "重置 mesh..."
    for m in $DRONE15 $DRONE11 $DRONE16; do
        run_on "$m" "sudo pkill -9 iperf3; pkill -9 ping; sudo pkill -9 tcpdump; sudo ip link del bat0 2>/dev/null" || true
    done
    for m in $DRONE15 $DRONE11 $DRONE16; do
        run_on "$m" "sudo /home/k200/scripts/batman_setup.sh setup" | tail -1
        run_on "$m" "sudo batctl it $OGM; sudo batctl -m bat0 hop_penalty $PENALTY" 2>/dev/null || true
    done
    sleep 15
    if run_on "$DRONE15" "ping -c 2 -W 2 10.0.0.16" | grep -q "2 received"; then
        echo "✅ mesh 正常"
    else
        echo "❌ mesh 異常"; exit 1
    fi
}

# 環境描述
DESC="baseline"
$WITH_IPERF && DESC="${DESC}+iperf"
$WITH_TCPDUMP && DESC="${DESC}+tcpdump"

echo "=========================================="
echo "rejoin debug: $DESC"
echo "=========================================="
echo "runs=$RUNS  baseline=${BASELINE_WAIT}s  iperf=$WITH_IPERF  tcpdump=$WITH_TCPDUMP"
echo ""

if $DO_RESET; then reset_mesh; fi

CSV="/tmp/rejoin_debug_${DESC}.csv"
echo "run,recovery_s,gap_s,condition" > "$CSV"

for run in $(seq 1 "$RUNS"); do
    # 清理
    run_on "$DRONE15" "pkill -9 ping; sudo pkill -9 tcpdump; sudo pkill -9 iperf3" || true
    run_on "$DRONE16" "sudo pkill -9 iperf3" || true
    sleep 2

    # iperf
    if $WITH_IPERF; then
        run_on "$DRONE16" "iperf3 -s -D"
    fi

    # tcpdump
    if $WITH_TCPDUMP; then
        run_on "$DRONE15" "nohup sudo tcpdump -i bat0 -n -w /tmp/rejoin_debug_${run}.pcap 'arp or icmp' > /dev/null 2>&1 &"
    fi

    # ping
    LOG="/tmp/rejoin_debug_${run}.log"
    run_on "$DRONE15" "nohup ping -D -O -i 0.2 -W 1 10.0.0.16 > $LOG 2>&1 &"
    sleep "$BASELINE_WAIT"

    # 確認 ping
    cnt=$(run_on "$DRONE15" "grep 'bytes from' $LOG | wc -l")
    if [ "$cnt" -lt 5 ]; then
        echo "  Run $run: MESH_DOWN"
        echo "$run,MESH_DOWN,,$DESC" >> "$CSV"
        continue
    fi

    # Stop
    run_on "$DRONE11" "sudo /home/k200/scripts/batman_setup.sh stop" > /dev/null
    sleep "$STOP_WAIT"

    # Start
    run_on "$DRONE11" "sudo /home/k200/scripts/batman_setup.sh start && sudo batctl it $OGM && sudo batctl -m bat0 hop_penalty $PENALTY" > /dev/null
    sleep "$RECOVERY_WAIT"

    # 計算 recovery
    RESULT=$(run_on "$DRONE15" "cat $LOG" | grep 'bytes from' | awk -F'[][]' '{print $2}' | python3 -c "
import sys
ts = [float(x.strip()) for x in sys.stdin if x.strip()]
if len(ts) < 10:
    print('MESH_DOWN')
    sys.exit()
max_gap = 0
for i in range(1, len(ts)):
    gap = ts[i] - ts[i-1]
    if gap > max_gap:
        max_gap = gap
        gap_end = ts[i]
        gap_start = ts[i-1]
t_up = gap_start + $STOP_WAIT + 0.3
rec = gap_end - t_up
if rec < 0: rec = 0
print(f'{rec:.1f} {max_gap:.1f}')
" 2>/dev/null)

    REC=$(echo "$RESULT" | awk '{print $1}')
    GAP=$(echo "$RESULT" | awk '{print $2}')
    echo "  Run $run: recovery=${REC}s  gap=${GAP}s"
    echo "$run,$REC,$GAP,$DESC" >> "$CSV"

    # 清理 tcpdump
    if $WITH_TCPDUMP; then
        run_on "$DRONE15" "sudo pkill -2 tcpdump" || true
    fi

    sleep 5
done

# 清理
run_on "$DRONE15" "sudo pkill -9 tcpdump; pkill -9 ping; sudo pkill -9 iperf3" || true
run_on "$DRONE16" "sudo pkill -9 iperf3" || true

echo ""
echo "結果: $CSV"
