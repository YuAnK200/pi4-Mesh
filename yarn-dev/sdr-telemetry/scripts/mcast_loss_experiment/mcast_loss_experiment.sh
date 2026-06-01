#!/bin/bash
#
# mcast_loss_experiment.sh — Standardized multicast loss experiment
# One variable at a time, reproducible, with CSV logging
#
# Usage:
#   ./mcast_loss_experiment.sh [baseline|var1|var2|var3|var4|all]
#
# Experiments:
#   baseline — drone-10 sender, 500pps, 500B
#   var1     — gateway sender, 500pps, 500B  (topology change)
#   var2     — gateway sender, 500pps, 250B  (packet size change)
#   var3     — gateway sender, 250pps, 500B  (rate change)
#   var4     — gateway sender, 500pps, 500B + buffer increase
#

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# ── Configuration ─────────────────────────────────────────────────────────

# Nodes
SENDER_BASELINE="10.101.129.10"    # drone-10
SENDER_GATEWAY="10.101.129.2"      # FT-ue gateway
SENDER_BASELINE_BAT="10.0.0.10"
SENDER_GATEWAY_BAT="10.0.0.2"

RECEIVERS=(
    "10.101.129.11"
    "10.101.129.150"
    "10.101.129.153"
    "10.101.129.154"
    "10.101.129.155"
    "10.101.129.156"
    "10.101.129.157"
)

RECEIVER_NAMES=(
    "drone-11"
    "drone-150"
    "drone-153"
    "drone-154"
    "drone-155"
    "drone-156"
    "drone-157"
)

RECEIVERS_BAT=(
    "10.0.0.11"
    "10.0.0.150"
    "10.0.0.153"
    "10.0.0.154"
    "10.0.0.155"
    "10.0.0.156"
    "10.0.0.157"
)

# Test parameters
MCAST_ADDR="224.0.0.1"
MCAST_PORT=5001
DURATION=30

# SSH user
SSH_USER="k200"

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

# ── Results directory ─────────────────────────────────────────────────────

TIMESTAMP=$(date +%Y%m%d_%H%M%S)
RESULTS_DIR="${SCRIPT_DIR}/results/mcast_loss_experiment_${TIMESTAMP}"
mkdir -p "${RESULTS_DIR}"

# CSV header
echo "experiment,node,loss_pct,transfer_mb,bandwidth_kbps,jitter_ms,total_packets,lost_packets" \
    > "${RESULTS_DIR}/summary.csv"

log_info "Results directory: ${RESULTS_DIR}"

# ── Helper functions ──────────────────────────────────────────────────────

ssh_cmd() {
    local ip="$1"
    local cmd="$2"
    ssh -o StrictHostKeyChecking=no -o ConnectTimeout=5 "${SSH_USER}@${ip}" "$cmd" 2>&1
}

stop_all_iperf() {
    log_info "Stopping all iperf processes..."
    for ip in "${RECEIVERS[@]}" "$SENDER_BASELINE" "$SENDER_GATEWAY"; do
        ssh_cmd "$ip" "sudo killall -9 iperf 2>/dev/null; true" >/dev/null 2>&1 &
    done
    wait
    sleep 1
}

setup_receiver() {
    local ip="$1"
    ssh_cmd "$ip" "sudo rm -f /tmp/mcast_rx.txt; nohup iperf -s -u -B ${MCAST_ADDR} -p ${MCAST_PORT} -i 1 > /tmp/mcast_rx.txt 2>&1 &" >/dev/null 2>&1
}

setup_all_receivers() {
    log_info "Setting up receivers..."
    for ip in "${RECEIVERS[@]}"; do
        setup_receiver "$ip"
    done
    sleep 2
    
    # Verify
    log_info "Verifying receivers..."
    for ip in "${RECEIVERS[@]}"; do
        local running
        running=$(ssh_cmd "$ip" "pgrep -c iperf 2>/dev/null || echo 0")
        if [ "$running" -gt 0 ]; then
            log_info "  ✓ $ip receiver running"
        else
            log_warn "  ✗ $ip receiver NOT running"
        fi
    done
}

run_sender() {
    local sender_ip="$1"
    local sender_bat="$2"
    local pps="$3"
    local pkt_size="$4"
    local exp_name="$5"
    
    log_test "Running ${exp_name}: ${sender_bat} → ${pps}pps, ${pkt_size}B, ${DURATION}s"
    
    # Run sender and capture output locally
    ssh_cmd "$sender_ip" "sudo iperf -c ${MCAST_ADDR} -u -b ${pps}pps -l ${pkt_size} -t ${DURATION} -p ${MCAST_PORT} -B ${sender_bat}" \
        > "${RESULTS_DIR}/${exp_name}_sender.log" 2>&1 &
    local sender_pid=$!
    
    log_info "Sender PID: $sender_pid, waiting ${DURATION}s..."
    sleep $((DURATION + 5))
    wait $sender_pid 2>/dev/null || true
    
    log_info "Sender finished"
}

