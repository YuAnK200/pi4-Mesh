#!/bin/bash
# Multicast Multi-hop Performance Test Script
# Test Plan: 20260317_unicast_multicast_plan.md
# Usage: 
#   ./multicast_iperf_test.sh --category all      # Run all tests
#   ./multicast_iperf_test.sh --category ping      # Quick ping test
#   ./multicast_iperf_test.sh --status             # Show progress

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BASE_DIR="${SCRIPT_DIR}/results"
RESULTS_DIR=""
DURATION=30
PORT=5001
ITERATIONS=10
CATEGORY="all"
MCAST_ADDR="224.0.0.1"

declare -A DRONES=(
    ["15"]="drone-15:10.101.129.15:10.0.0.15"
    ["11"]="drone-11:10.101.129.11:10.0.0.11"
    ["10"]="drone-10:10.101.129.10:10.0.0.10"
    ["5"]="drone-05:10.101.129.5:10.0.0.5"
    ["16"]="drone-16:10.101.129.16:10.0.0.16"
)

# New topology: 15 → 11 → 16 → 5 → 10
# Sender: drone-15, Receivers: 11, 16, 5, 10
declare -A HOPS=(
    ["1"]="15:11"
    ["2"]="15:16"
    ["3"]="15:5"
    ["4"]="15:10"
)

RED='\033[0;31m'
GREEN='\033[0;32m'
BLUE='\033[0;34m'
YELLOW='\033[1;33m'
NC='\033[0m'

log_info() { 
    echo -e "${GREEN}[INFO]${NC} $1" 
    echo "$(date '+%Y-%m-%d %H:%M:%S') [INFO] $1" >> ${RESULTS_DIR}/test.log
}
log_test() { 
    echo -e "${BLUE}[TEST]${NC} $1" 
    echo "$(date '+%Y-%m-%d %H:%M:%S') [TEST] $1" >> ${RESULTS_DIR}/test.log
}

get_mgmt_ip() {
    local val="${DRONES[$1]}"
    echo "$val" | cut -d: -f2
}

get_batman_ip() {
    local val="${DRONES[$1]}"
    echo "$val" | cut -d: -f3
}

parse_args() {
    while [[ $# -gt 0 ]]; do
        case $1 in
            --category)
                CATEGORY=$2
                shift 2
                ;;
            --iterations)
                ITERATIONS=$2
                shift 2
                ;;
            --duration)
                DURATION=$2
                shift 2
                ;;
            --status)
                show_status
                exit 0
                ;;
            --help|-h)
                echo "Usage: $0 [options]"
                echo "  --category [ping|100_500|100_1000|100_1400|250_500|250_1000|250_1400|500_500|500_1000|500_1100|500_1200|500_1300|500_1400|1000_500|1000_1000|1000_1100|1000_1200|1000_1300|1000_1400|2000_500|2000_1000|2000_1100|2000_1200|2000_1300|2000_1400|4000_500|4000_1000|1000_1400|2000_1400|4000_1400|all]"
                echo "  --iterations N"
                echo "  --duration N"
                echo "  --status"
                exit 0
                ;;
            *)
                shift
                ;;
        esac
    done
}

show_status() {
    if [ -d "$RESULTS_DIR" ]; then
        echo "Results: $RESULTS_DIR"
        ls -la "$RESULTS_DIR" 2>/dev/null | head -10
    else
        echo "No results found"
    fi
}

verify_network() {
    log_info "Verifying network connectivity..."
    for ip in 15 11 16 5 10; do
        local mgmt=$(get_mgmt_ip $ip)
        if ssh -o ConnectTimeout=3 $mgmt "hostname" &>/dev/null; then
            log_info "Drone $ip ($mgmt) is reachable"
            # Add multicast route
            ssh -o StrictHostKeyChecking=no $mgmt "sudo ip route add 224.0.0.0/4 dev bat0 2>/dev/null || true" &
        else
            log_info "Drone $ip ($mgmt) is NOT reachable"
        fi
    done
    sleep 2
}

