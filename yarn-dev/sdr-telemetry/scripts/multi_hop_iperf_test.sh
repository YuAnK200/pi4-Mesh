#!/bin/bash
# Multi-hop iperf2 test script
# Usage: ./multi_hop_iperf_test.sh [options]
# Options:
#   --hop N     : Test specific hop (1-4)
#   --size N    : Packet size in bytes (500, 1000, 2000)
#   --rate N    : Rate in packets per second (100-1000)
#   --duration N: Test duration in seconds (default: 30)
#   --all       : Run all tests

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RESULTS_DIR="${SCRIPT_DIR}/results"

# Test parameters
DURATION=30
SERVER_IP="10.0.0.87"
PORT=5001

# Hop configurations: (hop_count, source_ip, source_batman_ip)
declare -a HOPS=(
    "1:10.101.129.16:10.0.0.16"      # drone-16 -> local (vxlan)
    "2:10.101.129.5:10.0.0.5"         # drone-5 -> local
    "3:10.101.129.10:10.0.0.10"       # drone-10 -> local
    "4:10.101.129.11:10.0.0.11"       # drone-11 -> local
)

# Packet sizes and rates
SIZES=(500 1000 2000)
RATES=(100 250 500 1000)

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\0m'

log_info() { echo -e "${GREEN}[INFO]${NC} $1"; }
log_warn() { echo -e "${YELLOW}[WARN]${NC} $1"; }

mkdir -p ${RESULTS_DIR}

# Parse arguments
HOP=""
SIZE=""
RATE=""
RUN_ALL=false

while [[ $# -gt 0 ]]; do
    case $1 in
        --hop)
            HOP="$2"
            shift 2
            ;;
        --size)
            SIZE="$2"
            shift 2
            ;;
        --rate)
            RATE="$2"
            shift 2
            ;;
        --duration)
            DURATION="$2"
            shift 2
            ;;
        --all)
            RUN_ALL=true
            shift
            ;;
        *)
            echo "Unknown option: $1"
            exit 1
            ;;
    esac
done

# Start iperf server on local
start_server() {
    log_info "Starting iperf server on local..."
    pkill iperf 2>/dev/null || true
    nohup iperf -s -p ${PORT} -D > ${RESULTS_DIR}/iperf_server.log 2>&1
    sleep 1
}

# Run single test
run_test() {
    local hop_num=$1
    local source_ip=$2
    local source_batman=$3
    local pkt_size=$4
    local rate=$5
    
    # Calculate bandwidth: rate * packet_size * 8 (bits)
    local bandwidth=$((rate * pkt_size * 8))
    local bandwidth_str="${bandwidth}k"
    if [ $bandwidth -gt 1000 ]; then
        bandwidth_str="$((bandwidth / 1000))M"
    fi
    
    local output_file="${RESULTS_DIR}/hop${hop_num}_${pkt_size}B_${rate}pps.csv"
    
    log_info "Testing: hop=${hop_num}, size=${pkt_size}B, rate=${rate}pps"
    
    # Run iperf test
    ssh -o StrictHostKeyChecking=no -o ConnectTimeout=10 ${source_ip} \
        "iperf -c ${SERVER_IP} -p ${PORT} -u -b ${bandwidth_str} -l ${pkt_size} -t ${DURATION} -y C" \
        2>/dev/null | tail -1 > ${output_file}
    
    # Extract results
    if [ -s ${output_file} ]; then
        # CSV format: timestamp,src,srcport,dst,dstport,id,interval,transfer,bandwidth,jitter,lost,total
        local jitter=$(tail -1 ${output_file} | cut -d',' -f10)
        local lost=$(tail -1 ${output_file} | cut -d',' -f11)
        local total=$(tail -1 ${output_file} | cut -d',' -f12)
        
        log_info "Result: jitter=${jitter}ms, lost=${lost}, total=${total}"
        echo "${hop_num},${pkt_size},${rate},${jitter},${lost},${total}"
    else
        log_warn "Test failed for hop ${hop_num}"
        echo "${hop_num},${pkt_size},${rate},failed,failed,failed" >> ${RESULTS_DIR}/summary.csv
    fi
}

# Main test loop
run_all_tests() {
    log_info "Starting multi-hop iperf tests..."
    log_info "Duration: ${DURATION}s per test"
    
    # Initialize summary file
    echo "hop,size,rate,jitter_ms,packets_lost,packets_total" > ${RESULTS_DIR}/summary.csv
    
    for hop_info in "${HOPS[@]}"; do
        IFS=':' read -r hop_num source_ip source_batman <<< "$hop_info"
        
        # Skip if testing specific hop
        if [ -n "${HOP}" ] && [ "${HOP}" != "${hop_num}" ]; then
            continue
        fi
        
        for size in "${SIZES[@]}"; do
            # Skip if testing specific size
            if [ -n "${SIZE}" ] && [ "${SIZE}" != "${size}" ]; then
                continue
            fi
            
            for rate in "${RATES[@]}"; do
                # Skip if testing specific rate
                if [ -n "${RATE}" ] && [ "${RATE}" != "${rate}" ]; then
                    continue
                fi
                
                run_test ${hop_num} ${source_ip} ${source_batman} ${size} ${rate}
            done
        done
    done
    
    log_info "All tests completed!"
    log_info "Results saved to ${RESULTS_DIR}/"
}

# Single hop test (with ping for latency)
run_single_test() {
    local hop_num=$1
    local source_ip=$2
    local source_batman=$3
    local size=${SIZE:-1000}
    local rate=${RATE:-250}
    
    log_info "Single test: hop=${hop_num}, source=${source_ip}, size=${size}B, rate=${rate}pps"
    
    # Measure latency
    log_info "Measuring latency with ping..."
    local ping_result=$(ssh -o StrictHostKeyChecking=no ${source_ip} "ping -c 10 ${SERVER_IP}" 2>/dev/null)
    local avg_latency=$(echo "${ping_result}" | grep "rtt" | cut -d'/' -f4)
    
    log_info "Average latency: ${avg_latency} ms"
    
    # Run iperf test
    run_test ${hop_num} ${source_ip} ${source_batman} ${size} ${rate}
}

# Main
start_server

if [ "${RUN_ALL}" = true ]; then
    run_all_tests
elif [ -n "${HOP}" ]; then
    # Find hop info
    for hop_info in "${HOPS[@]}"; do
        IFS=':' read -r hop_num source_ip source_batman <<< "$hop_info"
        if [ "${hop_num}" = "${HOP}" ]; then
            if [ -n "${SIZE}" ] || [ -n "${RATE}" ]; then
                run_single_test ${hop_num} ${source_ip} ${source_batman}
            else
                run_all_tests
            fi
            break
        fi
    done
else
    echo "Usage: $0 [--hop N] [--size N] [--rate N] [--all]"
    echo ""
    echo "Examples:"
    echo "  $0 --all              # Run all tests"
    echo "  $0 --hop 2            # Test 2-hop path with all sizes/rates"
    echo "  $0 --hop 3 --size 1000 --rate 500  # Single test"
    exit 1
fi