collect_results() {
    local exp_name="$1"
    local sender_bat="$2"
    
    log_info "Collecting results for ${exp_name}..."
    
    # Save raw logs
    local raw_log="${RESULTS_DIR}/${exp_name}_raw.log"
    echo "=== ${exp_name} ===" > "$raw_log"
    echo "Sender: ${sender_bat}" >> "$raw_log"
    echo "Timestamp: $(date)" >> "$raw_log"
    echo "" >> "$raw_log"
    
    for i in "${!RECEIVERS[@]}"; do
        local ip="${RECEIVERS[$i]}"
        local name="${RECEIVER_NAMES[$i]}"
        
        echo "--- ${name} (${ip}) ---" >> "$raw_log"
        local rx_output
        rx_output=$(ssh_cmd "$ip" "sudo tail -5 /tmp/mcast_rx.txt" 2>&1)
        echo "$rx_output" >> "$raw_log"
        echo "" >> "$raw_log"
        
        # Parse loss percentage from output - get the summary line (contains "0.0000-" and "%)")
        local loss_line
        loss_line=$(echo "$rx_output" | grep -E '0\.0000-[0-9]+\.[0-9]+.*%' | tail -1)
        
        if [ -n "$loss_line" ]; then
            # Use awk to extract fields reliably
            local loss_pct transfer_mb bandwidth_mbps jitter_ms lost_packets total_packets
            
            # Extract loss percentage: format is "123/456 (78%)" or "(1.3%)"
            loss_pct=$(echo "$loss_line" | awk '{
                for(i=1;i<=NF;i++) {
                    if ($i ~ /^\([0-9]+(\.[0-9]+)?%\)$/) {
                        gsub(/[()%]/, "", $i)
                        print $i
                        break
                    }
                }
            }')
            
            # Extract transfer (MBytes)
            transfer_mb=$(echo "$loss_line" | awk '{
                for(i=1;i<=NF;i++) {
                    if ($i == "MBytes") {
                        print $(i-1)
                        break
                    }
                }
            }')
            
            # Extract bandwidth (Mbits/sec)
            bandwidth_mbps=$(echo "$loss_line" | awk '{
                for(i=1;i<=NF;i++) {
                    if ($i == "Mbits/sec") {
                        print $(i-1)
                        break
                    }
                }
            }')
            
            # If bandwidth is in Kbits/sec
            if [ -z "$bandwidth_mbps" ]; then
                local bandwidth_kbps_temp
                bandwidth_kbps_temp=$(echo "$loss_line" | awk '{
                    for(i=1;i<=NF;i++) {
                        if ($i == "Kbits/sec") {
                            print $(i-1)
                            break
                        }
                    }
                }')
                if [ -n "$bandwidth_kbps_temp" ]; then
                    bandwidth_mbps=$(echo "scale=3; $bandwidth_kbps_temp / 1000" | bc 2>/dev/null || echo "0.$bandwidth_kbps_temp")
                fi
            fi
            
            # Extract jitter (ms)
            jitter_ms=$(echo "$loss_line" | awk '{
                for(i=1;i<=NF;i++) {
                    if ($i == "ms") {
                        print $(i-1)
                        break
                    }
                }
            }')
            
            # Extract lost/total: format is "123/456"
            local lost_total_str
            lost_total_str=$(echo "$loss_line" | awk '{
                for(i=1;i<=NF;i++) {
                    if ($i ~ /^[0-9]+\/[0-9]+$/) {
                        print $i
                        break
                    }
                }
            }')
            lost_packets="${lost_total_str%/*}"
            total_packets="${lost_total_str#*/}"
            
            # Write to CSV
            echo "${exp_name},${name},${loss_pct:-N/A},${transfer_mb:-N/A},${bandwidth_mbps:-N/A},${jitter_ms:-N/A},${total_packets:-N/A},${lost_packets:-N/A}" \
                >> "${RESULTS_DIR}/summary.csv"
            
            log_info "  ${name}: ${loss_pct}% loss"
        else
            log_warn "  ${name}: Could not parse results"
            echo "${exp_name},${name},ERROR,ERROR,ERROR,ERROR,ERROR,ERROR" \
                >> "${RESULTS_DIR}/summary.csv"
        fi
    done
}

# ── Experiments ───────────────────────────────────────────────────────────

