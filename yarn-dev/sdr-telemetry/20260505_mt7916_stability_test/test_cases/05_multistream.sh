#!/bin/bash
#
# TC-05: Multi-Stream Throughput
# Test parallel streams: -P 1,2,4,8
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

# Ensure 80MHz
ssh -o StrictHostKeyChecking=no "$DRONE5" "sudo ${REMOTE_SCRIPT} set-bw 80" >/dev/null &
ssh -o StrictHostKeyChecking=no "$DRONE16" "sudo ${REMOTE_SCRIPT} set-bw 80" >/dev/null &
wait
sleep 5

CSV="${RESULTS_DIR}/tc05_multistream.csv"
echo "Streams,Total_Mbps,PerStream_Avg_Mbps" > "$CSV"

for p in 1 2 4 8; do
    echo "=== Testing with -P $p streams ==="
    ssh -o StrictHostKeyChecking=no "$DRONE5" "pkill -f iperf3 2>/dev/null; sleep 1; iperf3 -s -B $IP_5 -D" >/dev/null
    sleep 2
    RAW=$(ssh -o StrictHostKeyChecking=no "$DRONE16" "iperf3 -c $IP_5 -t $DURATION -P $p 2>&1")
    echo "$RAW" | sed 's/^\[[^]]*\] *//' | tee "${RESULTS_DIR}/iperf_P${p}.log"
    
    # Sum of all receiver streams
    TOTAL=$(echo "$RAW" | sed 's/^\[[^]]*\] *//' | awk '/receiver/ && /Mbits/ {sum+=$6} END{printf "%.0f", sum+0}')
    AVG=$(echo "$RAW" | sed 's/^\[[^]]*\] *//' | awk '/receiver/ && /Mbits/ {count++} END{printf "%.1f", (count>0?sum/count:0)}')
    
    echo "${p},${TOTAL},${AVG}" >> "$CSV"
    echo "Total: ${TOTAL} Mbps (${p} streams, avg ${AVG} Mbps/stream)"
    
    ssh -o StrictHostKeyChecking=no "$DRONE5" "pkill -f iperf3 2>/dev/null" >/dev/null
done

echo ""
echo "=== Multi-Stream Summary ==="
column -t -s, "$CSV" | tail -n +2
