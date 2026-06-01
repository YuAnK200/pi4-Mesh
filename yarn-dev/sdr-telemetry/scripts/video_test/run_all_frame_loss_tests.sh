#!/bin/bash
#
# Master Frame Loss Test - runs all paths with nohup
# Usage: ./run_all_frame_loss_tests.sh
#
# Tests: Ethernet, Mesh 1-hop, 2-hop, 4-hop
# Each test: 10 rounds x 3 min = 30 min
# Total: ~2 hours

SCRIPT_DIR="/home/k200/workspace/yarn/sdr-telemetry/scripts/video_test"
RESULTS_BASE="/home/k200/workspace/yarn/sdr-telemetry/scripts/video_test/results"

echo "=========================================="
echo "Frame Loss Test Suite"
echo "Start: $(date)"
echo "=========================================="

# Kill any previous test
pkill -f run_frame_loss_test 2>/dev/null || true

# Test configurations: (tx, rx, name, hops)
# Ethernet: 15 -> 11 (via mgmt)
# Mesh: 15 -> 11, 15 -> 16, 15 -> 10

TEST_CONFIGS=(
    "15:11:ethernet"
    "15:11:mesh_1hop"
    "15:16:mesh_2hop"
    "15:10:mesh_4hop"
)

for config in "${TEST_CONFIGS[@]}"; do
    IFS=':' read -r tx rx name <<< "$config"
    
    RESULTS_DIR="${RESULTS_BASE}/frame_loss_${name}"
    LOG_FILE="/tmp/frame_loss_${name}.log"
    
    echo ""
    echo "=========================================="
    echo "Starting: ${name} (${tx} -> ${rx})"
    echo "Log: ${LOG_FILE}"
    echo "=========================================="
    
    nohup bash ${SCRIPT_DIR}/run_frame_loss_test.sh \
        ${tx} ${rx} ${RESULTS_DIR} > ${LOG_FILE} 2>&1 &
    
    TEST_PID=$!
    echo "PID: ${TEST_PID}"
    echo "Waiting for completion..."
    
    # Wait for this test to finish
    while kill -0 ${TEST_PID} 2>/dev/null; do
        sleep 30
        echo "  ... still running (last update: $(date +%H:%M:%S))"
    done
    
    echo ""
    echo "Completed: ${name}"
    tail -30 ${LOG_FILE}
    echo ""
done

echo ""
echo "=========================================="
echo "All Frame Loss Tests Complete!"
echo "End: $(date)"
echo "=========================================="

# Generate summary
echo ""
echo "=== SUMMARY ==="
for config in "${TEST_CONFIGS[@]}"; do
    IFS=':' read -r tx rx name <<< "$config"
    LOG_FILE="/tmp/frame_loss_${name}.log"
    if [ -f "${LOG_FILE}" ]; then
        echo ""
        echo "--- ${name} ---"
        grep -E "(Loss rate|Summary)" ${LOG_FILE} | tail -5
    fi
done