run_baseline() {
    log_test "=== BASELINE TEST ==="
    stop_all_iperf
    setup_all_receivers
    run_sender "$SENDER_BASELINE" "$SENDER_BASELINE_BAT" 500 500 "baseline"
    collect_results "baseline" "$SENDER_BASELINE_BAT"
    stop_all_iperf
}

run_var1() {
    log_test "=== VAR1: Sender = Gateway (10.0.0.2) ==="
    stop_all_iperf
    setup_all_receivers
    run_sender "$SENDER_GATEWAY" "$SENDER_GATEWAY_BAT" 500 500 "var1_gateway_sender"
    collect_results "var1_gateway_sender" "$SENDER_GATEWAY_BAT"
    stop_all_iperf
}

run_var2() {
    log_test "=== VAR2: Packet Size = 250B ==="
    stop_all_iperf
    setup_all_receivers
    run_sender "$SENDER_GATEWAY" "$SENDER_GATEWAY_BAT" 500 250 "var2_pkt_size_250b"
    collect_results "var2_pkt_size_250b" "$SENDER_GATEWAY_BAT"
    stop_all_iperf
}

run_var3() {
    log_test "=== VAR3: Rate = 250pps ==="
    stop_all_iperf
    setup_all_receivers
    run_sender "$SENDER_GATEWAY" "$SENDER_GATEWAY_BAT" 250 500 "var3_rate_250pps"
    collect_results "var3_rate_250pps" "$SENDER_GATEWAY_BAT"
    stop_all_iperf
}

run_var4() {
    log_test "=== VAR4: Buffer Increase ==="
    
    # Apply buffer increase
    log_info "Applying buffer increase on all nodes..."
    for ip in "${RECEIVERS[@]}" "$SENDER_GATEWAY"; do
        ssh_cmd "$ip" "sudo sysctl -w net.core.rmem_max=16777216; sudo sysctl -w net.core.wmem_max=16777216; sudo sysctl -w net.core.rmem_default=262144; sudo sysctl -w net.core.wmem_default=262144; sudo ip link set bat0 qlen 5000" >/dev/null 2>&1
    done
    
    stop_all_iperf
    setup_all_receivers
    run_sender "$SENDER_GATEWAY" "$SENDER_GATEWAY_BAT" 500 500 "var4_buffer_increase"
    collect_results "var4_buffer_increase" "$SENDER_GATEWAY_BAT"
    stop_all_iperf
    
    # Rollback buffer
    log_info "Rolling back buffer sizes..."
    for ip in "${RECEIVERS[@]}" "$SENDER_GATEWAY"; do
        ssh_cmd "$ip" "sudo sysctl -w net.core.rmem_max=212992; sudo sysctl -w net.core.wmem_max=212992; sudo sysctl -w net.core.rmem_default=212992; sudo sysctl -w net.core.wmem_default=212992; sudo ip link set bat0 qlen 1000" >/dev/null 2>&1
    done
}

# ── Unicast replication helpers ───────────────────────────────────────────

setup_unicast_receivers() {
    log_info "Setting up unicast receivers (each on unique port)..."
    local port=5001
    for i in "${!RECEIVERS[@]}"; do
        local ip="${RECEIVERS[$i]}"
        local name="${RECEIVER_NAMES[$i]}"
        ssh_cmd "$ip" "sudo rm -f /tmp/unicast_rx_${port}.txt; nohup iperf -s -u -p ${port} -i 1 > /tmp/unicast_rx_${port}.txt 2>&1 &" >/dev/null 2>&1
        log_info "  ${name} (${ip}): port ${port}"
        ((port++))
    done
    sleep 2
}

run_unicast_senders() {
    local sender_ip="$1"
    local sender_bat="$2"
    local pps="$3"
    local pkt_size="$4"
    local exp_name="$5"
    
    log_test "Running ${exp_name}: ${sender_bat} → 7 unicast streams, ${pps}pps, ${pkt_size}B each"
    
    # Start 7 parallel iperf clients
    local port=5001
    for i in "${!RECEIVERS[@]}"; do
        local rx_bat="${RECEIVERS_BAT[$i]}"
        ssh_cmd "$sender_ip" "sudo nohup iperf -c ${rx_bat} -u -b ${pps}pps -l ${pkt_size} -t ${DURATION} -p ${port} -B ${sender_bat} > /tmp/unicast_tx_${port}.txt 2>&1 &" >/dev/null 2>&1
        ((port++))
    done
    
    log_info "7 unicast senders started, waiting ${DURATION}s..."
    sleep $((DURATION + 5))
    log_info "Unicast senders finished"
}

