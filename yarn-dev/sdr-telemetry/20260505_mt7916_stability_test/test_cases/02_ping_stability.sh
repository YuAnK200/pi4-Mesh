#!/bin/bash
#
# TC-02: Ping Stability (1000 pings)
#
set -e
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RESULTS_DIR="${1:-${SCRIPT_DIR}/results/$(date +%Y%m%d_%H%M%S)}"
mkdir -p "$RESULTS_DIR"
DRONE5="k200@10.101.129.5"
DRONE16="k200@10.101.129.16"
IP_5="10.0.0.5"
IP_16="10.0.0.16"

echo "Starting ping stability test (1000 pings each direction)..."
ssh -o StrictHostKeyChecking=no "$DRONE5" "ping -i 0.2 -c 1000 $IP_16" > "${RESULTS_DIR}/ping_5_to_16.log" 2>&1 &
PID1=$!
ssh -o StrictHostKeyChecking=no "$DRONE16" "ping -i 0.2 -c 1000 $IP_5" > "${RESULTS_DIR}/ping_16_to_5.log" 2>&1 &
PID2=$!
wait $PID1 $PID2

# Extract stats
echo "Direction,Min,Avg,Max,StdDev,Loss%" > "${RESULTS_DIR}/ping_summary.csv"
for dir in 5_to_16 16_to_5; do
    LOG="${RESULTS_DIR}/ping_${dir}.log"
    STAT=$(tail -1 "$LOG" | grep -oP '=\s*\K.*')
    # Format: min/avg/max/mdev = x/x/x/x
    MIN=$(echo "$STAT" | awk -F/ '{print $1}')
    AVG=$(echo "$STAT" | awk -F/ '{print $2}')
    MAX=$(echo "$STAT" | awk -F/ '{print $3}')
    MDEV=$(echo "$STAT" | awk -F/ '{print $4}')
    LOSS=$(grep -oP '\d+% packet loss' "$LOG" | tail -1 | grep -oP '\d+')
    [ -z "$LOSS" ] && LOSS=0
    echo "${dir},${MIN},${AVG},${MAX},${MDEV},${LOSS}" >> "${RESULTS_DIR}/ping_summary.csv"
done

echo "Ping test complete. Summary:"
column -t -s, "${RESULTS_DIR}/ping_summary.csv" | tail -n +2
