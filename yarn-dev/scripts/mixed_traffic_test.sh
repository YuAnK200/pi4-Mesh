#!/usr/bin/env bash
# Mixed Traffic Test Script
# Based on 20260428_mixed_traffic_test_plan.md

set -euo pipefail

NODES=(10.101.129.151 10.101.129.152 10.101.129.150 10.101.129.153 10.101.129.154 10.101.129.155 10.101.129.156 10.101.129.157)
GCS=10.101.129.2
BAT_GCS=10.0.0.2
DRONE_IPS=(10.101.129.152 10.101.129.150 10.101.129.153 10.101.129.154 10.101.129.155 10.101.129.156 10.101.129.157)
RESULT_DIR="results/mixed_traffic_$(date +%Y%m%d_%H%M%S)"
SSH_OPTS="-o StrictHostKeyChecking=no -o ConnectTimeout=5"

mkdir -p "$RESULT_DIR"

log() { echo "[$(date '+%H:%M:%S')] $*"; }

# ---------- Helpers ----------
run_on() {
    local ip=$1; shift
    ssh $SSH_OPTS k200@$ip "$@"
}

run_bg_on() {
    local ip=$1; shift
    ssh $SSH_OPTS k200@$ip "nohup bash -c '$*' > /dev/null 2>&1 &"
}

# ---------- Pre-Flight ----------
check_connectivity() {
    log "Checking connectivity..."
    for ip in "${NODES[@]}"; do
        if ping -c 1 -W 2 $ip >/dev/null 2>&1; then
            echo "  ✓ $ip"
        else
            echo "  ✗ $ip FAILED"
        fi
    done
}

setup_multicast_route() {
    log "Setting up multicast route (224.0.0.0/4 -> bat0)..."
    for ip in "${NODES[@]}"; do
        run_on $ip "sudo ip route add 224.0.0.0/4 dev bat0 2>/dev/null || true"
    done
}

install_tools() {
    log "Installing ffmpeg and iperf on all nodes..."
    for ip in "${NODES[@]}"; do
        run_on $ip "sudo apt-get update -qq && sudo apt-get install -y -qq ffmpeg iperf" 2>/dev/null &
    done
    wait
    log "Installation complete."
}

# ---------- Scenario A: Control Only ----------
scenario_a() {
    log "=== Scenario A: Control Only (10Hz 70B multicast) ==="

    # Start receivers on all drones
    for ip in "${DRONE_IPS[@]}"; do
        run_bg_on $ip "iperf -s -u -B 224.0.0.1 -p 14550 -i 1 > /tmp/control_rx.log 2>&1"
    done
    sleep 1

    # Start sender from GCS
    log "Starting control sender for 60s..."
    run_on $GCS "iperf -c 224.0.0.1 -u -b 10pps -l 70 -t 60 -p 14550 -B $BAT_GCS" > "$RESULT_DIR/control_tx.log" 2>&1

    # Collect results
    for ip in "${DRONE_IPS[@]}"; do
        echo "=== CONTROL $ip ===" >> "$RESULT_DIR/scenario_a.log"
        run_on $ip "tail -5 /tmp/control_rx.log" >> "$RESULT_DIR/scenario_a.log" 2>&1 || true
    done

    log "Scenario A complete. Results: $RESULT_DIR/scenario_a.log"
}

# ---------- Scenario B: Video Only ----------
scenario_b() {
    local res=$1
    local bitrate=$2
    local size=$3

    log "=== Scenario B: Video Only ($res @ $bitrate) ==="

    # Kill any leftover ffmpeg
    for ip in "${DRONE_IPS[@]}"; do
        run_on $ip "pkill -f 'ffmpeg.*testsrc2' || true"
    done
    run_on $GCS "pkill -f 'ffmpeg.*rtp' || true"
    sleep 1

    # Start receiver on GCS
    cat > /tmp/stream.sdp <<EOF
v=0
o=- 0 0 IN IP4 127.0.0.1
s=Test
c=IN IP4 $BAT_GCS
t=0 0
m=video 5004 RTP/AVP 96
a=rtpmap:96 H264/90000
EOF
    scp $SSH_OPTS /tmp/stream.sdp k200@$GCS:/tmp/stream.sdp >/dev/null 2>&1

    run_bg_on $GCS "ffmpeg -protocol_whitelist file,rtp,udp -i /tmp/stream.sdp -c:v copy -f null - -loglevel info > /tmp/rtcp_${res}.log 2>&1"
    sleep 1

    # Start senders on all drones
    for ip in "${DRONE_IPS[@]}"; do
        run_bg_on $ip "ffmpeg -re -f lavfi -i testsrc2=size=${size}:rate=30 -c:v libx264 -preset ultrafast -tune zerolatency -b:v ${bitrate} -maxrate ${bitrate} -bufsize $((bitrate*2)) -f rtp 'rtp://${BAT_GCS}:5004?rtcpport=5005' > /tmp/ffmpeg_${res}_${ip}.log 2>&1"
    done

    log "Running video stream for 60s..."
    sleep 60

    # Collect results
    run_on $GCS "cat /tmp/rtcp_${res}.log" > "$RESULT_DIR/rtcp_${res}.log" 2>&1 || true
    for ip in "${DRONE_IPS[@]}"; do
        run_on $ip "tail -5 /tmp/ffmpeg_${res}_${ip}.log" > "$RESULT_DIR/ffmpeg_${res}_${ip}.log" 2>&1 || true
    done

    # Cleanup
    for ip in "${DRONE_IPS[@]}"; do
        run_on $ip "pkill -f 'ffmpeg.*testsrc2' || true"
    done
    run_on $GCS "pkill -f 'ffmpeg.*rtp' || true"

    log "Scenario B ($res) complete."
}

