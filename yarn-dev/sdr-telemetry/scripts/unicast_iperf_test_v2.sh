#!/bin/bash
# Unicast Multi-hop Performance Test Script v2
# Test Plan: 20260317_unicast_test_plan.md
# Features: 10 iterations, send/recv time & rate tracking
# Usage: ./unicast_iperf_test_v2.sh [--json]

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RESULTS_DIR="${SCRIPT_DIR}/results/unicast_v2_$(date +%Y%m%d_%H%M%S)"
DURATION=30
PORT=5201
ITERATIONS=10
USE_JSON=false

# Drone configurations
declare -A DRONES=(
    ["15"]="drone-15:10.101.129.15:10.0.0.15"
    ["11"]="drone-11:10.101.129.11:10.0.0.11"
    ["10"]="drone-10:10.101.129.10:10.0.0.10"
    ["5"]="drone-05:10.101.129.5:10.0.0.5"
    ["16"]="drone-16:10.101.129.16:10.0.0.16"
)

declare -A HOPS=(
    ["1"]="15:11"
    ["2"]="15:10"
    ["3"]="15:5"
    ["4"]="15:16"
)

RED='\033[0;31m'
GREEN='\033[0;32m'
BLUE='\033[0;34m'
NC='\033[0m'

log_info() { echo -e "${GREEN}[INFO]${NC} $1"; }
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
        ssh -o StrictHostKeyChecking=no $mgmt_ip "pkill iperf3 2>/dev/null; iperf3 -s -D -p ${PORT}" &
    done
    sleep 3
}

run_ping_test() {
    local hop=$1
    local src=$2
    local dst=$3
    local src_batman=$(get_batman_ip $src)
    local dst_batman=$(get_batman_ip $dst)
    
    local rtt_sum=0
    local loss_sum=0
    
    for i in $(seq 1 $ITERATIONS); do
        local result=$(ssh -o StrictHostKeyChecking=no $(get_mgmt_ip $src) \
            "ping -c 20 ${dst_batman}" 2>&1)
        
        local rtt_avg=$(echo "$result" | grep "rtt" | cut -d'/' -f4)
        local loss=$(echo "$result" | grep -o '[0-9]*% packet loss' | grep -o '[0-9]*' || echo "0")
        
        rtt_sum=$(echo "$rtt_sum + $rtt_avg" | bc 2>/dev/null || echo "$rtt_sum")
        loss_sum=$(echo "$loss_sum + $loss" | bc 2>/dev/null || echo "$loss_sum")
        
        sleep 1
    done
    
    local rtt_avg=$(echo "scale=2; $rtt_sum / $ITERATIONS" | bc)
    local loss_avg=$(echo "scale=2; $loss_sum / $ITERATIONS" | bc)
    
    echo "P-${hop},${hop},${src},${dst},Ping,N/A,N/A,${loss_avg},N/A,${rtt_avg},N/A,N/A,N/A,N/A" >> ${RESULTS_DIR}/results.csv
    log_test "P-${hop}: RTT=${rtt_avg}ms, Loss=${loss_avg}%"
}

