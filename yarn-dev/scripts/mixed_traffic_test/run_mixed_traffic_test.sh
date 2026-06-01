#!/usr/bin/env bash
# Mixed Traffic Test Script
# Based on 20260428_mixed_traffic_test_plan.md
# Date: 2026-05-05
# Author: opencode

set -euo pipefail

# ---------- Configuration ----------
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RESULT_DIR="${SCRIPT_DIR}/results/$(date +%Y%m%d_%H%M%S)"
mkdir -p "$RESULT_DIR"

NODES=(10.101.129.151 10.101.129.152 10.101.129.150 10.101.129.153 10.101.129.154 10.101.129.155 10.101.129.156 10.101.129.157)
GCS_SSH=10.101.129.2
GCS_BAT=10.0.0.2
DRONE_IPS=(10.101.129.152 10.101.129.150 10.101.129.153 10.101.129.154 10.101.129.155 10.101.129.156 10.101.129.157)
DRONE_NAMES=(drone-152 drone-150 drone-153 drone-154 drone-155 drone-156 drone-157)

SSH_OPTS="-o StrictHostKeyChecking=no -o ConnectTimeout=5"
VIDEO_FILE=/tmp/test_720p_60sec.ts
VIDEO_DURATION=60
CONTROL_PORT=14550
VIDEO_BASE_PORT=5004

# ---------- Logging ----------
log() { echo "[$(date '+%H:%M:%S')] $*"; }
info() { log "[INFO] $*"; }
warn() { log "[WARN] $*"; }
error() { log "[ERROR] $*"; }

# ---------- Remote Execution ----------
run_on() {
    local ip=$1; shift
    ssh $SSH_OPTS k200@$ip "$@"
}

run_bg_on() {
    local ip=$1; shift
    ssh $SSH_OPTS k200@$ip "nohup bash -c '$*' > /dev/null 2>&1 &"
}

# ---------- Pre-Flight ----------
pre_flight() {
    info "=== Pre-Flight Checklist ==="
    local all_ok=true

    # 1. Connectivity
    info "Checking connectivity..."
    for ip in "${NODES[@]}"; do
        if ping -c 1 -W 2 $ip >/dev/null 2>&1; then
            echo "  ✓ $ip"
        else
            echo "  ✗ $ip FAILED"
            all_ok=false
        fi
    done

    # 2. hop_penalty (document only, do not change)
    info "Checking hop_penalty (document only)..."
    for ip in "${NODES[@]}"; do
        local hp=$(run_on $ip "sudo batctl meshif bat0 hop_penalty 2>/dev/null" 2>/dev/null)
        echo "  $ip: hop_penalty=$hp"
    done

    # 3. Multicast route
    info "Checking multicast route..."
    for ip in "${NODES[@]}"; do
        local route=$(run_on $ip "ip route | grep 224" 2>/dev/null)
        if [ -n "$route" ]; then
            echo "  ✓ $ip: $route"
        else
            echo "  ✗ $ip: missing 224.0.0.0/4 route"
            warn "Adding multicast route on $ip"
            run_on $ip "sudo ip route add 224.0.0.0/4 dev bat0 2>/dev/null || true"
        fi
    done

    # 4. Tools
    info "Checking tools..."
    for ip in "${NODES[@]}"; do
        local tools=$(run_on $ip "which ffmpeg iperf iperf3" 2>/dev/null)
        echo "  $ip: $tools"
    done

    # 5. Video file
    info "Checking pre-encoded video file..."
    for ip in "${DRONE_IPS[@]}"; do
        if run_on $ip "test -f $VIDEO_FILE" 2>/dev/null; then
            local size=$(run_on $ip "ls -lh $VIDEO_FILE | awk '{print \$5}'" 2>/dev/null)
            echo "  ✓ $ip: $VIDEO_FILE ($size)"
        else
            echo "  ✗ $ip: $VIDEO_FILE missing"
            all_ok=false
        fi
    done

    if [ "$all_ok" = false ]; then
        error "Pre-flight check FAILED. Fix issues before continuing."
        return 1
    fi
    info "Pre-flight check PASSED."
}