collect_unicast_results() {
    local exp_name="$1"
    local sender_bat="$2"
    
    log_info "Collecting results for ${exp_name}..."
    
    local raw_log="${RESULTS_DIR}/${exp_name}_raw.log"
    echo "=== ${exp_name} ===" > "$raw_log"
    echo "Sender: ${sender_bat}" >> "$raw_log"
    echo "Timestamp: $(date)" >> "$raw_log"
    echo "" >> "$raw_log"
    
    local port=5001
    for i in "${!RECEIVERS[@]}"; do
        local ip="${RECEIVERS[$i]}"
        local name="${RECEIVER_NAMES[$i]}"
        
        echo "--- ${name} (${ip}): port ${port} ---" >> "$raw_log"
        local rx_output
        rx_output=$(ssh_cmd "$ip" "sudo tail -5 /tmp/unicast_rx_${port}.txt" 2>&1)
        echo "$rx_output" >> "$raw_log"
        echo "" >> "$raw_log"
        
        # Parse loss from output
        local loss_line
        loss_line=$(echo "$rx_output" | grep -E '0\.0000-[0-9]+\.[0-9]+.*%' | tail -1)
        
        if [ -n "$loss_line" ]; then
            local loss_pct transfer_mb bandwidth_mbps jitter_ms lost_packets total_packets
            
            loss_pct=$(echo "$loss_line" | awk '{
                for(i=1;i<=NF;i++) {
                    if ($i ~ /^\([0-9]+(\.[0-9]+)?%\)$/) {
                        gsub(/[()%]/, "", $i)
                        print $i
                        break
                    }
                }
            }')
            
            transfer_mb=$(echo "$loss_line" | awk '{
                for(i=1;i<=NF;i++) {
                    if ($i == "MBytes") { print $(i-1); break }
                }
            }')
            
            bandwidth_mbps=$(echo "$loss_line" | awk '{
                for(i=1;i<=NF;i++) {
                    if ($i == "Mbits/sec") { print $(i-1); break }
                }
            }')
            
            if [ -z "$bandwidth_mbps" ]; then
                local bandwidth_kbps_temp
                bandwidth_kbps_temp=$(echo "$loss_line" | awk '{
                    for(i=1;i<=NF;i++) {
                        if ($i == "Kbits/sec") { print $(i-1); break }
                    }
                }')
                if [ -n "$bandwidth_kbps_temp" ]; then
                    bandwidth_mbps=$(echo "scale=3; $bandwidth_kbps_temp / 1000" | bc 2>/dev/null || echo "0.$bandwidth_kbps_temp")
                fi
            fi
            
            jitter_ms=$(echo "$loss_line" | awk '{
                for(i=1;i<=NF;i++) {
                    if ($i == "ms") { print $(i-1); break }
                }
            }')
            
            local lost_total_str
            lost_total_str=$(echo "$loss_line" | awk '{
                for(i=1;i<=NF;i++) {
                    if ($i ~ /^[0-9]+\/[0-9]+$/) { print $i; break }
                }
            }')
            lost_packets="${lost_total_str%/*}"
            total_packets="${lost_total_str#*/}"
            
            echo "${exp_name},${name},${loss_pct:-N/A},${transfer_mb:-N/A},${bandwidth_mbps:-N/A},${jitter_ms:-N/A},${total_packets:-N/A},${lost_packets:-N/A}" \
                >> "${RESULTS_DIR}/summary.csv"
            
            log_info "  ${name}: ${loss_pct}% loss"
        else
            log_warn "  ${name}: Could not parse results"
            echo "${exp_name},${name},ERROR,ERROR,ERROR,ERROR,ERROR,ERROR" \
                >> "${RESULTS_DIR}/summary.csv"
        fi
        
        ((port++))
    done
}

run_var5() {
    log_test "=== VAR5: Unicast Replication (1→7) ==="
    
    stop_all_iperf
    setup_unicast_receivers
    run_unicast_senders "$SENDER_GATEWAY" "$SENDER_GATEWAY_BAT" 500 500 "var5_unicast_replication"
    collect_unicast_results "var5_unicast_replication" "$SENDER_GATEWAY_BAT"
    stop_all_iperf
}

run_var6() {
    log_test "=== VAR6: Time-Division Scheduling ==="
    
    stop_all_iperf
    setup_all_receivers
    
    log_info "Phase 1: multicast 15s..."
    run_sender "$SENDER_GATEWAY" "$SENDER_GATEWAY_BAT" 500 500 "var6_time_division_p1"
    
    # Wait for first phase to complete (it's blocking)
    log_info "Phase 2: idle 5s..."
    sleep 5
    
    log_info "Phase 3: multicast 15s..."
    run_sender "$SENDER_GATEWAY" "$SENDER_GATEWAY_BAT" 500 500 "var6_time_division_p3"
    
    # Collect final results (receivers have been running continuously)
    log_info "Collecting final results..."
    collect_results "var6_time_division" "$SENDER_GATEWAY_BAT"
    stop_all_iperf
}

