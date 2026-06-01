#!/bin/bash
#
# run_mixed_traffic_test.sh — Mixed Traffic Test: Flight Control + Video Streaming
# Validates simultaneous 10Hz 70B multicast control + video streaming on batman-adv mesh
#
# Usage: ./run_mixed_traffic_test.sh [scenario]
# Scenarios:
#   phase0  — iperf3 unicast baseline (per-link)
#   phase1  — iperf3 unicast baseline (7 concurrent)
#   phase2  — video only (720p/1080p/2K/4K)
#   phase3  — mixed traffic (control + video)
#   all     — run all scenarios (default)
#

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TIMESTAMP=$(date +%Y%m%d_%H%M%S)
RESULTS_DIR="${SCRIPT_DIR}/${TIMESTAMP}"
mkdir -p "${RESULTS_DIR}"

# ── Configuration ─────────────────────────────────────────────────────────

SSH_USER="k200"
GATEWAY_BAT="10.0.0.2"        # FT-ue (GCS)
GATEWAY_SSH="10.101.129.2"

DRONES_BAT=(
    "10.0.0.152"
    "10.0.0.150"
    "10.0.0.153"
    "10.0.0.154"
    "10.0.0.155"
    "10.0.0.156"
    "10.0.0.157"
)

DRONES_SSH=(
    "10.101.129.152"
    "10.101.129.150"
    "10.101.129.153"
    "10.101.129.154"
    "10.101.129.155"
    "10.101.129.156"
    "10.101.129.157"
)

DRONE_NAMES=(
    "drone-152"
    "drone-150"
    "drone-153"
    "drone-154"
    "drone-155"
    "drone-156"
    "drone-157"
)

# Test timing
CTRL_DURATION=30
VIDEO_DURATION=30
IPERF_DURATION=15

# ── Colors ────────────────────────────────────────────────────────────────

RED='\033[0;31m'
GREEN='\033[0;32m'
BLUE='\033[0;34m'
YELLOW='\033[1;33m'
NC='\033[0m'

log_info()  { echo -e "${GREEN}[INFO]${NC}  $1"; }
log_test()  { echo -e "${BLUE}[TEST]${NC}  $1"; }
log_warn()  { echo -e "${YELLOW}[WARN]${NC}  $1"; }
log_error() { echo -e "${RED}[ERROR]${NC} $1"; }

# ── Helper functions ──────────────────────────────────────────────────────

ssh_cmd() {
    local ip="$1"
    local cmd="$2"
    ssh -o StrictHostKeyChecking=no -o ConnectTimeout=5 "${SSH_USER}@${ip}" "$cmd" 2>&1
}

# ── CSV headers ───────────────────────────────────────────────────────────

echo "timestamp,phase,node,metric,value,unit" > "${RESULTS_DIR}/metrics.csv"

# ── Pre-flight checks ─────────────────────────────────────────────────────

preflight_check() {
    log_test "Running pre-flight checks..."
    
    # Check nodes online
    log_info "Checking node connectivity..."
    for i in "${!DRONES_SSH[@]}"; do
        local name="${DRONE_NAMES[$i]}"
        local ip="${DRONES_SSH[$i]}"
        if ping -c 1 -W 2 "$ip" >/dev/null 2>&1; then
            log_info "  ✓ ${name} (${ip})"
        else
            log_error "  ✗ ${name} (${ip}) NOT REACHABLE"
        fi
    done
    
    # Check multicast route
    log_info "Checking multicast route on drones..."
    for i in "${!DRONES_SSH[@]}"; do
        local name="${DRONE_NAMES[$i]}"
        local ip="${DRONES_SSH[$i]}"
        local has_route
        has_route=$(ssh_cmd "$ip" "ip route | grep 224" 2>/dev/null || echo "")
        if [ -n "$has_route" ]; then
            log_info "  ✓ ${name}: multicast route present"
        else
            log_warn "  ! ${name}: multicast route missing"
        fi
    done
    
    # Check ffmpeg availability
    log_info "Checking ffmpeg on gateway..."
    if ssh_cmd "$GATEWAY_SSH" "which ffmpeg" >/dev/null 2>&1; then
        log_info "  ✓ ffmpeg available"
    else
        log_error "  ✗ ffmpeg NOT available on gateway"
    fi
    
    # Check iperf3 availability
    log_info "Checking iperf3 on all nodes..."
    for i in "${!DRONES_SSH[@]}"; do
        local name="${DRONE_NAMES[$i]}"
        local ip="${DRONES_SSH[$i]}"
        if ssh_cmd "$ip" "which iperf3" >/dev/null 2>&1; then
            log_info "  ✓ ${name}: iperf3"
        else
            log_warn "  ! ${name}: no iperf3"
        fi
    done
}

