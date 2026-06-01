#!/bin/bash
#
# TC-03: Service Restart Recovery
# Restart batman service N times, measure recovery time
#
set -e
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RESULTS_DIR="${1:-${SCRIPT_DIR}/results/$(date +%Y%m%d_%H%M%S)}"
mkdir -p "$RESULTS_DIR"
DRONE5="k200@10.101.129.5"
DRONE16="k200@10.101.129.16"
IP_16="10.0.0.16"
REPEAT=${1:-10}

echo "Restart recovery test: ${REPEAT} cycles"
CSV="${RESULTS_DIR}/tc03_restart.csv"
echo "Cycle,RecoveryTime_s,Success" > "$CSV"

for i in $(seq 1 $REPEAT); do
    echo -n "Cycle $i: restarting... "
    ssh -o StrictHostKeyChecking=no "$DRONE5" "sudo systemctl restart batman" >/dev/null &
    ssh -o StrictHostKeyChecking=no "$DRONE16" "sudo systemctl restart batman" >/dev/null &
    wait
    
    START=$(date +%s)
    SUCCESS=0
    for attempt in $(seq 1 30); do
        if ssh -o StrictHostKeyChecking=no "$DRONE5" "ping -c1 -W1 $IP_16" >/dev/null 2>&1; then
            SUCCESS=1
            break
        fi
        sleep 1
    done
    END=$(date +%s)
    ELAPSED=$((END-START))
    
    if [ $SUCCESS -eq 1 ]; then
        echo "OK (${ELAPSED}s)"
        echo "${i},${ELAPSED},OK" >> "$CSV"
    else
        echo "FAIL"
        echo "${i},${ELAPSED},FAIL" >> "$CSV"
    fi
done

echo ""
echo "=== Restart Recovery Summary ==="
column -t -s, "$CSV" | tail -n +2
AVG=$(awk -F, 'NR>1{sum+=$2}END{printf "%.1f",sum/(NR-1)}' "$CSV")
echo "Average recovery: ${AVG}s"