start_receivers() {
    log_info "Starting multicast receivers..."
    for r in 11 16 5 10; do
        local r_mgmt=$(get_mgmt_ip $r)
        ssh -o StrictHostKeyChecking=no $r_mgmt "pkill -9 -f 'iperf.*-s.*-u' 2>/dev/null; sleep 1"
        ssh -o StrictHostKeyChecking=no $r_mgmt "nohup iperf -s -u -B ${MCAST_ADDR} -p ${PORT} > /dev/null 2>&1 &" &
    done
    sleep 2
}

stop_receivers() {
    for r in 11 16 5 10; do
        local r_mgmt=$(get_mgmt_ip $r)
        ssh -o StrictHostKeyChecking=no $r_mgmt "pkill -9 -f 'iperf.*-s.*-u' 2>/dev/null" &
    done
}

run_mcast_test() {
    local hop=$1
    local src=$2
    local size=$3
    local rate=$4
    local label=$5
    
    local src_mgmt=$(get_mgmt_ip $src)
    
    mkdir -p ${RESULTS_DIR}/mcast_${label}
    
    local bandwidth="${rate}pps"
    
    for i in $(seq 1 $ITERATIONS); do
        log_test "M-${label}-${hop} iteration $i/${ITERATIONS}"
        
        # Start receivers (bind to bat0)
        for r in 11 16 5 10; do
            local r_mgmt=$(get_mgmt_ip $r)
            ssh -o StrictHostKeyChecking=no $r_mgmt "pkill -9 -f 'iperf.*-s.*-u' 2>/dev/null; sleep 1"
            ssh -o StrictHostKeyChecking=no $r_mgmt "nohup iperf -s -u -B ${MCAST_ADDR} -p ${PORT} > /tmp/iperf_recv_${r}.txt 2>&1 &" &
        done
        sleep 2
        
        # Send multicast (bind to batman IP)
        local src_batman=$(get_batman_ip $src)
        ssh -o StrictHostKeyChecking=no $src_mgmt \
            "iperf -c ${MCAST_ADDR} -u -b ${bandwidth} -p ${PORT} -t ${DURATION} -l ${size} -B ${src_batman}" > /tmp/sender_${i}.txt 2>&1 &
        
        sleep $((DURATION + 3))
        
        # Collect results
        local output_file="${RESULTS_DIR}/mcast_${label}/hop${hop}_iter${i}.txt"
        echo "=== Iteration $i ===" > ${output_file}
        for r in 11 16 5 10; do
            local r_mgmt=$(get_mgmt_ip $r)
            echo "--- Drone $r ---" >> ${output_file}
            ssh -o StrictHostKeyChecking=no $r_mgmt "cat /tmp/iperf_recv_${r}.txt 2>/dev/null | tail -5" >> ${output_file} 2>&1
        done
        
        # Also save sender output
        cat /tmp/sender_${i}.txt >> ${output_file}
        
        # Stop receivers
        stop_receivers
        sleep 1
    done
    
    # Parse results - output per receiver with latency
    python3 -c "
import os
import re
hop='${hop}'
label='${label}'
size=${size}
rate=${rate}

results_dir = '${RESULTS_DIR}/mcast_' + label

for f in sorted(os.listdir(results_dir)):
    if f.endswith('.txt') and 'hop${hop}_' in f:
        filepath = os.path.join(results_dir, f)
        with open(filepath) as file:
            content = file.read()
        
        # Split by receiver - format: --- Drone XX ---
        parts = re.split(r'--- Drone (\d+) ---', content)
        for idx in range(1, len(parts), 2):
            receiver = parts[idx]
            section = parts[idx + 1] if idx + 1 < len(parts) else ''
            
            # Find iperf metrics - handle both Kbits and Mbits
            matches = re.findall(r'(\d+\.\d+-\d+\.\d+)\s+sec\s+(\d+\.?\d*)\s+[KMG]Bytes\s+(\d+\.?\d*)\s+[KMG]bits/sec\s+([\d.]+)\s+ms\s+(\d+)/(\d+)', section)
            for m in matches:
                throughput = float(m[2])
                # Convert to Mbps based on unit
                unit_match = re.search(r'([KMG]bits)', section)
                if unit_match:
                    unit = unit_match.group(1)[0]
                    if unit == 'K':
                        throughput = throughput / 1000
                    elif unit == 'G':
                        throughput = throughput * 1000
                jitter = float(m[3])
                lost = int(m[4])
                total = int(m[5])
                loss_pct = (lost/total*100) if total > 0 else 0
                
                print(f'{label}-{receiver},{receiver},{size},{rate},{throughput:.2f},{loss_pct:.2f},{jitter:.3f}')
" >> ${RESULTS_DIR}/results_summary.csv
}

