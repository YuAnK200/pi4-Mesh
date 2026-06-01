#!/bin/bash
# Unicast Multi-hop Performance Test Script
# Test Plan: 20260317_unicast_test_plan.md
# Usage: ./unicast_iperf_test.sh [--json]

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RESULTS_DIR="${SCRIPT_DIR}/results/unicast_$(date +%Y%m%d_%H%M%S)"
DURATION=30
PORT=5201
USE_JSON=false

# Drone configurations: hostname:management_ip:batman_ip
declare -A DRONES=(
    ["15"]="drone-15:10.101.129.15:10.0.0.15"
    ["11"]="drone-11:10.101.129.11:10.0.0.11"
    ["10"]="drone-10:10.101.129.10:10.0.0.10"
    ["5"]="drone-05:10.101.129.5:10.0.0.5"
    ["16"]="drone-16:10.101.129.16:10.0.0.16"
)

# Hop configurations: hop:src:dst
declare -A HOPS=(
    ["1"]="15:11"
    ["2"]="15:10"
    ["3"]="15:5"
    ["4"]="15:16"
)

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

log_info() { echo -e "${GREEN}[INFO]${NC} $1"; }
log_warn() { echo -e "${YELLOW}[WARN]${NC} $1"; }
log_test() { echo -e "${BLUE}[TEST]${NC} $1"; }

mkdir -p ${RESULTS_DIR}

while [[ $# -gt 0 ]]; do
    case $1 in
        --json)
            USE_JSON=true
            shift
            ;;
        *)
            echo "Usage: $0 [--json]"
            exit 1
            ;;
    esac
done

get_mgmt_ip() { echo "${DRONES[$1]}" | cut -d':' -f2; }
get_batman_ip() { echo "${DRONES[$1]}" | cut -d':' -f3; }

start_servers() {
    log_info "Starting iperf3 servers on all destination nodes..."
    for hop in 11 10 5 16; do
        mgmt_ip=$(get_mgmt_ip $hop)
        log_info "Starting server on Drone $hop ($mgmt_ip)..."
        ssh -o StrictHostKeyChecking=no $mgmt_ip "pkill iperf3 2>/dev/null; iperf3 -s -D -p ${PORT}" &
    done
    sleep 3
}

run_tcp_test() {
    local hop=$1
    local src=$2
    local dst=$3
    local src_batman=$(get_batman_ip $src)
    local dst_batman=$(get_batman_ip $dst)
    
    log_test "T-1-${hop}: TCP ${hop}-hop $src → $dst"
    
    local output_file="${RESULTS_DIR}/tcp_hop${hop}.txt"
    local json_file="${RESULTS_DIR}/tcp_hop${hop}.json"
    
    if [ "$USE_JSON" = true ]; then
        ssh -o StrictHostKeyChecking=no $(get_mgmt_ip $src) \
            "iperf3 -c ${dst_batman} -p ${PORT} -t ${DURATION} --json" > ${json_file} 2>&1
        
        local throughput=$(cat ${json_file} | grep -o '"bits_per_second":[^,]*' | head -1 | grep -o '[0-9.]*')
        local throughput_mbps=$(echo "scale=2; $throughput / 1000000" | bc 2>/dev/null || echo "N/A")
        echo "T-1-${hop},${hop},${src},${dst},TCP,max,${throughput_mbps},N/A,N/A,N/A" >> ${RESULTS_DIR}/results.csv
    else
        ssh -o StrictHostKeyChecking=no $(get_mgmt_ip $src) \
            "iperf3 -c ${dst_batman} -p ${PORT} -t ${DURATION} -f M" 2>&1 | tee ${output_file}
    fi
}