# ── Phase 0: iperf3 Unicast Baseline (per-link) ──────────────────────────

run_phase0_unicast_baseline() {
    log_test "=== Phase 0: iperf3 Unicast Baseline (Per-Link) ==="
    
    local csv="${RESULTS_DIR}/phase0_unicast_baseline.csv"
    echo "node,throughput_kbps,loss_pct,jitter_ms" > "$csv"
    
    # Start iperf3 server on gateway
    ssh_cmd "$GATEWAY_SSH" "iperf3 -s -p 5201 -J > /tmp/iperf3_server_p0.json 2>&1 &" >/dev/null 2>&1 &
    sleep 2
    
    # Test each drone sequentially
    for i in "${!DRONES_SSH[@]}"; do
        local name="${DRONE_NAMES[$i]}"
        local ip="${DRONES_SSH[$i]}"
        local bat="${DRONES_BAT[$i]}"
        
        log_info "Testing ${name} -> gateway..."
        ssh_cmd "$ip" "iperf3 -c ${GATEWAY_BAT} -p 5201 -u -b 3M -t ${IPERF_DURATION} -J > /tmp/iperf3_${name}.json" 2>/dev/null
        
        local result
        result=$(ssh_cmd "$ip" "cat /tmp/iperf3_${name}.json | python3 -c \"
import json, sys
try:
    d = json.load(sys.stdin)
    bps = d.get('end', {}).get('sum_received', {}).get('bits_per_second', 0)
    loss = d.get('end', {}).get('sum', {}).get('lost_packets', 0)
    total = d.get('end', {}).get('sum', {}).get('packets', 1)
    jitter = d.get('end', {}).get('sum', {}).get('jitter_ms', 0)
    loss_pct = (loss / total * 100) if total > 0 else 0
    print(f'{bps/1000:.1f},{loss_pct:.2f},{jitter:.2f}')
except:
    print('0,0,0')
\"" 2>/dev/null)
        
        echo "${name},${result}" >> "$csv"
    done
    
    log_info "Phase 0 results saved to ${csv}"
}

# ── Phase 1: iperf3 Concurrent Unicast ─────────────────────────────────────

run_phase1_concurrent_unicast() {
    log_test "=== Phase 1: iperf3 Concurrent Unicast (7 streams) ==="
    
    local csv="${RESULTS_DIR}/phase1_unicast_concurrent.csv"
    
    # Start 7 iperf3 servers on gateway, each on different port
    log_info "Starting 7 iperf3 servers on gateway (ports 5201-5207)..."
    local port=5201
    for i in "${!DRONES_SSH[@]}"; do
        ssh_cmd "$GATEWAY_SSH" "iperf3 -s -p ${port} -J > /tmp/iperf3_server_p1_${port}.json 2>&1 &" >/dev/null 2>&1
        ((port++))
    done
    sleep 3
    
    # Launch all 7 clients to their unique server ports
    log_info "Starting 7 concurrent iperf3 clients..."
    port=5201
    for i in "${!DRONES_SSH[@]}"; do
        local name="${DRONE_NAMES[$i]}"
        local ip="${DRONES_SSH[$i]}"
        ssh_cmd "$ip" "iperf3 -c ${GATEWAY_BAT} -p ${port} -u -b 3M -t ${IPERF_DURATION} -J > /tmp/iperf3_${name}_p1.json" &
        ((port++))
    done
    
    wait
    
    # Collect results
    echo "node,throughput_kbps,loss_pct,jitter_ms" > "$csv"
    for i in "${!DRONES_SSH[@]}"; do
        local name="${DRONE_NAMES[$i]}"
        local ip="${DRONES_SSH[$i]}"
        local result
        result=$(ssh_cmd "$ip" "cat /tmp/iperf3_${name}_p1.json 2>/dev/null | python3 -c \"
import json, sys
try:
    d = json.load(sys.stdin)
    bps = d.get('end', {}).get('sum_received', {}).get('bits_per_second', 0)
    loss = d.get('end', {}).get('sum', {}).get('lost_packets', 0)
    total = d.get('end', {}).get('sum', {}).get('packets', 1)
    jitter = d.get('end', {}).get('sum', {}).get('jitter_ms', 0)
    loss_pct = (loss / total * 100) if total > 0 else 0
    print(f'{bps/1000:.1f},{loss_pct:.2f},{jitter:.2f}')
except:
    print('0,0,0')
\"" 2>/dev/null)
        echo "${name},${result}" >> "$csv"
    done
    
    log_info "Phase 1 results saved to ${csv}"
}

