#!/bin/bash
#
# TC-07: Long-run 80MHz Transmission (1 hour)
# Monitors throughput stability over time
#
set -e
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RESULTS_DIR="${1:-${SCRIPT_DIR}/results/$(date +%Y%m%d_%H%M%S)}"
mkdir -p "$RESULTS_DIR"
DRONE5="k200@10.101.129.5"
DRONE16="k200@10.101.129.16"
IP_5="10.0.0.5"
REMOTE_SCRIPT="/home/k200/scripts/batman_setup.sh"
DURATION=3600  # 1 hour
SAMPLE_INTERVAL=30

echo "=== Long-run 80MHz Test (${DURATION}s) ==="

# Ensure 80MHz
ssh -o StrictHostKeyChecking=no "$DRONE5" "sudo ${REMOTE_SCRIPT} set-bw 80" >/dev/null &
ssh -o StrictHostKeyChecking=no "$DRONE16" "sudo ${REMOTE_SCRIPT} set-bw 80" >/dev/null &
wait
sleep 5

# Start iperf3 server
ssh -o StrictHostKeyChecking=no "$DRONE5" "pkill -f iperf3 2>/dev/null; sleep 1; iperf3 -s -B $IP_5 -D" >/dev/null
sleep 2

# Start client with --interval to get periodic reports
echo "Starting iperf3 client on drone-16 (${DURATION}s)..."
ssh -o StrictHostKeyChecking=no "$DRONE16" "iperf3 -c $IP_5 -t $DURATION -P 1 --interval ${SAMPLE_INTERVAL} > ${RESULTS_DIR}/longrun_full.log 2>&1" &
IPERF_PID=$!

# Monitor: every 30s capture system stats
echo "Monitoring system stats every ${SAMPLE_INTERVAL}s..."
SECONDS=0
while [ $SECONDS -lt $DURATION ]; do
    sleep $SAMPLE_INTERVAL
    if ! kill -0 $IPERF_PID 2>/dev/null; then
        echo "iperf3 finished early at ${SECONDS}s"
        break
    fi
    
    TS=$(date +%s)
    # Collect interface stats
    ssh -o StrictHostKeyChecking=no "$DRONE5" "cat /sys/class/net/bat0/statistics" > "${RESULTS_DIR}/stats_bat0_${TS}.txt" 2>/dev/null || true
    ssh -o StrictHostKeyChecking=no "$DRONE5" "cat /sys/class/net/mesh0/statistics" > "${RESULTS_DIR}/stats_mesh0_${TS}.txt" 2>/dev/null || true
    
    # Recent iperf interval
    if [ -f "${RESULTS_DIR}/longrun_full.log" ]; then
        tail -3 "${RESULTS_DIR}/longrun_full.log" | grep -E 'Mbits|sender' | head -1
    fi
done

# Wait for iperf to finish
wait $IPERF_PID 2>/dev/null
ssh -o StrictHostKeyChecking=no "$DRONE5" "pkill -f iperf3 2>/dev/null" >/dev/null

echo ""
echo "Long-run test complete. Parsing results..."
# Extract throughput per interval from log
grep 'Mbits\/sec' "${RESULTS_DIR}/longrun_full.log" | awk '{print $4" "$7}' > "${RESULTS_DIR}/throughput_timeline.txt" 2>/dev/null || true

echo "Throughput timeline (Mbps):"
cat "${RESULTS_DIR}/throughput_timeline.txt" | tail -10

# Summary stats
if [ -f "${RESULTS_DIR}/throughput_timeline.txt" ]; then
    AVG=$(awk '{sum+=$1}END{printf "%.1f", sum/NR}' "${RESULTS_DIR}/throughput_timeline.txt")
    MAX=$(awk '{if($1>max)max=$1}END{print max}' "${RESULTS_DIR}/throughput_timeline.txt")
    MIN=$(awk '{if(min==""||$1<min)min=$1}END{print min}' "${RESULTS_DIR}/throughput_timeline.txt")
    echo "Avg: ${AVG} Mbps, Max: ${MAX} Mbps, Min: ${MIN} Mbps"
fi

# Restore
ssh -o StrictHostKeyChecking=no "$DRONE5" "sudo ${REMOTE_SCRIPT} restore" >/dev/null 2>&1 &
ssh -o StrictHostKeyChecking=no "$DRONE16" "sudo ${REMOTE_SCRIPT} restore" >/dev/null 2>&1 &
wait

echo "Results saved to: $RESULTS_DIR"