run_ping_test() {
    local hop=$1
    local src=$2
    local dst=$3
    
    local src_mgmt=$(get_mgmt_ip $src)
    local dst_batman=$(get_batman_ip $dst)
    
    mkdir -p ${RESULTS_DIR}/ping
    
    for i in $(seq 1 $ITERATIONS); do
        log_test "P-${hop} iteration $i/${ITERATIONS}"
        
        local output_file="${RESULTS_DIR}/ping/hop${hop}_iter${i}.txt"
        ssh -o StrictHostKeyChecking=no $src_mgmt \
            "ping -c 100 ${dst_batman}" > ${output_file} 2>&1
        
        sleep 1
    done
    
    # Parse ping results
    python3 -c "
import os
import re
hop='${hop}'
src='${src}'
dst='${dst}'

data = []
results_dir = '${RESULTS_DIR}/ping'

for f in sorted(os.listdir(results_dir)):
    if f.endswith('.txt') and 'hop' + str(hop) in f:
        filepath = os.path.join(results_dir, f)
        with open(filepath) as file:
            content = file.read()
            rtt_match = re.search(r'rtt min/avg/max/mdev = ([\d.]+)/([\d.]+)/', content)
            loss_match = re.search(r'(\d+)% packet loss', content)
            if rtt_match:
                data.append((float(rtt_match.group(2)), float(loss_match.group(1)) if loss_match else 0))

if data:
    avg_rtt = sum(d[0] for d in data) / len(data)
    avg_loss = sum(d[1] for d in data) / len(data)
    print(f'P-{hop},{hop},{src},{dst},Ping,N/A,N/A,{avg_loss:.2f},N/A,{avg_rtt:.2f}')
else:
    print(f'P-{hop},ERROR')
" >> ${RESULTS_DIR}/results_summary.csv
}

run_all_tests() {
    local categories
    
    if [ "$CATEGORY" = "all" ]; then
        categories=("100_500" "100_1000" "100_1400" "250_500" "250_1000" "250_1400" "500_500" "500_1000" "500_1400" "1000_500" "1000_1000" "2000_500" "2000_1000" "4000_500" "4000_1000" "1000_1400" "2000_1400" "4000_1400")
    else
        categories=("$CATEGORY")
    fi
    
    for cat in "${categories[@]}"; do
        log_info "Running category: $cat"
        
        # Parse size_rate format: 100_500 = rate_size
        rate=${cat%_*}
        size=${cat#*_}
        
        # Multicast: only run once (from drone-15), all nodes will receive
        run_mcast_test 1 15 $size $rate $cat
    done
    
    log_info "=== All Tests Completed ==="
    show_results
}

show_results() {
    if [ -f "${RESULTS_DIR}/results_summary.csv" ]; then
        echo ""
        echo "=== Results Summary ==="
        cat ${RESULTS_DIR}/results_summary.csv
    fi
}

# Main
parse_args "$@"

# Create results directory
TIMESTAMP=$(date +%Y%m%d_%H%M%S)
RESULTS_DIR="${BASE_DIR}/multicast_${TIMESTAMP}"
mkdir -p ${RESULTS_DIR}

# Create CSV header (no hop, just receiver)
echo "test_id,receiver,size,rate,throughput_mbps,loss_pct,jitter_ms" > ${RESULTS_DIR}/results_summary.csv

log_info "Multicast Test Results: ${RESULTS_DIR}"
log_info "Category: ${CATEGORY}, Iterations: ${ITERATIONS}, Duration: ${DURATION}s"

verify_network
run_all_tests