run_udp_test() {
    local hop=$1
    local src=$2
    local dst=$3
    local bandwidth=$4
    local label=$5
    
    local src_batman=$(get_batman_ip $src)
    local dst_batman=$(get_batman_ip $dst)
    
    log_test "${label}: UDP ${hop}-hop $src → $dst @ ${bandwidth}"
    
    local output_file="${RESULTS_DIR}/udp_${label}_hop${hop}.txt"
    local json_file="${RESULTS_DIR}/udp_${label}_hop${hop}.json"
    
    local bw_flag=""
    if [ "$bandwidth" = "0" ]; then
        bw_flag="-b 0"
    else
        bw_flag="-b ${bandwidth}"
    fi
    
    if [ "$USE_JSON" = true ]; then
        ssh -o StrictHostKeyChecking=no $(get_mgmt_ip $src) \
            "iperf3 -c ${dst_batman} -p ${PORT} -u ${bw_flag} -t ${DURATION} --json" > ${json_file} 2>&1
        
        local throughput=$(cat ${json_file} | grep -o '"bits_per_second":[^,]*' | head -1 | grep -o '[0-9.]*')
        local throughput_mbps=$(echo "scale=2; $throughput / 1000000" | bc 2>/dev/null || echo "N/A")
        local lost_pct=$(cat ${json_file} | grep -o '"lost_percent":[^,]*' | head -1 | grep -o '[0-9.]*' || echo "0")
        local jitter=$(cat ${json_file} | grep -o '"jitter_ms":[^,]*' | head -1 | grep -o '[0-9.]*' || echo "0")
        
        local test_id="U-${label}-${hop}"
        echo "${test_id},${hop},${src},${dst},UDP,${bandwidth}M,${throughput_mbps},${lost_pct},${jitter},N/A" >> ${RESULTS_DIR}/results.csv
    else
        ssh -o StrictHostKeyChecking=no $(get_mgmt_ip $src) \
            "iperf3 -c ${dst_batman} -p ${PORT} -u ${bw_flag} -t ${DURATION} -f M" 2>&1 | tee ${output_file}
    fi
}

run_ping_test() {
    local hop=$1
    local src=$2
    local dst=$3
    local src_batman=$(get_batman_ip $src)
    local dst_batman=$(get_batman_ip $dst)
    
    log_test "P-${hop}: Ping ${hop}-hop $src → $dst"
    
    local output_file="${RESULTS_DIR}/ping_hop${hop}.txt"
    
    local ping_result=$(ssh -o StrictHostKeyChecking=no $(get_mgmt_ip $src) \
        "ping -c 100 ${dst_batman}" 2>&1)
    echo "${ping_result}" > ${output_file}
    
    if [ "$USE_JSON" = true ]; then
        local rtt_avg=$(echo "${ping_result}" | grep "rtt" | cut -d'/' -f4)
        local loss=$(echo "${ping_result}" | grep -o '[0-9]*% packet loss' | grep -o '[0-9]*' || echo "0")
        echo "P-${hop},${hop},${src},${dst},Ping,N/A,N/A,${loss},N/A,${rtt_avg}" >> ${RESULTS_DIR}/results.csv
    else
        echo "${ping_result}"
    fi
}

run_all_tests() {
    log_info "Starting Unicast Multi-hop Tests..."
    log_info "Results directory: ${RESULTS_DIR}"
    log_info "Duration per test: ${DURATION}s"
    echo ""
    
    echo "test_id,hop,src,dst,type,bandwidth,throughput_mbps,loss_pct,jitter_ms,rtt_avg_ms" > ${RESULTS_DIR}/results.csv
    
    start_servers
    sleep 2
    
    # Step 1: Ping tests
    log_info "=== Step 1: Ping Tests ==="
    for hop in 1 2 3 4; do
        IFS=':' read -r src dst <<< "${HOPS[$hop]}"
        run_ping_test $hop $src $dst
        sleep 2
    done
    
    # Step 2: TCP tests
    log_info "=== Step 2: TCP Tests ==="
    for hop in 1 2 3 4; do
        IFS=':' read -r src dst <<< "${HOPS[$hop]}"
        run_tcp_test $hop $src $dst
        sleep 5
    done
    
    # Step 3: UDP -b 0 tests
    log_info "=== Step 3: UDP -b 0 Tests ==="
    for hop in 1 2 3 4; do
        IFS=':' read -r src dst <<< "${HOPS[$hop]}"
        run_udp_test $hop $src $dst "0" "0"
        sleep 5
    done
    
    # Step 4: UDP fixed rate tests
    for bw in 2 5 10 25; do
        log_info "=== Step 4: UDP ${bw} Mbps Tests ==="
        for hop in 1 2 3 4; do
            IFS=':' read -r src dst <<< "${HOPS[$hop]}"
            run_udp_test $hop $src $dst $bw "${bw}"
            sleep 5
        done
    done
    
    log_info "=== All Tests Completed ==="
    log_info "Results saved to: ${RESULTS_DIR}/results.csv"
    
    if [ "$USE_JSON" = true ]; then
        echo ""
        log_info "=== Results Summary ==="
        cat ${RESULTS_DIR}/results.csv
    fi
}

# Verify connectivity first
log_info "Verifying network connectivity..."
for id in 15 11 10 5 16; do
    mgmt_ip=$(get_mgmt_ip $id)
    if ! ssh -o StrictHostKeyChecking=no -o ConnectTimeout=5 $mgmt_ip "echo ok" >/dev/null 2>&1; then
        log_warn "Cannot reach Drone $id at $mgmt_ip"
    else
        log_info "Drone $id ($mgmt_ip) is reachable"
    fi
done

run_all_tests
