#!/bin/bash
#
# TC-01: Baseline Throughput (單次, 短時)
# 測試 20/40/80 MHz 單跳吞吐量
#
set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RESULTS_DIR="${1:-${SCRIPT_DIR}/results/$(date +%Y%m%d_%H%M%S)}"
mkdir -p "$RESULTS_DIR"

DRONE5="k200@10.101.129.5"
DRONE16="k200@10.101.129.16"
IP_5="10.0.0.5"
REMOTE_SCRIPT="/home/k200/scripts/batman_setup.sh"
DURATION=10

BWS=(20 40 80)
CSV="${RESULTS_DIR}/tc01_throughput.csv"
echo "Bandwidth,Throughput_Mbps,Retransmits" > "$CSV"

for bw in "${BWS[@]}"; do
    echo "=== ${bw}MHz ==="
    # Set BW
    ssh -o StrictHostKeyChecking=no "$DRONE5" "sudo ${REMOTE_SCRIPT} set-bw $bw" >/dev/null &
    ssh -o StrictHostKeyChecking=no "$DRONE16" "sudo ${REMOTE_SCRIPT} set-bw $bw" >/dev/null &
    wait
    sleep 4
    
    # Wait ESTAB
    for i in $(seq 1 15); do
        pl5=$(ssh -o StrictHostKeyChecking=no "$DRONE5" "iw dev mesh0 station dump 2>/dev/null | grep 'mesh plink' | awk '{print \$3}' | head -1")
        [ "$pl5" = "ESTAB" ] && break
        sleep 1
    done
    
    # iperf3
    ssh -o StrictHostKeyChecking=no "$DRONE5" "pkill -f iperf3 2>/dev/null; sleep 1; iperf3 -s -B $IP_5 -D" >/dev/null
    sleep 2
    OUT=$(ssh -o StrictHostKeyChecking=no "$DRONE16" "iperf3 -c $IP_5 -t $DURATION -P 1 2>&1")
    echo "$OUT" | sed 's/^\[[^]]*\] *//' | tee "${RESULTS_DIR}/iperf_${bw}MHz.log"
    
    BW_VAL=$(echo "$OUT" | sed 's/^\[[^]]*\] *//' | awk '/sender/ {print $5}' | tail -1)
    RETR=$(echo "$OUT" | sed 's/^\[[^]]*\] *//' | awk '/sender/ {print $7}' | tail -1)
    echo "${bw},${BW_VAL},${RETR}" >> "$CSV"
    
    ssh -o StrictHostKeyChecking=no "$DRONE5" "pkill -f iperf3 2>/dev/null" >/dev/null
done

# Restore
ssh -o StrictHostKeyChecking=no "$DRONE5" "sudo ${REMOTE_SCRIPT} restore" >/dev/null 2>&1 &
ssh -o StrictHostKeyChecking=no "$DRONE16" "sudo ${REMOTE_SCRIPT} restore" >/dev/null 2>&1 &
wait

echo "Done. Results: $RESULTS_DIR"
column -t -s, "$CSV"
