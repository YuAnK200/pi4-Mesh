#!/bin/bash
#
# TC-06: UDP Stress Test
# iperf3 -u -b <target> -l 1472
#
set -e
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RESULTS_DIR="${1:-${SCRIPT_DIR}/results/$(date +%Y%m%d_%H%M%S)}"
mkdir -p "$RESULTS_DIR"
DRONE5="k200@10.101.129.5"
DRONE16="k200@10.101.129.16"
IP_5="10.0.0.5"
REMOTE_SCRIPT="/home/k200/scripts/batman_setup.sh"
DURATION=15

# 80MHz
ssh -o StrictHostKeyChecking=no "$DRONE5" "sudo ${REMOTE_SCRIPT} set-bw 80" >/dev/null &
ssh -o StrictHostKeyChecking=no "$DRONE16" "sudo ${REMOTE_SCRIPT} set-bw 80" >/dev/null &
wait
sleep 5

CSV="${RESULTS_DIR}/tc06_udp.csv"
echo "Target_Mbps,Actual_Mbps,Loss_pct,Jitter_ms,Notes" > "$CSV"

for TARGET in 200 500 800; do
    echo "=== UDP target: ${TARGET}Mbps ==="
    ssh -o StrictHostKeyChecking=no "$DRONE5" "pkill -f iperf3 2>/dev/null; sleep 1; iperf3 -s -B $IP_5 -D" >/dev/null
    sleep 2
    RAW=$(ssh -o StrictHostKeyChecking=no "$DRONE16" "iperf3 -c $IP_5 -u -b ${TARGET}M -l 1472 -t $DURATION 2>&1")
    echo "$RAW" | sed 's/^\[[^]]*\] *//' | tee "${RESULTS_DIR}/udp_${TARGET}M.log"
    
    # Parse receiver summary line
    LINE=$(echo "$RAW" | sed 's/^\[[^]]*\] *//' | grep -E 'receiver' | tail -1)
    ACTUAL=$(echo "$LINE" | awk '{print $5}')
    LOSS=$(echo "$LINE" | awk '{print $7}' | tr -d '%')
    JITTER=$(echo "$LINE" | awk '{print $9}')
    
    echo "${TARGET},${ACTUAL},${LOSS},${JITTER}," >> "$CSV"
    echo "Actual: ${ACTUAL} Mbps, loss: ${LOSS}%, jitter: ${JITTER} ms"
done

ssh -o StrictHostKeyChecking=no "$DRONE5" "pkill -f iperf3 2>/dev/null" >/dev/null
echo ""
echo "=== UDP Stress Summary ==="
column -t -s, "$CSV" | tail -n +2
