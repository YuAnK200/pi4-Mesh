#!/bin/bash
#
# run_traffic_test.sh — Orchestrate multicast + video traffic simulation via sdr_cli.py
#
# Usage:
#   ./run_traffic_test.sh --type multicast [--pps 500] [--packet-size 1000] [--duration 30]
#   ./run_traffic_test.sh --type video     [--resolution 720p] [--video-type cbr] [--duration 180]
#   ./run_traffic_test.sh --type both      [--duration 30]
#
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CLI="${SCRIPT_DIR}/sdr_cli.py"

# ZMQ endpoints (override if gateway is remote)
GATEWAY_MESH_IP="${GATEWAY_MESH_IP:-127.0.0.1}"
ZMQ_PUSH="${ZMQ_PUSH:-tcp://${GATEWAY_MESH_IP}:5555}"
ZMQ_SUB="${ZMQ_SUB:-tcp://${GATEWAY_MESH_IP}:5556}"

# ── Topology (edit to match your setup) ───────────────────────────────────
SENDER="10.0.0.10"
RECEIVERS=("10.0.0.11" "10.0.0.150" "10.0.0.153" "10.0.0.154" "10.0.0.155" "10.0.0.156" "10.0.0.157")

# Multicast defaults
MCAST_ADDR="224.0.0.1"
MCAST_PORT=5001
PPS=500
PACKET_SIZE=1000

# Video defaults
RESOLUTION="720p"
VIDEO_TYPE="cbr"
BITRATE_BPS=2000000
RTP_PORT=5000
RTCP_PORT=5001

# Common
DURATION=30
TYPE=""
RESULTS_DIR=""

# ── Colors ────────────────────────────────────────────────────────────────
RED='\033[0;31m'
GREEN='\033[0;32m'
BLUE='\033[0;34m'
YELLOW='\033[1;33m'
NC='\033[0m'

log_info()  { echo -e "${GREEN}[INFO]${NC}  $1"; }
log_test()  { echo -e "${BLUE}[TEST]${NC}  $1"; }
log_warn()  { echo -e "${YELLOW}[WARN]${NC}  $1"; }

# ── Argument parsing ─────────────────────────────────────────────────────
usage() {
    echo "Usage: $0 --type <multicast|video|both> [options]"
    echo ""
    echo "Options:"
    echo "  --type          Traffic type: multicast, video, or both"
    echo "  --sender        Sender IP (default: ${SENDER})"
    echo "  --receivers     Comma-separated receiver IPs"
    echo "  --duration      Test duration in seconds (default: ${DURATION})"
    echo ""
    echo "Multicast options:"
    echo "  --pps           Packets per second (default: ${PPS})"
    echo "  --packet-size   Packet size in bytes (default: ${PACKET_SIZE})"
    echo "  --mcast-addr    Multicast address (default: ${MCAST_ADDR})"
    echo ""
    echo "Video options:"
    echo "  --resolution    720p or 1080p (default: ${RESOLUTION})"
    echo "  --video-type    cbr or vbr (default: ${VIDEO_TYPE})"
    echo "  --bitrate       Bitrate in bps (default: ${BITRATE_BPS})"
    exit 1
}

while [[ $# -gt 0 ]]; do
    case $1 in
        --type)         TYPE="$2"; shift 2 ;;
        --sender)       SENDER="$2"; shift 2 ;;
        --receivers)    IFS=',' read -ra RECEIVERS <<< "$2"; shift 2 ;;
        --duration)     DURATION="$2"; shift 2 ;;
        --pps)          PPS="$2"; shift 2 ;;
        --packet-size)  PACKET_SIZE="$2"; shift 2 ;;
        --mcast-addr)   MCAST_ADDR="$2"; shift 2 ;;
        --resolution)   RESOLUTION="$2"; shift 2 ;;
        --video-type)   VIDEO_TYPE="$2"; shift 2 ;;
        --bitrate)      BITRATE_BPS="$2"; shift 2 ;;
        --help|-h)      usage ;;
        *)              echo "Unknown option: $1"; usage ;;
    esac
done

if [ -z "$TYPE" ]; then
    echo "Error: --type is required"
    usage
fi

# ── Setup results directory ───────────────────────────────────────────────
TIMESTAMP=$(date +%Y%m%d_%H%M%S)
RESULTS_DIR="${SCRIPT_DIR}/results/traffic_sim_${TYPE}_${TIMESTAMP}"
mkdir -p "${RESULTS_DIR}"

log_info "Traffic Simulation: ${TYPE}"
log_info "Sender:   ${SENDER}"
log_info "Receivers: ${RECEIVERS[*]}"
log_info "Duration:  ${DURATION}s"
log_info "Results:   ${RESULTS_DIR}"

# ── Functions ─────────────────────────────────────────────────────────────

