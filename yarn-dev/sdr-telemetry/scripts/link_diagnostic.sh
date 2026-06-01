#!/bin/bash
# Single Link Diagnostic Test
# Test each hop link individually (1 iteration)
# Usage: ./link_diagnostic.sh

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RESULTS_DIR="${SCRIPT_DIR}/results/link_diagnostic_$(date +%Y%m%d_%H%M%S)"
DURATION=30
PORT=5201

declare -A DRONES=(
    ["15"]="10.101.129.15:10.0.0.15"
    ["11"]="10.101.129.11:10.0.0.11"
    ["10"]="10.101.129.10:10.0.0.10"
    ["5"]="10.101.129.5:10.0.0.5"
    ["16"]="10.101.129.16:10.0.0.16"
)

# Link tests: src:dst
declare -A LINKS=(
    ["1"]="15:11"
    ["2"]="11:10"
    ["3"]="10:5"
    ["4"]="5:16"
)

GREEN='\033[0;32m'
BLUE='\033[0;34m'
NC='\033[0m'

log_info() { echo -e "${GREEN}[INFO]${NC} $1"; }
log_test() { echo -e "${BLUE}[TEST]${NC} $1"; }

mkdir -p ${RESULTS_DIR}

get_mgmt_ip() { echo "${DRONES[$1]}" | cut -d':' -f1; }
get_batman_ip() { echo "${DRONES[$1]}" | cut -d':' -f2; }

start_server() {
    local mgmt_ip=$1
    ssh -o StrictHostKeyChecking=no $mgmt_ip "pkill iperf3 2>/dev/null; iperf3 -s -D -p ${PORT}" &
}

run_tcp_test() {
    local src=$1
    local dst=$2
    local src_mgmt=$(get_mgmt_ip $src)
    local dst_batman=$(get_batman_ip $dst)
    
    log_test "TCP: $src → $dst"
    
    local result=$(ssh -o StrictHostKeyChecking=no $src_mgmt \
        "iperf3 -c ${dst_batman} -p ${PORT} -t ${DURATION} -f M" 2>&1)
    
    echo "$result" | tee ${RESULTS_DIR}/tcp_${src}_to_${dst}.txt
    
    local throughput=$(echo "$result" | grep "sender" | tail -1 | awk '{print $7}')
    echo "Link ${src}→${dst} TCP: ${throughput} Mbps" >> ${RESULTS_DIR}/summary.txt
}

run_udp_test() {
    local src=$1
    local dst=$2
    local bandwidth=$3
    local src_mgmt=$(get_mgmt_ip $src)
    local dst_batman=$(get_batman_ip $dst)
    
    log_test "UDP ${bandwidth}M: $src → $dst"
    
    local result=$(ssh -o StrictHostKeyChecking=no $src_mgmt \
        "iperf3 -c ${dst_batman} -p ${PORT} -u -b ${bandwidth}M -t ${DURATION} -f M" 2>&1)
    
    echo "$result" | tee ${RESULTS_DIR}/udp_${bandwidth}M_${src}_to_${dst}.txt
    
    local throughput=$(echo "$result" | grep "receiver" | tail -1 | awk '{print $7}')
    local loss=$(echo "$result" | grep "receiver" | tail -1 | awk '{print $10}' | tr -d '%()')
    echo "Link ${src}→${dst} UDP ${bandwidth}M: ${throughput} Mbps, Loss: ${loss}" >> ${RESULTS_DIR}/summary.txt
}

run_ping_test() {
    local src=$1
    local dst=$2
    local src_mgmt=$(get_mgmt_ip $src)
    local dst_batman=$(get_batman_ip $dst)
    
    log_test "Ping: $src → $dst"
    
    local result=$(ssh -o StrictHostKeyChecking=no $src_mgmt \
        "ping -c 20 ${dst_batman}" 2>&1)
    
    echo "$result" | tee ${RESULTS_DIR}/ping_${src}_to_${dst}.txt
    
    local rtt=$(echo "$result" | grep "rtt" | cut -d'=' -f2 | cut -d'/' -f2)
    echo "Link ${src}→${dst} Ping: ${rtt} ms" >> ${RESULTS_DIR}/summary.txt
}

# Main
log_info "Starting Single Link Diagnostic Test"
log_info "Results: ${RESULTS_DIR}"

# Start servers on all nodes
for id in 15 11 10 5 16; do
    start_server $(get_mgmt_ip $id)
done
sleep 3

echo "=== Single Link Test Results ===" > ${RESULTS_DIR}/summary.txt

# Test each link
for link_id in 1 2 3 4; do
    IFS=':' read -r src dst <<< "${LINKS[$link_id]}"
    echo ""
    log_info "=== Link $link_id: $src → $dst ==="
    
    # Ping test
    run_ping_test $src $dst
    sleep 2
    
    # TCP test
    run_tcp_test $src $dst
    sleep 2
    
    # UDP tests
    run_udp_test $src $dst 5
    sleep 2
    run_udp_test $src $dst 10
    sleep 2
done

log_info "=== Test Complete ==="
echo ""
cat ${RESULTS_DIR}/summary.txt