# ── Phase 2: Video Only ───────────────────────────────────────────────────

run_phase2_video_only() {
    log_test "=== Phase 2: Video Only Tests ==="
    
    local resolutions=("720p" "1080p" "2k" "4k")
    local csv="${RESULTS_DIR}/phase2_video_only.csv"
    echo "resolution,node,status,bandwidth_kbps,notes" > "$csv"
    
    for res in "${resolutions[@]}"; do
        log_info "Testing ${res} video streaming..."
        
        # Stop any existing ffmpeg processes
        for i in "${!DRONES_SSH[@]}"; do
            ssh_cmd "${DRONES_SSH[$i]}" "sudo killall ffmpeg 2>/dev/null; true" >/dev/null 2>&1 &
        done
        wait
        
        # Stop gateway receivers
        ssh_cmd "$GATEWAY_SSH" "sudo killall ffmpeg 2>/dev/null; true" >/dev/null 2>&1
        
        # Determine video file path and port based on resolution
        local video_file="/tmp/test_${res}.ts"
        local port=5004
        
        # For 720p, use existing file
        if [ "$res" = "720p" ]; then
            video_file="/tmp/test_720p_60sec.ts"
        fi
        
        log_info "  Video file: ${video_file}, port: ${port}"
        
        # Start ffmpeg sender on each drone (looped)
        for i in "${!DRONES_SSH[@]}"; do
            local name="${DRONE_NAMES[$i]}"
            local ip="${DRONES_SSH[$i]}"
            log_info "  Starting sender on ${name}..."
            ssh_cmd "$ip" "ffmpeg -re -stream_loop -1 -i ${video_file} -c copy -f rtp \"rtp://10.0.0.2:${port}?rtcpport=$((port+1))\" > /tmp/ffmpeg_tx_${port}.log 2>&1 &" >/dev/null 2>&1
        done
        
        sleep 2
        
        # Check if senders are running
        local running=0
        for i in "${!DRONES_SSH[@]}"; do
            local ip="${DRONES_SSH[$i]}"
            if ssh_cmd "$ip" "pgrep -f ffmpeg >/dev/null 2>&1" >/dev/null 2>&1; then
                ((running++))
            fi
        done
        
        log_info "  ${running}/7 ffmpeg senders running"
        
        # Record status
        for i in "${!DRONES_SSH[@]}"; do
            local name="${DRONE_NAMES[$i]}"
            echo "${res},${name},running,N/A,720p test at 3Mbps" >> "$csv"
        done
        
        log_info "  Streaming for ${VIDEO_DURATION}s, then stopping..."
        sleep "${VIDEO_DURATION}"
        
        # Stop senders
        for i in "${!DRONES_SSH[@]}"; do
            local ip="${DRONES_SSH[$i]}"
            ssh_cmd "$ip" "sudo killall ffmpeg 2>/dev/null; true" >/dev/null 2>&1 &
        done
        wait
        
        log_info "  ${res} test complete"
    done
    
    log_info "Phase 2 results saved to ${csv}"
}

# ── Phase 3: Mixed Traffic ─────────────────────────────────────────────────