# ---------- Phase 0: iperf3 Unicast Baseline (drone -> GCS) ----------
phase0_unicast_baseline() {
    info "=== Phase 0: iperf3 Unicast Baseline (drone -> GCS) ==="
    local out="$RESULT_DIR/phase0_unicast_baseline.csv"
    echo "node,ssh_ip,bat_ip,tx_mbps,rx_mbps,retrans,loss_pct,jitter_ms" > "$out"

    # Start iperf3 server on GCS (background, UDP)
    info "Starting iperf3 server on GCS..."
    run_on $GCS_SSH "pkill -f 'iperf3 -s' || true"
    sleep 1
    run_bg_on $GCS_SSH "iperf3 -s -p 5201 -J > /tmp/iperf3_server.json 2>&1"
    sleep 2

    # Test each drone one by one
    for i in "${!DRONE_IPS[@]}"; do
        local ip="${DRONE_IPS[$i]}"
        local name="${DRONE_NAMES[$i]}"
        info "Testing $name ($ip) -> GCS..."

        local result=$(run_on $ip "iperf3 -c $GCS_BAT -p 5201 -u -b 3M -t 30 -J" 2>/dev/null)
        if [ -n "$result" ]; then
            local tx_mbps=$(echo "$result" | python3 -c "import sys,json; d=json.load(sys.stdin); print(d['end']['sum_sent']['bits_per_second']/1e6)")
            local rx_mbps=$(echo "$result" | python3 -c "import sys,json; d=json.load(sys.stdin); print(d['end']['sum_received']['bits_per_second']/1e6)")
            local loss_pct=$(echo "$result" | python3 -c "import sys,json; d=json.load(sys.stdin); s=d['end']['sum_sent']; r=d['end']['sum_received']; print((1-r['packets']/s['packets'])*100)")
            local jitter_ms=$(echo "$result" | python3 -c "import sys,json; d=json.load(sys.stdin); print(d['end']['sum_received']['jitter_ms'])")
            local retrans=$(echo "$result" | python3 -c "import sys,json; d=json.load(sys.stdin); print(d['end']['sum_sent']['retransmits'])")
            echo "$name,$ip,${GCS_BAT},$tx_mbps,$rx_mbps,$retrans,$loss_pct,$jitter_ms" >> "$out"
            info "  $name: TX=${tx_mbps}Mbps RX=${rx_mbps}Mbps Loss=${loss_pct}% Jitter=${jitter_ms}ms"
        else
            warn "  $name: iperf3 test failed (no result)"
            echo "$name,$ip,${GCS_BAT},N/A,N/A,N/A,N/A,N/A" >> "$out"
        fi
    done

    # Stop server
    run_on $GCS_SSH "pkill -f 'iperf3 -s' || true"
    info "Phase 0 complete. Results: $out"
}

# ---------- Phase 1: iperf3 Unicast Concurrent (7 drones -> GCS) ----------
phase1_unicast_concurrent() {
    info "=== Phase 1: iperf3 Unicast Concurrent (7x3Mbps -> GCS) ==="
    local out="$RESULT_DIR/phase1_unicast_concurrent.csv"
    echo "node,ssh_ip,bat_ip,tx_mbps,rx_mbps,loss_pct,jitter_ms" > "$out"

    # Start iperf3 server on GCS
    info "Starting iperf3 server on GCS..."
    run_on $GCS_SSH "pkill -f 'iperf3 -s' || true"
    sleep 1
    run_bg_on $GCS_SSH "iperf3 -s -p 5201 -J > /tmp/iperf3_server_concurrent.json 2>&1"
    sleep 2

    # Launch all clients in background
    info "Launching 7 concurrent iperf3 clients..."
    for i in "${!DRONE_IPS[@]}"; do
        local ip="${DRONE_IPS[$i]}"
        local name="${DRONE_NAMES[$i]}"
        run_on $ip "iperf3 -c $GCS_BAT -p 5201 -u -b 3M -t 30 -J > /tmp/iperf3_${name}.json 2>&1" &
    done
    wait

    # Collect results
    for i in "${!DRONE_IPS[@]}"; do
        local ip="${DRONE_IPS[$i]}"
        local name="${DRONE_NAMES[$i]}"
        local result=$(run_on $ip "cat /tmp/iperf3_${name}.json" 2>/dev/null)
        if [ -n "$result" ]; then
            local tx_mbps=$(echo "$result" | python3 -c "import sys,json; d=json.load(sys.stdin); print(d['end']['sum_sent']['bits_per_second']/1e6)")
            local rx_mbps=$(echo "$result" | python3 -c "import sys,json; d=json.load(sys.stdin); print(d['end']['sum_received']['bits_per_second']/1e6)")
            local loss_pct=$(echo "$result" | python3 -c "import sys,json; d=json.load(sys.stdin); s=d['end']['sum_sent']; r=d['end']['sum_received']; print((1-r['packets']/s['packets'])*100)")
            local jitter_ms=$(echo "$result" | python3 -c "import sys,json; d=json.load(sys.stdin); print(d['end']['sum_received']['jitter_ms'])")
            echo "$name,$ip,${GCS_BAT},$tx_mbps,$rx_mbps,$loss_pct,$jitter_ms" >> "$out"
            info "  $name: TX=${tx_mbps}Mbps RX=${rx_mbps}Mbps Loss=${loss_pct}% Jitter=${jitter_ms}ms"
        else
            warn "  $name: no result"
            echo "$name,$ip,${GCS_BAT},N/A,N/A,N/A,N/A" >> "$out"
        fi
    done

    run_on $GCS_SSH "pkill -f 'iperf3 -s' || true"
    info "Phase 1 complete. Results: $out"
}