run_var7() {
    log_test "=== VAR7: Lower hop_penalty to 5 ==="
    
    # Apply hop penalty change on all nodes
    log_info "Changing hop_penalty to 5 on all nodes..."
    for ip in "${RECEIVERS[@]}" "$SENDER_GATEWAY"; do
        ssh_cmd "$ip" "sudo /usr/sbin/batctl meshif bat0 hop_penalty 5" >/dev/null 2>&1
    done
    
    # Wait for routing to converge
    log_info "Waiting 10s for routing convergence..."
    sleep 10
    
    stop_all_iperf
    setup_all_receivers
    run_sender "$SENDER_GATEWAY" "$SENDER_GATEWAY_BAT" 500 500 "var7_low_hop_penalty"
    collect_results "var7_low_hop_penalty" "$SENDER_GATEWAY_BAT"
    stop_all_iperf
    
    # Rollback hop penalty
    log_info "Rolling back hop_penalty to 30..."
    for ip in "${RECEIVERS[@]}" "$SENDER_GATEWAY"; do
        ssh_cmd "$ip" "sudo /usr/sbin/batctl meshif bat0 hop_penalty 30" >/dev/null 2>&1
    done
    sleep 5
}

run_var8() {
    log_test "=== VAR8: Hybrid (Center via Multicast, Edge via Unicast) ==="
    
    stop_all_iperf
    
    # Center nodes: 154, 155, 156 (multicast)
    local center_nodes=("10.101.129.154" "10.101.129.155" "10.101.129.156")
    local center_names=("drone-154" "drone-155" "drone-156")
    local center_bat=("10.0.0.154" "10.0.0.155" "10.0.0.156")
    
    # Edge nodes: 150, 153, 157 (unicast)
    local edge_nodes=("10.101.129.150" "10.101.129.153" "10.101.129.157")
    local edge_names=("drone-150" "drone-153" "drone-157")
    local edge_bat=("10.0.0.150" "10.0.0.153" "10.0.0.157")
    
    log_info "Setup center nodes (multicast)..."
    for ip in "${center_nodes[@]}"; do
        setup_receiver "$ip"
    done
    
    log_info "Setup edge nodes (unicast on ports 5002-5004)..."
    local port=5002
    for ip in "${edge_nodes[@]}"; do
        ssh_cmd "$ip" "sudo rm -f /tmp/unicast_rx_${port}.txt; nohup iperf -s -u -p ${port} -i 1 > /tmp/unicast_rx_${port}.txt 2>&1 &" >/dev/null 2>&1
        log_info "  ${ip}: port ${port}"
        ((port++))
    done
    sleep 2
    
    # Start multicast sender
    log_test "Starting multicast sender (center nodes)..."
    ssh_cmd "$SENDER_GATEWAY" "sudo iperf -c ${MCAST_ADDR} -u -b 500pps -l 500 -t ${DURATION} -p ${MCAST_PORT} -B ${SENDER_GATEWAY_BAT}" \
        > "${RESULTS_DIR}/var8_hybrid_mcast_sender.log" 2>&1 &
    local mcast_pid=$!
    
    # Start unicast senders to edge nodes
    log_test "Starting unicast senders (edge nodes)..."
    port=5002
    for i in "${!edge_nodes[@]}"; do
        local rx_bat="${edge_bat[$i]}"
        ssh_cmd "$SENDER_GATEWAY" "sudo nohup iperf -c ${rx_bat} -u -b 500pps -l 500 -t ${DURATION} -p ${port} -B ${SENDER_GATEWAY_BAT} > /tmp/unicast_tx_${port}.txt 2>&1 &" >/dev/null 2>&1
        ((port++))
    done
    
    log_info "Hybrid senders started, waiting ${DURATION}s..."
    sleep $((DURATION + 5))
    wait $mcast_pid 2>/dev/null || true
    log_info "Hybrid senders finished"
    
    # Collect results for center nodes
    log_info "Collecting center node (multicast) results..."
    local raw_log="${RESULTS_DIR}/var8_hybrid_raw.log"
    echo "=== var8_hybrid ===" > "$raw_log"
    echo "Timestamp: $(date)" >> "$raw_log"
    echo "" >> "$raw_log"
    
    for i in "${!center_nodes[@]}"; do
        local ip="${center_nodes[$i]}"
        local name="${center_names[$i]}"
        
        echo "--- ${name} (${ip}) multicast ---" >> "$raw_log"
        local rx_output
        rx_output=$(ssh_cmd "$ip" "sudo tail -5 /tmp/mcast_rx.txt" 2>&1)
        echo "$rx_output" >> "$raw_log"
        echo "" >> "$raw_log"
        
        local loss_line
        loss_line=$(echo "$rx_output" | grep -E '0\.0000-[0-9]+\.[0-9]+.*%' | tail -1)
        
        if [ -n "$loss_line" ]; then
            local loss_pct transfer_mb bandwidth_mbps jitter_ms lost_packets total_packets
            
            loss_pct=$(echo "$loss_line" | awk '{
                for(i=1;i<=NF;i++) {
                    if ($i ~ /^\([0-9]+(\.[0-9]+)?%\)$/) {
                        gsub(/[()%]/, "", $i)
                        print $i
                        break
                    }
                }
            }')
            
            transfer_mb=$(echo "$loss_line" | awk '{ for(i=1;i<=NF;i++) { if ($i == "MBytes") { print $(i-1); break } } }')
            bandwidth_mbps=$(echo "$loss_line" | awk '{ for(i=1;i<=NF;i++) { if ($i == "Mbits/sec") { print $(i-1); break } } }')
            if [ -z "$bandwidth_mbps" ]; then
                local bw_kbps
                bw_kbps=$(echo "$loss_line" | awk '{ for(i=1;i<=NF;i++) { if ($i == "Kbits/sec") { print $(i-1); break } } }')
                [ -n "$bw_kbps" ] && bandwidth_mbps=$(echo "scale=3; $bw_kbps / 1000" | bc 2>/dev/null || echo "0")
            fi
            jitter_ms=$(echo "$loss_line" | awk '{ for(i=1;i<=NF;i++) { if ($i == "ms") { print $(i-1); break } } }')
            local lt_str
            lt_str=$(echo "$loss_line" | awk '{ for(i=1;i<=NF;i++) { if ($i ~ /^[0-9]+\/[0-9]+$/) { print $i; break } } }')
            lost_packets="${lt_str%/*}"
            total_packets="${lt_str#*/}"
            
            echo "var8_hybrid,${name},${loss_pct:-N/A},${transfer_mb:-N/A},${bandwidth_mbps:-N/A},${jitter_ms:-N/A},${total_packets:-N/A},${lost_packets:-N/A}" \
                >> "${RESULTS_DIR}/summary.csv"
            log_info "  ${name} (multicast): ${loss_pct}% loss"
        else
            echo "var8_hybrid,${name},ERROR,ERROR,ERROR,ERROR,ERROR,ERROR" >> "${RESULTS_DIR}/summary.csv"
            log_warn "  ${name}: Could not parse"
        fi
    done
    
    # Collect results for edge nodes
    log_info "Collecting edge node (unicast) results..."
    port=5002
    for i in "${!edge_nodes[@]}"; do
        local ip="${edge_nodes[$i]}"
        local name="${edge_names[$i]}"
        
        echo "--- ${name} (${ip}) unicast port ${port} ---" >> "$raw_log"
        local rx_output
        rx_output=$(ssh_cmd "$ip" "sudo tail -5 /tmp/unicast_rx_${port}.txt" 2>&1)
        echo "$rx_output" >> "$raw_log"
        echo "" >> "$raw_log"
        
        local loss_line
        loss_line=$(echo "$rx_output" | grep -E '0\.0000-[0-9]+\.[0-9]+.*%' | tail -1)
        
        if [ -n "$loss_line" ]; then
            local loss_pct transfer_mb bandwidth_mbps jitter_ms lost_packets total_packets
            loss_pct=$(echo "$loss_line" | awk '{
                for(i=1;i<=NF;i++) {
                    if ($i ~ /^\([0-9]+(\.[0-9]+)?%\)$/) {
                        gsub(/[()%]/, "", $i)
                        print $i
                        break
                    }
                }
            }')
            transfer_mb=$(echo "$loss_line" | awk '{ for(i=1;i<=NF;i++) { if ($i == "MBytes") { print $(i-1); break } } }')
            bandwidth_mbps=$(echo "$loss_line" | awk '{ for(i=1;i<=NF;i++) { if ($i == "Mbits/sec") { print $(i-1); break } } }')
            if [ -z "$bandwidth_mbps" ]; then
                local bw_kbps
                bw_kbps=$(echo "$loss_line" | awk '{ for(i=1;i<=NF;i++) { if ($i == "Kbits/sec") { print $(i-1); break } } }')
                [ -n "$bw_kbps" ] && bandwidth_mbps=$(echo "scale=3; $bw_kbps / 1000" | bc 2>/dev/null || echo "0")
            fi
            jitter_ms=$(echo "$loss_line" | awk '{ for(i=1;i<=NF;i++) { if ($i == "ms") { print $(i-1); break } } }')
            local lt_str
            lt_str=$(echo "$loss_line" | awk '{ for(i=1;i<=NF;i++) { if ($i ~ /^[0-9]+\/[0-9]+$/) { print $i; break } } }')
            lost_packets="${lt_str%/*}"
            total_packets="${lt_str#*/}"
            
            echo "var8_hybrid,${name},${loss_pct:-N/A},${transfer_mb:-N/A},${bandwidth_mbps:-N/A},${jitter_ms:-N/A},${total_packets:-N/A},${lost_packets:-N/A}" \
                >> "${RESULTS_DIR}/summary.csv"
            log_info "  ${name} (unicast): ${loss_pct}% loss"
        else
            echo "var8_hybrid,${name},ERROR,ERROR,ERROR,ERROR,ERROR,ERROR" >> "${RESULTS_DIR}/summary.csv"
            log_warn "  ${name}: Could not parse"
        fi
        
        ((port++))
    done
    
    stop_all_iperf
}