run_tcp_test() {
    local hop=$1
    local src=$2
    local dst=$3
    local src_batman=$(get_batman_ip $src)
    local dst_batman=$(get_batman_ip $dst)
    
    local throughput_sum=0
    local send_time_sum=0
    local recv_time_sum=0
    
    for i in $(seq 1 $ITERATIONS); do
        log_test "T-1-${hop} iteration $i/${ITERATIONS}"
        
        local json_file="${RESULTS_DIR}/tcp_hop${hop}_iter${i}.json"
        ssh -o StrictHostKeyChecking=no $(get_mgmt_ip $src) \
            "iperf3 -c ${dst_batman} -p ${PORT} -t ${DURATION} --json" > ${json_file} 2>&1
        
        local data=$(python3 -c "
import json
with open('${json_file}') as f:
    d = json.load(f)
    sent = d['end']['sum_sent']
    recv = d['end']['sum_received']
    print(f\"{sent['bits_per_second']/1e6} {sent['seconds']} {recv['seconds']}\")
" 2>/dev/null)
        
        if [ -n "$data" ]; then
            throughput=$(echo $data | cut -d' ' -f1)
            send_time=$(echo $data | cut -d' ' -f2)
            recv_time=$(echo $data | cut -d' ' -f3)
            throughput_sum=$(echo "$throughput_sum + $throughput" | bc)
            send_time_sum=$(echo "$send_time_sum + $send_time" | bc)
            recv_time_sum=$(echo "$recv_time_sum + $recv_time" | bc)
        fi
        
        sleep 2
    done
    
    local throughput_avg=$(echo "scale=2; $throughput_sum / $ITERATIONS" | bc)
    local send_time_avg=$(echo "scale=2; $send_time_sum / $ITERATIONS" | bc)
    local recv_time_avg=$(echo "scale=2; $recv_time_sum / $ITERATIONS" | bc)
    local send_rate=$(echo "scale=2; $throughput_avg * $DURATION / $send_time_avg" | bc)
    local recv_rate=$(echo "scale=2; $throughput_avg * $DURATION / $recv_time_avg" | bc)
    
    echo "T-1-${hop},${hop},${src},${dst},TCP,max,${throughput_avg},N/A,N/A,N/A,${send_time_avg},${recv_time_avg},${send_rate},${recv_rate}" >> ${RESULTS_DIR}/results.csv
    log_test "T-1-${hop}: Throughput=${throughput_avg} Mbps"
}

run_udp_test() {
    local hop=$1
    local src=$2
    local dst=$3
    local bandwidth=$4
    local label=$5
    
    local src_batman=$(get_batman_ip $src)
    local dst_batman=$(get_batman_ip $dst)
    
    local throughput_sum=0
    local loss_sum=0
    local jitter_sum=0
    local send_time_sum=0
    local recv_time_sum=0
    
    local bw_flag=""
    if [ "$bandwidth" = "0" ]; then
        bw_flag="-b 0"
    else
        bw_flag="-b ${bandwidth}M"
    fi
    
    for i in $(seq 1 $ITERATIONS); do
        log_test "U-${label}-${hop} iteration $i/${ITERATIONS}"
        
        local json_file="${RESULTS_DIR}/udp_${label}_hop${hop}_iter${i}.json"
        ssh -o StrictHostKeyChecking=no $(get_mgmt_ip $src) \
            "iperf3 -c ${dst_batman} -p ${PORT} -u ${bw_flag} -t ${DURATION} --json" > ${json_file} 2>&1
        
        local data=$(python3 -c "
import json
with open('${json_file}') as f:
    d = json.load(f)
    sent = d['end']['sum_sent']
    recv = d['end']['sum']
    print(f\"{recv['bits_per_second']/1e6} {recv.get('lost_percent',0)} {recv.get('jitter_ms',0)} {sent['seconds']} {recv['seconds']}\")
" 2>/dev/null)
        
        if [ -n "$data" ]; then
            throughput=$(echo $data | cut -d' ' -f1)
            loss=$(echo $data | cut -d' ' -f2)
            jitter=$(echo $data | cut -d' ' -f3)
            send_time=$(echo $data | cut -d' ' -f4)
            recv_time=$(echo $data | cut -d' ' -f5)
            
            throughput_sum=$(echo "$throughput_sum + $throughput" | bc)
            loss_sum=$(echo "$loss_sum + $loss" | bc)
            jitter_sum=$(echo "$jitter_sum + $jitter" | bc)
            send_time_sum=$(echo "$send_time_sum + $send_time" | bc)
            recv_time_sum=$(echo "$recv_time_sum + $recv_time" | bc)
        fi
        
        sleep 2
    done
    
    local throughput_avg=$(echo "scale=2; $throughput_sum / $ITERATIONS" | bc)
    local loss_avg=$(echo "scale=2; $loss_sum / $ITERATIONS" | bc)
    local jitter_avg=$(echo "scale=2; $jitter_sum / $ITERATIONS" | bc)
    local send_time_avg=$(echo "scale=2; $send_time_sum / $ITERATIONS" | bc)
    local recv_time_avg=$(echo "scale=2; $recv_time_sum / $ITERATIONS" | bc)
    
    local send_rate=$(echo "scale=2; $throughput_avg * $DURATION / $send_time_avg" | bc)
    local recv_rate=$(echo "scale=2; $throughput_avg * $DURATION / $recv_time_avg" | bc)
    
    echo "U-${label}-${hop},${hop},${src},${dst},UDP,${bandwidth}M,${throughput_avg},${loss_avg},${jitter_avg},N/A,${send_time_avg},${recv_time_avg},${send_rate},${recv_rate}" >> ${RESULTS_DIR}/results.csv
    log_test "U-${label}-${hop}: Throughput=${throughput_avg} Mbps, Loss=${loss_avg}%"
}

run_all_tests() {
    log_info "Starting Unicast Multi-hop Tests v2 (${ITERATIONS} iterations each)..."
    log_info "Results directory: ${RESULTS_DIR}"
    log_info "Duration per test: ${DURATION}s"
    echo ""
    
    echo "test_id,hop,src,dst,type,bandwidth,throughput_mbps,loss_pct,jitter_ms,rtt_avg_ms,send_time_s,recv_time_s,send_rate_mbps,recv_rate_mbps" > ${RESULTS_DIR}/results.csv
    
    start_servers
    sleep 2
    
    # Step 1: Ping tests
    log_info "=== Step 1: Ping Tests (20 packets x ${ITERATIONS} iterations) ==="
    for hop in 1 2 3 4; do
        IFS=':' read -r src dst <<< "${HOPS[$hop]}"
        run_ping_test $hop $src $dst
    done
    
    # Step 2: TCP tests
    log_info "=== Step 2: TCP Tests ==="
    for hop in 1 2 3 4; do
        IFS=':' read -r src dst <<< "${HOPS[$hop]}"
        run_tcp_test $hop $src $dst
    done
    
    # Step 3: UDP -b 0 tests
    log_info "=== Step 3: UDP -b 0 Tests ==="
    for hop in 1 2 3 4; do
        IFS=':' read -r src dst <<< "${HOPS[$hop]}"
        run_udp_test $hop $src $dst "0" "0"
    done
    
    # Step 4: UDP fixed rate tests
    for bw in 2 5 10 25; do
        log_info "=== Step 4: UDP ${bw} Mbps Tests ==="
        for hop in 1 2 3 4; do
            IFS=':' read -r src dst <<< "${HOPS[$hop]}"
            run_udp_test $hop $src $dst $bw "${bw}"
        done
    done
    
    log_info "=== All Tests Completed ==="
    log_info "Results saved to: ${RESULTS_DIR}/results.csv"
    
    echo ""
    log_info "=== Results Summary ==="
    cat ${RESULTS_DIR}/results.csv
}

log_info "Verifying network connectivity..."
for id in 15 11 10 5 16; do
    mgmt_ip=$(get_mgmt_ip $id)
    if ! ssh -o StrictHostKeyChecking=no -o ConnectTimeout=5 $mgmt_ip "echo ok" >/dev/null 2>&1; then
        echo -e "${RED}[WARN]${NC} Cannot reach Drone $id at $mgmt_ip"
    else
        log_info "Drone $id ($mgmt_ip) is reachable"
    fi
done

run_all_tests