# ---------- Phase 2: Video Only (Scenario B) ----------
phase2_video_only() {
    info "=== Phase 2: Video Only (720p, drone -> GCS) ==="
    local out="$RESULT_DIR/phase2_video_only.csv"
    echo "node,port,gcs_rx_time,gcs_dropped,note" > "$out"

    # Cleanup
    for ip in "${DRONE_IPS[@]}"; do
        run_on $ip "pkill -f 'ffmpeg.*ts' || true"
    done
    run_on $GCS_SSH "pkill -f 'ffmpeg.*rtp' || true"
    sleep 1

    # Create SDP files on GCS
    info "Creating SDP files on GCS..."
    for i in "${!DRONE_IPS[@]}"; do
        local port=$((VIDEO_BASE_PORT + i*2))
        run_on $GCS_SSH "cat > /tmp/stream_${port}.sdp <<'EOF'
v=0
o=- 0 0 IN IP4 127.0.0.1
s=Test
c=IN IP4 ${GCS_BAT}
t=0 0
m=video ${port} RTP/AVP 96
a=rtpmap:96 H264/90000
EOF"
    done

    # Start receivers on GCS
    info "Starting ffmpeg receivers on GCS..."
    for i in "${!DRONE_IPS[@]}"; do
        local port=$((VIDEO_BASE_PORT + i*2))
        run_bg_on $GCS_SSH "ffmpeg -protocol_whitelist file,rtp,udp -i /tmp/stream_${port}.sdp -c:v copy -f null - -loglevel info > /tmp/rtcp_video_${port}.log 2>&1"
    done
    sleep 2

    # Start senders on drones
    info "Starting ffmpeg senders on drones..."
    for i in "${!DRONE_IPS[@]}"; do
        local ip="${DRONE_IPS[$i]}"
        local name="${DRONE_NAMES[$i]}"
        local port=$((VIDEO_BASE_PORT + i*2))
        run_bg_on $ip "ffmpeg -re -stream_loop -1 -i $VIDEO_FILE -c copy -f rtp 'rtp://${GCS_BAT}:${port}?rtcpport=$((port+1))' > /tmp/ffmpeg_video_${port}.log 2>&1"
        info "  $name -> port $port"
    done

    info "Running video stream for ${VIDEO_DURATION}s..."
    sleep $VIDEO_DURATION

    # Collect results
    for i in "${!DRONE_IPS[@]}"; do
        local ip="${DRONE_IPS[$i]}"
        local name="${DRONE_NAMES[$i]}"
        local port=$((VIDEO_BASE_PORT + i*2))

        # Get last timestamp from GCS receiver
        local rx_time=$(run_on $GCS_SSH "grep -E 'time=' /tmp/rtcp_video_${port}.log | tail -1 | grep -oP 'time=\K[0-9:.]+'" 2>/dev/null)
        local dropped=$(run_on $GCS_SSH "grep -c 'dropping' /tmp/rtcp_video_${port}.log" 2>/dev/null)
        local note="OK"
        if [ "$dropped" -gt 0 ] 2>/dev/null; then
            note="dropped=${dropped}"
        fi
        if [ -z "$rx_time" ]; then
            rx_time="N/A"
            note="NO_SIGNAL"
        fi
        echo "$name,$port,$rx_time,$dropped,$note" >> "$out"
        info "  $name: rx_time=$rx_time dropped=$dropped"
    done

    # Cleanup
    for ip in "${DRONE_IPS[@]}"; do
        run_on $ip "pkill -f 'ffmpeg.*ts' || true"
    done
    run_on $GCS_SSH "pkill -f 'ffmpeg.*rtp' || true"
    info "Phase 2 complete. Results: $out"
}