run_var9() {
    log_test "=== VAR9: Enable RTS/CTS ==="
    
    # Enable RTS on all nodes
    log_info "Enabling RTS/CTS (threshold=500) on all nodes..."
    for ip in "${RECEIVERS[@]}" "$SENDER_GATEWAY"; do
        ssh_cmd "$ip" "sudo /usr/sbin/iw phy0 set rts 500" >/dev/null 2>&1
    done
    sleep 2
    
    stop_all_iperf
    setup_all_receivers
    run_sender "$SENDER_GATEWAY" "$SENDER_GATEWAY_BAT" 500 500 "var9_rts_cts"
    collect_results "var9_rts_cts" "$SENDER_GATEWAY_BAT"
    stop_all_iperf
    
    # Rollback RTS
    log_info "Rolling back RTS..."
    for ip in "${RECEIVERS[@]}" "$SENDER_GATEWAY"; do
        ssh_cmd "$ip" "sudo /usr/sbin/iw phy0 set rts off" >/dev/null 2>&1
    done
}

run_var10() {
    log_test "=== VAR10: Increase Retry Limit ==="
    
    # Increase retry limit on all nodes
    log_info "Setting retry limit (short=16, long=16) on all nodes..."
    for ip in "${RECEIVERS[@]}" "$SENDER_GATEWAY"; do
        ssh_cmd "$ip" "sudo /usr/sbin/iw phy0 set retry short 16 long 16" >/dev/null 2>&1
    done
    sleep 2
    
    stop_all_iperf
    setup_all_receivers
    run_sender "$SENDER_GATEWAY" "$SENDER_GATEWAY_BAT" 500 500 "var10_retry_limit"
    collect_results "var10_retry_limit" "$SENDER_GATEWAY_BAT"
    stop_all_iperf
    
    # Rollback retry limit
    log_info "Rolling back retry limit..."
    for ip in "${RECEIVERS[@]}" "$SENDER_GATEWAY"; do
        ssh_cmd "$ip" "sudo /usr/sbin/iw phy0 set retry short 7 long 4" >/dev/null 2>&1
    done
}