# ---------- Scenario C: Mixed Traffic ----------
scenario_c() {
    local res=$1
    local bitrate=$2
    local size=$3

    log "=== Scenario C: Mixed Traffic ($res + 10Hz control) ==="

    # Cleanup
    for ip in "${DRONE_IPS[@]}"; do
        run_on $ip "pkill -f iperf || true; pkill -f 'ffmpeg.*testsrc2' || true"
    done
    run_on $GCS "pkill -f 'ffmpeg.*rtp' || true"
    sleep 1

    # Start control receivers
    for ip in "${DRONE_IPS[@]}"; do
        run_bg_on $ip "iperf -s -u -B 224.0.0.1 -p 14550 -i 1 > /tmp/control_rx_mixed.log 2>&1"
    done

    # Start video receiver on GCS
    run_bg_on $GCS "ffmpeg -protocol_whitelist file,rtp,udp -i /tmp/stream.sdp -c:v copy -f null - -loglevel info > /tmp/rtcp_mixed_${res}.log 2>&1"

    # Start control sender (background, slightly longer)
    run_bg_on $GCS "iperf -c 224.0.0.1 -u -b 10pps -l 70 -t 65 -p 14550 -B $BAT_GCS > /tmp/control_tx_mixed.log 2>&1"

    # Start video senders
    for ip in "${DRONE_IPS[@]}"; do
        run_bg_on $ip "ffmpeg -re -f lavfi -i testsrc2=size=${size}:rate=30 -c:v libx264 -preset ultrafast -tune zerolatency -b:v ${bitrate} -maxrate ${bitrate} -bufsize $((bitrate*2)) -f rtp 'rtp://${BAT_GCS}:5004?rtcpport=5005' > /tmp/ffmpeg_mixed_${res}_${ip}.log 2>&1"
    done

    log "Running mixed traffic for 60s..."
    sleep 65

    # Collect control stats
    for ip in "${DRONE_IPS[@]}"; do
        echo "=== CONTROL $ip ===" >> "$RESULT_DIR/scenario_c_control_${res}.log"
        run_on $ip "tail -5 /tmp/control_rx_mixed.log" >> "$RESULT_DIR/scenario_c_control_${res}.log" 2>&1 || true
    done

    # Collect video stats
    run_on $GCS "cat /tmp/rtcp_mixed_${res}.log" > "$RESULT_DIR/rtcp_mixed_${res}.log" 2>&1 || true

    # Cleanup
    for ip in "${DRONE_IPS[@]}"; do
        run_on $ip "pkill -f iperf || true; pkill -f 'ffmpeg.*testsrc2' || true"
    done
    run_on $GCS "pkill -f 'ffmpeg.*rtp' || true"

    log "Scenario C ($res) complete."
}

# ---------- Main ----------
case "${1:-}" in
    install)
        install_tools
        ;;
    setup)
        check_connectivity
        setup_multicast_route
        ;;
    a)
        scenario_a
        ;;
    b)
        scenario_b "720p" "3M" "1280x720"
        ;;
    b-all)
        scenario_b "720p" "3M" "1280x720"
        scenario_b "1080p" "6M" "1920x1080"
        scenario_b "2K" "10M" "2560x1440"
        scenario_b "4K" "15M" "3840x2160"
        ;;
    c)
        scenario_c "720p" "3M" "1280x720"
        ;;
    c-all)
        scenario_c "720p" "3M" "1280x720"
        scenario_c "1080p" "6M" "1920x1080"
        scenario_c "2K" "10M" "2560x1440"
        ;;
    full)
        check_connectivity
        setup_multicast_route
        scenario_a
        scenario_b "720p" "3M" "1280x720"
        scenario_c "720p" "3M" "1280x720"
        ;;
    *)
        echo "Usage: $0 {install|setup|a|b|b-all|c|c-all|full}"
        echo ""
        echo "  install    - Install ffmpeg and iperf on all nodes"
        echo "  setup      - Check connectivity and setup multicast routes"
        echo "  a          - Run Scenario A (Control only)"
        echo "  b          - Run Scenario B (720p video only)"
        echo "  b-all      - Run Scenario B for all resolutions"
        echo "  c          - Run Scenario C (720p + control)"
        echo "  c-all      - Run Scenario C for 720p/1080p/2K"
        echo "  full       - Setup + Scenario A + B(720p) + C(720p)"
        exit 1
        ;;
esac