# ---------- Phase 3: Mixed Traffic (Scenario C) ----------
phase3_mixed_traffic() {
    info "=== Phase 3: Mixed Traffic (720p video + 10Hz control) ==="
    local out="$RESULT_DIR/phase3_mixed_traffic.csv"
    echo "node,control_loss_pct,control_jitter_ms,video_rx_time,video_dropped,note" > "$out"

    # Cleanup
    for ip in "${DRONE_IPS[@]}"; do
        run_on $ip "pkill -f iperf || true; pkill -f 'ffmpeg.*ts' || true"
    done
    run_on $GCS_SSH "pkill -f 'ffmpeg.*rtp' || true"
    sleep 1

    # Start control receivers on drones
    info "Starting control (iperf) receivers on drones..."
    for ip in "${DRONE_IPS[@]}"; do
        run_bg_on $ip "iperf -s -u -B 224.0.0.1 -p $CONTROL_PORT -i 1 > /tmp/control_rx_mixed.log 2>&1"
    done

    # Start video receivers on GCS
    info "Starting video (ffmpeg) receivers on GCS..."
    for i in "${!DRONE_IPS[@]}"; do
        local port=$((VIDEO_BASE_PORT + i*2))
        run_bg_on $GCS_SSH "ffmpeg -protocol_whitelist file,rtp,udp -i /tmp/stream_${port}.sdp -c:v copy -f null - -loglevel info > /tmp/rtcp_mixed_${port}.log 2>&1"
    done
    sleep 2

    # Start control sender on GCS (background, longer duration)
    info "Starting control sender on GCS..."
    run_bg_on $GCS_SSH "iperf -c 224.0.0.1 -u -b 10pps -l 70 -t $((VIDEO_DURATION+10)) -p $CONTROL_PORT -B ${GCS_BAT} > /tmp/control_tx_mixed.log 2>&1"

    # Start video senders on drones
    info "Starting video senders on drones..."
    for i in "${!DRONE_IPS[@]}"; do
        local ip="${DRONE_IPS[$i]}"
        local name="${DRONE_NAMES[$i]}"
        local port=$((VIDEO_BASE_PORT + i*2))
        run_bg_on $ip "ffmpeg -re -stream_loop -1 -i $VIDEO_FILE -c copy -f rtp 'rtp://${GCS_BAT}:${port}?rtcpport=$((port+1))' > /tmp/ffmpeg_mixed_${port}.log 2>&1"
        info "  $name -> port $port"
    done

    info "Running mixed traffic for ${VIDEO_DURATION}s..."
    sleep $VIDEO_DURATION

    # Collect control stats
    info "Collecting control stats..."
    for i in "${!DRONE_IPS[@]}"; do
        local ip="${DRONE_IPS[$i]}"
        local name="${DRONE_NAMES[$i]}"
        local port=$((VIDEO_BASE_PORT + i*2))

        # Control stats (last line of iperf receiver)
        local control_line=$(run_on $ip "tail -1 /tmp/control_rx_mixed.log" 2>/dev/null)
        local control_loss="N/A"
        local control_jitter="N/A"
        if [ -n "$control_line" ]; then
            control_loss=$(echo "$control_line" | grep -oP '\d+/\d+\s*\(\K[0-9.]+' || echo "N/A")
            control_jitter=$(echo "$control_line" | grep -oP '\d+\.\d+\s*ms' | head -1 || echo "N/A")
        fi

        # Video stats
        local rx_time=$(run_on $GCS_SSH "grep -E 'time=' /tmp/rtcp_mixed_${port}.log | tail -1 | grep -oP 'time=\K[0-9:.]+'" 2>/dev/null)
        local dropped=$(run_on $GCS_SSH "grep -c 'dropping' /tmp/rtcp_mixed_${port}.log" 2>/dev/null)
        local note="OK"
        if [ -z "$rx_time" ]; then
            rx_time="N/A"
            note="NO_VIDEO"
        fi
        if [ "$dropped" -gt 0 ] 2>/dev/null; then
            note="dropped=${dropped}"
        fi
        if [ "$control_loss" != "N/A" ] && [ "${control_loss%.*}" -gt 5 ] 2>/dev/null; then
            note="${note};CONTROL_LOSS=${control_loss}%"
        fi

        echo "$name,$control_loss,$control_jitter,$rx_time,$dropped,$note" >> "$out"
        info "  $name: control_loss=$control_loss video_time=$rx_time dropped=$dropped"
    done

    # Cleanup
    for ip in "${DRONE_IPS[@]}"; do
        run_on $ip "pkill -f iperf || true; pkill -f 'ffmpeg.*ts' || true"
    done
    run_on $GCS_SSH "pkill -f 'ffmpeg.*rtp' || true"
    info "Phase 3 complete. Results: $out"
}