run_var11() {
    log_test "=== VAR11: Increase Coverage Class ==="
    
    # Increase coverage class on all nodes
    log_info "Setting coverage class=30 on all nodes..."
    for ip in "${RECEIVERS[@]}" "$SENDER_GATEWAY"; do
        ssh_cmd "$ip" "sudo /usr/sbin/iw phy0 set coverage 30" >/dev/null 2>&1
    done
    sleep 2
    
    stop_all_iperf
    setup_all_receivers
    run_sender "$SENDER_GATEWAY" "$SENDER_GATEWAY_BAT" 500 500 "var11_coverage_class"
    collect_results "var11_coverage_class" "$SENDER_GATEWAY_BAT"
    stop_all_iperf
    
    # Rollback coverage class
    log_info "Rolling back coverage class..."
    for ip in "${RECEIVERS[@]}" "$SENDER_GATEWAY"; do
        ssh_cmd "$ip" "sudo /usr/sbin/iw phy0 set coverage 0" >/dev/null 2>&1
    done
}

run_var12() {
    log_test "=== VAR12: Combined (RTS + Retry + Coverage) ==="
    
    # Apply all WiFi optimizations
    log_info "Applying combined WiFi optimizations..."
    for ip in "${RECEIVERS[@]}" "$SENDER_GATEWAY"; do
        ssh_cmd "$ip" "sudo /usr/sbin/iw phy0 set rts 500" >/dev/null 2>&1
        ssh_cmd "$ip" "sudo /usr/sbin/iw phy0 set retry short 16 long 16" >/dev/null 2>&1
        ssh_cmd "$ip" "sudo /usr/sbin/iw phy0 set coverage 30" >/dev/null 2>&1
    done
    sleep 2
    
    stop_all_iperf
    setup_all_receivers
    run_sender "$SENDER_GATEWAY" "$SENDER_GATEWAY_BAT" 500 500 "var12_combined_wifi"
    collect_results "var12_combined_wifi" "$SENDER_GATEWAY_BAT"
    stop_all_iperf
    
    # Rollback all
    log_info "Rolling back all WiFi settings..."
    for ip in "${RECEIVERS[@]}" "$SENDER_GATEWAY"; do
        ssh_cmd "$ip" "sudo /usr/sbin/iw phy0 set rts off" >/dev/null 2>&1
        ssh_cmd "$ip" "sudo /usr/sbin/iw phy0 set retry short 7 long 4" >/dev/null 2>&1
        ssh_cmd "$ip" "sudo /usr/sbin/iw phy0 set coverage 0" >/dev/null 2>&1
    done
}

