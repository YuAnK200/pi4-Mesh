#!/bin/bash
#
# TC-04: Bandwidth Switching Stability
# Cycle 20→40→80→40 × 3 times, measure throughput and ESTAB time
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
CYCLES=3

CSV="${RESULTS_DIR}/tc04_switching.csv"
echo "Cycle,Bandwidth,Throughput_Mbps,ESTAB_Time_s" > "$CSV"

for cycle in $(seq 1 $CYCLES); do
    for bw in 20 40 80 40; do
        echo "--- Cycle ${cycle}: ${bw}MHz ---"
        # Set BW
        ssh -o StrictHostKeyChecking=no "$DRONE5" "sudo ${REMOTE_SCRIPT} set-bw $bw" >/dev/null &
        ssh -o StrictHostKeyChecking=no "$DRONE16" "sudo ${REMOTE_SCRIPT} set-bw $bw" >/dev/null &
        wait
        sleep 3
        
        # Measure ESTAB time
        ESTAB_TIME=0
        for i in $(seq 1 20); do
            pl5=$(ssh -o StrictHostKeyChecking=no "$DRONE5" "iw dev mesh0 station dump 2>/dev/null | grep 'mesh plink' | awk '{print \$3}' | head -1")
            if [ "$pl5" = "ESTAB" ]; then ESTAB_TIME=$i; break; fi
            sleep 1
        done
        echo "ESTAB in ${ESTAB_TIME}s"
        
        # iperf
        ssh -o StrictHostKeyChecking=no "$DRONE5" "pkill -f iperf3 2>/dev/null; sleep 1; iperf3 -s -B $IP_5 -D" >/dev/null
        sleep 2
        RAW=$(ssh -o StrictHostKeyChecking=no "$DRONE16" "iperf3 -c $IP_5 -t $DURATION -P 1 2>&1")
        TCP_BW=$(echo "$RAW" | sed 's/^\[[^]]*\] *//' | awk '/sender/ {print $5}' | tail -1)
        [ -z "$TCP_BW" ] && TCP_BW=0
        
        echo "${cycle},${bw},${TCP_BW},${ESTAB_TIME}" >> "$CSV"
        echo "Throughput: ${TCP_BW} Mbps"
        
        ssh -o StrictHostKeyChecking=no "$DRONE5" "pkill -f iperf3 2>/dev/null" >/dev/null
    done
done

# Restore 80
ssh -o StrictHostKeyChecking=no "$DRONE5" "sudo ${REMOTE_SCRIPT} restore" >/dev/null 2>&1 &
ssh -o StrictHostKeyChecking=no "$DRONE16" "sudo ${REMOTE_SCRIPT} restore" >/dev/null 2>&1 &
wait

echo ""
echo "=== Switching Test Summary ==="
column -t -s, "$CSV" | tail -n +2