stop_all_traffic() {
    log_info "Stopping all traffic generators..."
    for ip in "${RECEIVERS[@]}" "$SENDER"; do
        python3 "$CLI" --zmq-push "$ZMQ_PUSH" --zmq-sub "$ZMQ_SUB" traffic-stop --target "$ip"
        sleep 0.5
    done
    sleep 1
}

collect_stats() {
    local label="$1"
    local output="${RESULTS_DIR}/${label}_stats.txt"

    echo "=== Stats collected at $(date) ===" > "$output"
    for ip in "${RECEIVERS[@]}" "$SENDER"; do
        echo "" >> "$output"
        echo "--- Drone ${ip} ---" >> "$output"
        python3 "$CLI" --zmq-push "$ZMQ_PUSH" --zmq-sub "$ZMQ_SUB" traffic-stats --target "$ip" >> "$output" 2>&1 || true
        sleep 0.5
    done
    log_info "Stats saved to ${output}"
}

run_multicast_test() {
    log_test "Starting Multicast Test (PPS=${PPS}, Size=${PACKET_SIZE}B, Duration=${DURATION}s)"

    stop_all_traffic

    # 1. Start all receivers (sequential to avoid gateway overload)
    log_info "Starting receivers..."
    for rx_ip in "${RECEIVERS[@]}"; do
        log_info "  → ${rx_ip} (receiver)"
        python3 "$CLI" --zmq-push "$ZMQ_PUSH" --zmq-sub "$ZMQ_SUB" traffic-start \
            --target "$rx_ip" \
            --type multicast --role receiver \
            --mcast-addr "$MCAST_ADDR" --mcast-port "$MCAST_PORT" \
            --duration "$DURATION"
        sleep 1
    done
    sleep 2

    # 2. Start sender (blocking — waits for duration)
    log_info "Starting sender ${SENDER} (PPS=${PPS}, Size=${PACKET_SIZE})"
    python3 "$CLI" --zmq-push "$ZMQ_PUSH" --zmq-sub "$ZMQ_SUB" traffic-start \
        --target "$SENDER" \
        --type multicast --role sender \
        --mcast-addr "$MCAST_ADDR" --mcast-port "$MCAST_PORT" \
        --pps "$PPS" --packet-size "$PACKET_SIZE" \
        --duration "$DURATION"

    # 3. Wait for duration + buffer
    log_info "Waiting ${DURATION}s for test to complete..."
    sleep $((DURATION + 3))

    # 4. Collect stats from all nodes
    collect_stats "multicast"

    # 5. Stop receivers
    stop_all_traffic

    log_test "Multicast test complete"
}

run_video_test() {
    log_test "Starting Video Test (${RESOLUTION}, ${VIDEO_TYPE}, Duration=${DURATION}s)"

    stop_all_traffic

    # For video, first receiver is the target; others are ignored
    local video_rx="${RECEIVERS[0]}"
    log_info "Video path: ${SENDER} → ${video_rx}"

    # 1. Start receiver
    log_info "Starting video receiver ${video_rx}..."
    python3 "$CLI" traffic-start \
        --target "$video_rx" \
        --type video --role receiver \
        --sender-ip "$SENDER" \
        --rtp-port "$RTP_PORT" --rtcp-port "$RTCP_PORT"
    sleep 2

    # 2. Start sender
    log_info "Starting video sender ${SENDER} (${RESOLUTION}, ${VIDEO_TYPE}, ${BITRATE_BPS}bps)..."
    python3 "$CLI" traffic-start \
        --target "$SENDER" \
        --type video --role sender \
        --resolution "$RESOLUTION" --video-type "$VIDEO_TYPE" \
        --bitrate-bps "$BITRATE_BPS" \
        --receiver-ip "$video_rx" \
        --rtp-port "$RTP_PORT" --rtcp-port "$RTCP_PORT" \
        --duration "$DURATION"

    # 3. Wait
    log_info "Waiting ${DURATION}s for test to complete..."
    sleep $((DURATION + 3))

    # 4. Collect stats
    collect_stats "video"

    # 5. Stop
    stop_all_traffic

    log_test "Video test complete"
}

# ── Main ──────────────────────────────────────────────────────────────────

# Trap to ensure cleanup on Ctrl-C
trap 'log_warn "Interrupted — cleaning up"; stop_all_traffic; exit 130' INT TERM

case "$TYPE" in
    multicast)
        run_multicast_test
        ;;
    video)
        run_video_test
        ;;
    both)
        log_test "Running BOTH multicast + video simultaneously"
        run_multicast_test &
        MCAST_PID=$!
        run_video_test &
        VIDEO_PID=$!
        wait $MCAST_PID
        wait $VIDEO_PID
        log_test "Both tests complete"
        ;;
    *)
        echo "Unknown type: ${TYPE}"
        usage
        ;;
esac

log_info "=== All done ==="
log_info "Results: ${RESULTS_DIR}/"
ls -la "${RESULTS_DIR}/"
