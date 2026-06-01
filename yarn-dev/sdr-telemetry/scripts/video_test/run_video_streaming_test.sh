#!/bin/bash
#
# Video Streaming Test Script - 720p/1080p, 3 minutes per round
# Usage: ./run_video_streaming_test.sh <resolution> <rounds>
#
# Example: ./run_video_streaming_test.sh 720p 10

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RESOLUTION=$1
ROUNDS=${2:-10}

if [ -z "$RESOLUTION" ]; then
    echo "Usage: $0 <720p|1080p> [rounds]"
    echo "Example: $0 720p 10"
    exit 1
fi

case $RESOLUTION in
    720p)
        VIDEO_FILE="/tmp/test_720p_3min.mp4"
        ;;
    1080p)
        VIDEO_FILE="/tmp/test_1080p_3min.mp4"
        ;;
    *)
        echo "Invalid resolution: $RESOLUTION"
        echo "Use 720p or 1080p"
        exit 1
        ;;
esac

ETHERNET_LINK="15:11"  # Ethernet: TX (mgmt) -> RX (mgmt)

MESH_LINKS=(
    "15:11"
    "15:16"
    "15:5"
    "15:10"
)

RESULTS_DIR="${SCRIPT_DIR}/results/video_streaming_${RESOLUTION}_$(date +%Y%m%d_%H%M%S)"
mkdir -p ${RESULTS_DIR}

GREEN='\033[0;32m'
BLUE='\033[0;34m'
NC='\033[0m'

log_info() { echo -e "${GREEN}[INFO]${NC} $1"; }
log_test() { echo -e "${BLUE}[TEST]${NC} $1"; }

log_info "Starting Video Streaming Test: ${RESOLUTION}"
log_info "Video: ${VIDEO_FILE}"
log_info "Rounds: ${ROUNDS}"
log_info "Results: ${RESULTS_DIR}"
log_info "Start time: $(date)"

START_TIME=$(date +%s)

TOTAL_TESTS=0
PASSED_TESTS=0

# Test Ethernet first
IFS=':' read -r tx rx <<< "$ETHERNET_LINK"
TX_MGMT="10.101.129.${tx}"
RX_MGMT="10.101.129.${rx}"
TX_MESH="10.0.0.${tx}"
RX_MESH="10.0.0.${rx}"

log_info "=== Testing Ethernet: ${tx} → ${rx} (${RESOLUTION}) ==="

TOTAL_TESTS=$((TOTAL_TESTS + 1))

echo "[Test ${TOTAL_TESTS}] Running Ethernet ${tx} → ${rx} (${RESOLUTION})..."
bash ${SCRIPT_DIR}/run_video_streaming_single.sh \
    ${TX_MGMT} ${TX_MESH} ${RX_MGMT} ${RX_MESH} \
    ${VIDEO_FILE} ${ROUNDS} \
    ${RESULTS_DIR}/ethernet_${tx}_${rx}

if [ $? -eq 0 ]; then
    PASSED_TESTS=$((PASSED_TESTS + 1))
fi

for link in "${MESH_LINKS[@]}"; do
    IFS=':' read -r tx rx <<< "$link"
    
    TX_MGMT="10.101.129.${tx}"
    RX_MGMT="10.101.129.${rx}"
    TX_MESH="10.0.0.${tx}"
    RX_MESH="10.0.0.${rx}"
    
    log_info "=== Testing Mesh: ${tx} → ${rx} (${RESOLUTION}) ==="
    
    TOTAL_TESTS=$((TOTAL_TESTS + 1))
    
    echo "[Test ${TOTAL_TESTS}] Running mesh ${tx} → ${rx} (${RESOLUTION})..."
    bash ${SCRIPT_DIR}/run_video_streaming_single.sh \
        ${TX_MGMT} ${TX_MESH} ${RX_MGMT} ${RX_MESH} \
        ${VIDEO_FILE} ${ROUNDS} \
        ${RESULTS_DIR}/mesh_${tx}_${rx}
    
    if [ $? -eq 0 ]; then
        PASSED_TESTS=$((PASSED_TESTS + 1))
    fi
done

log_info "=== All Tests Complete: ${PASSED_TESTS}/${TOTAL_TESTS} passed ==="
log_info "Results: ${RESULTS_DIR}"
