#!/bin/bash
#
# Run all Frame Loss Tests in background (for manual monitoring)
# Usage: ./run_frame_loss_batch.sh
#
# Tests: Ethernet, Mesh 1-hop, 2-hop, 4-hop
# Each: 10 rounds x 3 min = 30 min

SCRIPT_DIR="/home/k200/workspace/yarn/sdr-telemetry/scripts/video_test"
RESULTS_BASE="/home/k200/workspace/yarn/sdr-telemetry/scripts/video_test/results"

echo "=========================================="
echo "Frame Loss Test Suite (Background)"
echo "Start: $(date)"
echo "=========================================="

# Test configurations
declare -A TESTS=(
    ["ethernet"]="15:11"
    ["mesh_1hop"]="15:11"
    ["mesh_2hop"]="15:16"
    ["mesh_4hop"]="15:10"
)

LOG_DIR="/tmp/frame_loss_logs"
mkdir -p ${LOG_DIR}

for name in ethernet mesh_1hop mesh_2hop mesh_4hop; do
    tx_rx=${TESTS[$name]}
    IFS=':' read -r tx rx <<< "$tx_rx"
    
    RESULTS_DIR="${RESULTS_BASE}/frame_loss_${name}"
    LOG_FILE="${LOG_DIR}/${name}.log"
    
    echo ""
    echo "Starting: ${name} (${tx} -> ${rx})"
    echo "Log: ${LOG_FILE}"
    
    nohup bash ${SCRIPT_DIR}/run_frame_loss_test.sh \
        ${tx} ${rx} ${RESULTS_DIR} > ${LOG_FILE} 2>&1 &
    
    echo "Started! Check with: tail -f ${LOG_FILE}"
    echo "Waiting 5s..."
    sleep 5
done

echo ""
echo "=========================================="
echo "All tests started!"
echo "Check logs:"
echo "  tail -f ${LOG_DIR}/ethernet.log"
echo "  tail -f ${LOG_DIR}/mesh_1hop.log"
echo "  tail -f ${LOG_DIR}/mesh_2hop.log"
echo "  tail -f ${LOG_DIR}/mesh_4hop.log"
echo ""
echo "Check all at once:"
echo "  watch -n 30 'for f in ${LOG_DIR}/*.log; do echo \"=== \$(basename \$f) ===\"; tail -5 \$f; echo; done'"
echo "=========================================="
