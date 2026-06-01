#!/bin/bash
#
# Run Frame Loss Test - 10 rounds, with analysis
# Usage: ./run_frame_loss_test.sh <tx> <rx> <results_dir>
# Example: ./run_frame_loss_test.sh 15 11 /tmp/frame_loss_15_11

set -e

TX=$1
RX=$2
RESULTS_DIR=${3:-/tmp/frame_loss_${TX}_${RX}}

TX_MGMT="10.101.129.${TX}"
RX_MGMT="10.101.129.${RX}"
TX_MESH="10.0.0.${TX}"
RX_MESH="10.0.0.${RX}"

SCRIPT_DIR="/home/k200/workspace/yarn/sdr-telemetry/scripts/video_test"

echo "=========================================="
echo "Frame Loss Test: ${TX} -> ${RX}"
echo "TX: ${TX_MESH} (mgmt: ${TX_MGMT})"
echo "RX: ${RX_MESH} (mgmt: ${RX_MGMT})"
echo "Results: ${RESULTS_DIR}"
echo "=========================================="

mkdir -p ${RESULTS_DIR}

# Run 10 rounds video test
bash ${SCRIPT_DIR}/run_video_streaming_single.sh \
    ${TX_MGMT} ${TX_MESH} ${RX_MGMT} ${RX_MESH} \
    /tmp/test_720p_3min.mp4 10 ${RESULTS_DIR} 2>&1 | tee ${RESULTS_DIR}/test.log

echo ""
echo "=========================================="
echo "Analyzing Frame Loss..."
echo "=========================================="

# Analyze all pcap files
python3 ${SCRIPT_DIR}/frame_loss_analysis.py ${RESULTS_DIR} 2>&1 | tee ${RESULTS_DIR}/frame_loss_summary.txt

echo ""
echo "Done! Results: ${RESULTS_DIR}"