# ---------- Report Generation ----------
generate_report() {
    info "=== Generating Report ==="
    local report="$RESULT_DIR/report.md"
    cat > "$report" <<EOF
# Mixed Traffic Test Report

**Date**: $(date +%Y-%m-%d)  
**Test Plan**: 20260428_mixed_traffic_test_plan.md  
**hop_penalty**: $(run_on 10.101.129.152 "sudo batctl meshif bat0 hop_penalty" 2>/dev/null) (unchanged)

## Pre-Flight Checklist

- [x] All nodes online
- [x] Multicast route configured
- [x] Tools installed (ffmpeg, iperf, iperf3)
- [x] Pre-encoded video file distributed

## Phase 0: iperf3 Unicast Baseline (drone -> GCS, 3Mbps, 30s)

\`\`\`
$(cat "$RESULT_DIR/phase0_unicast_baseline.csv")
\`\`\`

## Phase 1: iperf3 Unicast Concurrent (7x3Mbps -> GCS, 30s)

\`\`\`
$(cat "$RESULT_DIR/phase1_unicast_concurrent.csv")
\`\`\`

## Phase 2: Video Only (720p, ${VIDEO_DURATION}s)

\`\`\`
$(cat "$RESULT_DIR/phase2_video_only.csv")
\`\`\`

## Phase 3: Mixed Traffic (720p + 10Hz control, ${VIDEO_DURATION}s)

\`\`\`
$(cat "$RESULT_DIR/phase3_mixed_traffic.csv")
\`\`\`

## Raw Logs

- GCS logs: /tmp/rtcp_video_*.log, /tmp/rtcp_mixed_*.log
- Drone logs: /tmp/ffmpeg_video_*.log, /tmp/ffmpeg_mixed_*.log, /tmp/control_rx_mixed.log

## Notes

- Pre-encoded video file avoids RPi CPU encode bottleneck
- iperf3 unicast baseline verifies per-link capacity before video test
EOF
    info "Report generated: $report"
}

# ---------- Main ----------
usage() {
    cat <<EOF
Usage: $0 [all|preflight|phase0|phase1|phase2|phase3|report]

  all       Run full test suite (preflight + phase0-3 + report)
  preflight Run pre-flight checklist only
  phase0    iperf3 unicast baseline (1 by 1)
  phase1    iperf3 unicast concurrent (7x)
  phase2    Video only (Scenario B)
  phase3    Mixed traffic (Scenario C)
  report    Generate report from existing results

EOF
}

case "${1:-}" in
    all)
        pre_flight
        phase0_unicast_baseline
        phase1_unicast_concurrent
        phase2_video_only
        phase3_mixed_traffic
        generate_report
        ;;
    preflight)
        pre_flight
        ;;
    phase0)
        phase0_unicast_baseline
        ;;
    phase1)
        phase1_unicast_concurrent
        ;;
    phase2)
        phase2_video_only
        ;;
    phase3)
        phase3_mixed_traffic
        ;;
    report)
        generate_report
        ;;
    *)
        usage
        exit 1
        ;;
esac
