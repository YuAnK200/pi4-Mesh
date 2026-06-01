#!/bin/bash
# Batch test: 1000-1400B sizes at multiple rates
# Usage: nohup ./batch_size_sweep.sh &> batch_sweep.log &

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TEST_SCRIPT="${SCRIPT_DIR}/multicast_iperf_test.sh"
LOG_DIR="${SCRIPT_DIR}/results/batch_sweep_$(date +%Y%m%d_%H%M%S)"
mkdir -p "$LOG_DIR"

SIZES=(1000 1100 1200 1300 1400)
RATES=(500 1000 2000)
ITERATIONS=10
DURATION=30

echo "========================================"
echo "Batch Size Sweep"
echo "Sizes: ${SIZES[*]}"
echo "Rates: ${RATES[*]}"
echo "Iterations: ${ITERATIONS}"
echo "Duration: ${DURATION}s per test"
echo "Log dir: ${LOG_DIR}"
echo "========================================"

TOTAL=0
for size in "${SIZES[@]}"; do
    for rate in "${RATES[@]}"; do
        TOTAL=$((TOTAL + 1))
    done
done

echo "Total tests: ${TOTAL}"
echo "Estimated time: ~$((TOTAL * (DURATION + 5) * ITERATIONS / 60)) minutes"
echo ""

COUNT=0
for size in "${SIZES[@]}"; do
    for rate in "${RATES[@]}"; do
        COUNT=$((COUNT + 1))
        CATEGORY="${rate}_${size}"
        echo "[$COUNT/$TOTAL] Running ${CATEGORY} (size=${size}, rate=${rate}pps) ..."
        echo "  Start: $(date '+%H:%M:%S')"

        "$TEST_SCRIPT" \
            --category "$CATEGORY" \
            --iterations "$ITERATIONS" \
            --duration "$DURATION" \
            > "${LOG_DIR}/${CATEGORY}.log" 2>&1

        echo "  Done:  $(date '+%H:%M:%S')"

        # Show quick summary from the last results dir
        LATEST=$(ls -td "${SCRIPT_DIR}/results/multicast_"* 2>/dev/null | head -1)
        if [ -f "${LATEST}/results_summary.csv" ]; then
            AVG=$(tail -n +2 "${LATEST}/results_summary.csv" | awk -F',' '{tp+=$5;loss+=$6;n++} END{if(n>0)printf "tp=%.2f loss=%.2f%% n=%d",tp/n,loss/n,n}')
            echo "  Result: ${AVG}"
        fi
        echo ""
    done
done

echo "========================================"
echo "All ${TOTAL} tests completed at $(date '+%Y-%m-%d %H:%M:%S')"
echo "Logs: ${LOG_DIR}/"
echo "========================================"