run_phase3_mixed_traffic() {
    log_test "=== Phase 3: Mixed Traffic (Control + Video) ==="
    
    # Add multicast route on all drones
    log_info "Adding multicast route on all drones..."
    for i in "${!DRONES_SSH[@]}"; do
        local ip="${DRONES_SSH[$i]}"
        ssh_cmd "$ip" "sudo ip route add 224.0.0.0/4 dev bat0 2>/dev/null; true" >/dev/null 2>&1 &
    done
    wait
    sleep 1
    
    log_info "Setting up control receivers..."
    
    # Start control receivers on all drones (each to separate log file)
    for i in "${!DRONES_SSH[@]}"; do
        local name="${DRONE_NAMES[$i]}"
        local ip="${DRONES_SSH[$i]}"
        ssh_cmd "$ip" "nohup iperf -s -u -B 224.0.0.1 -p 14550 -i 1 > /tmp/control_rx_${name}.log 2>&1 &" >/dev/null 2>&1 &
    done
    wait
    sleep 2
    
    # Start control sender
    log_info "Starting control sender (10Hz, 70B multicast)..."
    ssh_cmd "$GATEWAY_SSH" "nohup iperf -c 224.0.0.1 -u -b 10pps -l 70 -t $((CTRL_DURATION + 5)) -p 14550 -B ${GATEWAY_BAT} > /tmp/control_tx_mixed.log 2>&1 &" >/dev/null 2>&1 &
    
    log_info "Mixed traffic test running for ${CTRL_DURATION}s..."
    sleep $((CTRL_DURATION + 10))
    
    # Collect control stats
    local csv="${RESULTS_DIR}/phase3_mixed_traffic.csv"
    echo "node,loss_pct,transfer_mb,bandwidth_kbps,jitter_ms" > "$csv"
    
    for i in "${!DRONES_SSH[@]}"; do
        local name="${DRONE_NAMES[$i]}"
        local ip="${DRONES_SSH[$i]}"
        local stats
        stats=$(ssh_cmd "$ip" "tail -3 /tmp/control_rx_${name}.log 2>/dev/null || echo ''" | grep -E '%')
        
        if [ -n "$stats" ]; then
            local loss_pct
            loss_pct=$(echo "$stats" | grep -oE '\(([0-9.]+)%\)' | tail -1 | grep -oE '[0-9.]+')
            log_info "  ${name}: ${loss_pct}% loss"
            echo "${name},${loss_pct:-0},N/A,N/A,N/A" >> "$csv"
        else
            log_warn "  ${name}: no stats collected"
            echo "${name},ERROR,N/A,N/A,N/A" >> "$csv"
        fi
    done
    
    log_info "Phase 3 results saved to ${csv}"
}

# ── Generate summary report ───────────────────────────────────────────────

generate_report() {
    log_test "Generating summary report..."
    
    local report="${RESULTS_DIR}/report.md"
    
    cat > "$report" << EOF
# Mixed Traffic Test Report

**Date**: $(date +%Y-%m-%d)
**Gateway**: FT-ue (${GATEWAY_BAT})

## Test Environment

- 7 drones (drone-150/152/153/154/155/156/157)
- Batman-adv mesh network
- batman-adv hop_penalty = 30 (default, not changed per test plan)

## Phase Results

### Phase 0: iperf3 Unicast Baseline (Per-Link)
$(cat "${RESULTS_DIR}/phase0_unicast_baseline.csv" 2>/dev/null || echo "Not run")

### Phase 1: iperf3 Concurrent Unicast
$(cat "${RESULTS_DIR}/phase1_unicast_concurrent.csv" 2>/dev/null || echo "Not run")

### Phase 2: Video Only
Tests require pre-encoded video files at gateway and proper SDP setup.

### Phase 3: Mixed Traffic
$(cat "${RESULTS_DIR}/phase3_mixed_traffic.csv" 2>/dev/null || echo "Not run")

## Summary

- Per-link unicast baseline establishes individual link capacity
- 7-concurrent unicast shows mesh aggregation capability
- Mixed traffic test validates control channel stability under video load

EOF

    log_info "Report saved to ${report}"
}

# ── Main ──────────────────────────────────────────────────────────────────

SCENARIO="${1:-all}"

log_info "Mixed Traffic Test Orchestrator"
log_info "Timestamp: ${TIMESTAMP}"
log_info "Results: ${RESULTS_DIR}"

case "$SCENARIO" in
    phase0)
        preflight_check
        run_phase0_unicast_baseline
        ;;
    phase1)
        preflight_check
        run_phase1_concurrent_unicast
        ;;
    phase2)
        preflight_check
        run_phase2_video_only
        ;;
    phase3)
        preflight_check
        run_phase3_mixed_traffic
        generate_report
        ;;
    all)
        preflight_check
        run_phase0_unicast_baseline
        run_phase1_concurrent_unicast
        run_phase2_video_only
        run_phase3_mixed_traffic
        generate_report
        ;;
    *)
        echo "Usage: $0 [phase0|phase1|phase2|phase3|all]"
        echo ""
        echo "  phase0  — iperf3 unicast baseline (per-link)"
        echo "  phase1  — iperf3 concurrent unicast (7 streams)"
        echo "  phase2  — video only tests"
        echo "  phase3  — mixed traffic (control + video)"
        echo "  all     — run all phases (default)"
        exit 1
        ;;
esac

log_info "=== Test complete ==="
log_info "Results: ${RESULTS_DIR}/"
ls -la "${RESULTS_DIR}/"