# ── Comparison report ─────────────────────────────────────────────────────

generate_report() {
    log_test "Generating comparison report..."
    
    local report="${RESULTS_DIR}/comparison_report.md"
    
    cat > "$report" << 'EOF'
# Multicast Loss Experiment Report

## Experiment Design
- **Principle**: One variable at a time
- **Baseline**: drone-10 (10.0.0.10) sender, 500pps, 500B
- **Variables**:
  1. Sender position (drone-10 → gateway)
  2. Packet size (500B → 250B)
  3. Packet rate (500pps → 250pps)
  4. Buffer size (default → increased)

## Results Summary

EOF

    # Add CSV data as table
    echo "" >> "$report"
    echo "| Experiment | Node | Loss % | Transfer (MB) | Bandwidth (Mbps) |" >> "$report"
    echo "|------------|------|--------|---------------|------------------|" >> "$report"
    
    tail -n +2 "${RESULTS_DIR}/summary.csv" | while IFS=, read -r exp node loss transfer bw jitter total lost; do
        echo "| ${exp} | ${node} | ${loss} | ${transfer} | ${bw} |" >> "$report"
    done
    
    echo "" >> "$report"
    echo "## Analysis" >> "$report"
    echo "" >> "$report"
    echo "See ${RESULTS_DIR}/summary.csv for raw data." >> "$report"
    
    log_info "Report saved to ${report}"
}

# ── Main ──────────────────────────────────────────────────────────────────

EXPERIMENT="${1:-all}"

log_info "Multicast Loss Experiment"
log_info "Timestamp: ${TIMESTAMP}"
log_info "Results: ${RESULTS_DIR}"

case "$EXPERIMENT" in
    baseline)
        run_baseline
        ;;
    var1)
        run_var1
        ;;
    var2)
        run_var2
        ;;
    var3)
        run_var3
        ;;
    var4)
        run_var4
        ;;
    var5)
        run_var5
        ;;
    var6)
        run_var6
        ;;
    var7)
        run_var7
        ;;
    var8)
        run_var8
        ;;
    var9)
        run_var9
        ;;
    var10)
        run_var10
        ;;
    var11)
        run_var11
        ;;
    var12)
        run_var12
        ;;
    all)
        run_baseline
        run_var1
        run_var2
        run_var3
        run_var4
        run_var5
        run_var6
        run_var7
        run_var8
        run_var9
        run_var10
        run_var11
        run_var12
        generate_report
        ;;
    *)
        echo "Usage: $0 [baseline|var1|var2|var3|var4|var5|var6|var7|var8|var9|var10|var11|var12|all]"
        echo ""
        echo "Experiments:"
        echo "  baseline — drone-10 sender, 500pps, 500B"
        echo "  var1     — gateway sender, 500pps, 500B"
        echo "  var2     — gateway sender, 500pps, 250B"
        echo "  var3     — gateway sender, 250pps, 500B"
        echo "  var4     — gateway sender, 500pps, 500B + buffer increase"
        echo "  var5     — gateway → 7 unicast streams, 500pps each"
        echo "  var6     — time-division: 15s on / 5s off / 15s on"
        echo "  var7     — lower hop_penalty to 5, gateway sender, 500pps, 500B"
        echo "  var8     — hybrid: center nodes multicast, edge nodes unicast"
        echo "  var9     — enable RTS/CTS (threshold=500)"
        echo "  var10    — increase retry limit (short=16, long=16)"
        echo "  var11    — increase coverage class (30)"
        echo "  var12    — combined WiFi optimizations (RTS + retry + coverage)"
        echo "  all      — Run all experiments sequentially"
        exit 1
        ;;
esac

log_info "=== Experiment complete ==="
log_info "Results: ${RESULTS_DIR}/"
ls -la "${RESULTS_DIR}/"
