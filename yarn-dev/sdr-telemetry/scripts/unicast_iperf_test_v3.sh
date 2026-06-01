#!/bin/bash
# Unicast Multi-hop Performance Test Script v3
# Test Plan: 20260317_unicast_test_plan.md
# Usage: 
#   ./unicast_iperf_test_v3.sh --category ping      # Run specific category
#   ./unicast_iperf_test_v3.sh --category all      # Run all tests
#   ./unicast_iperf_test_v3.sh --status             # Show progress

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BASE_DIR="${SCRIPT_DIR}/results"
RESULTS_DIR=""
DURATION=30
PORT=5201
ITERATIONS=10
CATEGORY="all"

declare -A DRONES=(
    ["15"]="drone-15:10.101.129.15:10.0.0.15"
    ["11"]="drone-11:10.101.129.11:10.0.0.11"
    ["10"]="drone-10:10.101.129.10:10.0.0.10"
    ["5"]="drone-05:10.101.129.5:10.0.0.5"
    ["16"]="drone-16:10.101.129.16:10.0.0.16"
)

# New topology: 15 → 11 → 16 → 5 → 10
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

parse_args() {
    while [[ $# -gt 0 ]]; do
        case $1 in
            --category)
                CATEGORY="$2"
                shift 2
                ;;
            --status)
                show_status
                exit 0
                ;;
            --duration)
                DURATION="$2"
                shift 2
                ;;
            --iterations)
                ITERATIONS="$2"
                shift 2
                ;;
            *)
                echo "Usage: $0 --category <ping|tcp|udp_0|udp_2|udp_5|udp_10|udp_25|all> [--duration N] [--iterations N] [--status]"
                exit 1
                ;;
        esac
    done
}

get_mgmt_ip() { echo "${DRONES[$1]}" | cut -d':' -f2; }
get_batman_ip() { echo "${DRONES[$1]}" | cut -d':' -f3; }

get_results_dir() {
    # Find latest results directory
    local latest=$(ls -td ${BASE_DIR}/unicast_v3_* 2>/dev/null | head -1)
    if [ -n "$latest" ]; then
        RESULTS_DIR="$latest"
    else
        RESULTS_DIR="${BASE_DIR}/unicast_v3_$(date +%Y%m%d_%H%M%S)"
        mkdir -p ${RESULTS_DIR}
    fi
}

update_checklist() {
    local category=$1
    local status=$2  # running, completed, failed
    
    local timestamp=$(date '+%Y-%m-%d %H:%M:%S')
    local checklist_path="${SCRIPT_DIR}/CHECKLIST.md"
    
    case $category in
        ping)
            sed -i "s/- \[ \] Ping Tests (${ITERATIONS} iterations)/- [${status:0:1}] Ping Tests (${ITERATIONS} iterations) [${timestamp}]/" ${checklist_path}
            ;;
        tcp)
            sed -i "s/- \[ \] TCP Tests (${ITERATIONS} iterations)/- [${status:0:1}] TCP Tests (${ITERATIONS} iterations) [${timestamp}]/" ${SCRIPT_DIR}/CHECKLIST.md
            ;;
        udp_0)
            sed -i "s/- \[ \] UDP -b 0 Tests (${ITERATIONS} iterations)/- [${status:0:1}] UDP -b 0 Tests (${ITERATIONS} iterations) [${timestamp}]/" ${SCRIPT_DIR}/CHECKLIST.md
            ;;
        udp_2)
            sed -i "s/- \[ \] UDP 2 Mbps Tests (${ITERATIONS} iterations)/- [${status:0:1}] UDP 2 Mbps Tests (${ITERATIONS} iterations) [${timestamp}]/" ${SCRIPT_DIR}/CHECKLIST.md
            ;;
        udp_5)
            sed -i "s/- \[ \] UDP 5 Mbps Tests (${ITERATIONS} iterations)/- [${status:0:1}] UDP 5 Mbps Tests (${ITERATIONS} iterations) [${timestamp}]/" ${SCRIPT_DIR}/CHECKLIST.md
            ;;
        udp_10)
            sed -i "s/- \[ \] UDP 10 Mbps Tests (${ITERATIONS} iterations)/- [${status:0:1}] UDP 10 Mbps Tests (${ITERATIONS} iterations) [${timestamp}]/" ${SCRIPT_DIR}/CHECKLIST.md
            ;;
        udp_25)
            sed -i "s/- \[ \] UDP 25 Mbps Tests (${ITERATIONS} iterations)/- [${status:0:1}] UDP 25 Mbps Tests (${ITERATIONS} iterations) [${timestamp}]/" ${SCRIPT_DIR}/CHECKLIST.md
            ;;
    esac
}

create_checklist() {
    if [ ! -f "${SCRIPT_DIR}/CHECKLIST.md" ]; then
        cat > ${SCRIPT_DIR}/CHECKLIST.md << 'EOF'
# Unicast Test Progress

> Test Plan: 20260317_unicast_test_plan.md
> Start Date: TIMESTAMP

## Progress

- [ ] Ping Tests (10 iterations)
- [ ] TCP Tests (10 iterations)
- [ ] UDP -b 0 Tests (10 iterations)
- [ ] UDP 2 Mbps Tests (10 iterations)
- [ ] UDP 5 Mbps Tests (10 iterations)
- [ ] UDP 10 Mbps Tests (10 iterations)
- [ ] UDP 25 Mbps Tests (10 iterations)

## Results

| Category | Status | Completed At |
|----------|--------|--------------|
| Ping     |        |              |
| TCP      |        |              |
| UDP -b 0 |        |              |
| UDP 2M   |        |              |
| UDP 5M   |        |              |
| UDP 10M  |        |              |
| UDP 25M  |        |              |

## Last Updated: TIMESTAMP
EOF
        sed -i "s/TIMESTAMP/$(date '+%Y-%m-%d %H:%M:%S')/" ${SCRIPT_DIR}/CHECKLIST.md
    fi
}

show_status() {
    get_results_dir
    if [ -z "$RESULTS_DIR" ] || [ ! -d "$RESULTS_DIR" ]; then
        echo "No test results found."
        return
    fi
    
    echo "=== Test Status ==="
    echo "Results: $RESULTS_DIR"
    echo ""
    
    for category in ping tcp udp_0 udp_2 udp_5 udp_10 udp_25; do
        if [ -d "${RESULTS_DIR}/${category}" ]; then
            count=$(ls ${RESULTS_DIR}/${category}/*.json 2>/dev/null | wc -l)
            total=$((ITERATIONS * 4))
            echo "${category}: ${count}/${total} iterations completed"
        else
            echo "${category}: not started"
        fi
    done
    
    echo ""
    echo "=== Checklist ==="
    cat ${SCRIPT_DIR}/CHECKLIST.md 2>/dev/null || echo "No checklist found"
}

start_servers() {
    log_info "Starting iperf3 servers..."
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
    
    mkdir -p ${RESULTS_DIR}/ping
    
    for i in $(seq 1 $ITERATIONS); do
        log_test "P-${hop} iteration $i/${ITERATIONS}"
        
        local output_file="${RESULTS_DIR}/ping/hop${hop}_iter${i}.txt"
        ssh -o StrictHostKeyChecking=no $(get_mgmt_ip $src) \
            "ping -c 100 ${dst_batman}" > ${output_file} 2>&1
        
        local rtt_line=$(grep "rtt" ${output_file})
        local loss=$(grep -o '[0-9]*% packet loss' ${output_file} | grep -o '[0-9]*')
        
        echo "hop${hop},iter${i},${loss},${rtt_line}" >> ${RESULTS_DIR}/ping/raw_data.csv
        sleep 1
    done
    
    python3 -c "
hop=${hop}
src='${src}'
dst='${dst}'
import csv
data = []
with open('${RESULTS_DIR}/ping/raw_data.csv') as f:
    for line in f:
        parts = line.strip().split(',')
        if len(parts) > 3:
            rtt_avg = parts[3].split('/')[1]
            loss = parts[2]
            data.append((rtt_avg, loss))

if data:
    avg_rtt = sum(float(d[0]) for d in data) / len(data)
    avg_loss = sum(float(d[1]) for d in data) / len(data)
    print(f'P-{hop},{hop},{src},{dst},Ping,N/A,N/A,{avg_loss:.2f},N/A,{avg_rtt:.2f}')
" >> ${RESULTS_DIR}/results_summary.csv
}

run_tcp_test() {
    local hop=$1
    local src=$2
    local dst=$3
    local src_batman=$(get_batman_ip $src)
    local dst_batman=$(get_batman_ip $dst)
    
    mkdir -p ${RESULTS_DIR}/tcp
    
    for i in $(seq 1 $ITERATIONS); do
        log_test "T-1-${hop} iteration $i/${ITERATIONS}"
        
        local json_file="${RESULTS_DIR}/tcp/hop${hop}_iter${i}.json"
        ssh -o StrictHostKeyChecking=no $(get_mgmt_ip $src) \
            "iperf3 -c ${dst_batman} -p ${PORT} -t ${DURATION} --json" > ${json_file} 2>&1
        
        python3 -c "
import json
hop=${hop}
i=${i}
try:
    with open('${json_file}') as f:
        d = json.load(f)
        sent = d['end']['sum_sent']
        recv = d['end']['sum_received']
        throughput_mbps = recv['bits_per_second'] / 1e6
        send_time = sent['seconds']
        recv_time = recv['seconds']
        send_rate = throughput_mbps * ${DURATION} / send_time if send_time > 0 else 0
        recv_rate = throughput_mbps * ${DURATION} / recv_time if recv_time > 0 else 0
        print(f'hop{hop},iter{i},{throughput_mbps:.2f},{send_time:.2f},{recv_time:.2f},{send_rate:.2f},{recv_rate:.2f}')
except Exception as e:
    print(f'hop{hop},iter{i},ERROR')
" >> ${RESULTS_DIR}/tcp/raw_data.csv
        
        sleep 3
    done
    
    python3 -c "
hop=${hop}
src='${src}'
dst='${dst}'
data = []
with open('${RESULTS_DIR}/tcp/raw_data.csv') as f:
    for line in f:
        parts = line.strip().split(',')
        if parts[0] == f'hop{hop}' and parts[1] != 'ERROR':
            data.append([float(p) for p in parts[2:]])

if data:
    avg = [sum(d[i] for d in data) / len(data) for i in range(5)]
    print(f'T-1-{hop},{hop},{src},{dst},TCP,max,{avg[0]:.2f},N/A,N/A,N/A,{avg[1]:.2f},{avg[2]:.2f},{avg[3]:.2f},{avg[4]:.2f}')
" >> ${RESULTS_DIR}/results_summary.csv
}

run_udp_test() {
    local hop=$1
    local src=$2
    local dst=$3
    local bandwidth=$4
    local label=$5
    
    local src_batman=$(get_batman_ip $src)
    local dst_batman=$(get_batman_ip $dst)
    
    mkdir -p ${RESULTS_DIR}/udp_${label}
    
    local bw_flag=""
    if [ "$bandwidth" = "0" ]; then
        bw_flag="-b 0"
    else
        bw_flag="-b ${bandwidth}M"
    fi
    
    for i in $(seq 1 $ITERATIONS); do
        log_test "U-${label}-${hop} iteration $i/${ITERATIONS}"
        
        local json_file="${RESULTS_DIR}/udp_${label}/hop${hop}_iter${i}.json"
        ssh -o StrictHostKeyChecking=no $(get_mgmt_ip $src) \
            "iperf3 -c ${dst_batman} -p ${PORT} -u ${bw_flag} -t ${DURATION} --json" > ${json_file} 2>&1
        
        python3 -c "
import json
hop=${hop}
i=${i}
try:
    with open('${json_file}') as f:
        d = json.load(f)
        sent = d['end']['sum_sent']
        recv = d['end']['sum']
        throughput_mbps = recv['bits_per_second'] / 1e6
        loss_pct = recv.get('lost_percent', 0)
        jitter_ms = recv.get('jitter_ms', 0)
        send_time = sent['seconds']
        recv_time = recv['seconds']
        send_rate = throughput_mbps * ${DURATION} / send_time if send_time > 0 else 0
        recv_rate = throughput_mbps * ${DURATION} / recv_time if recv_time > 0 else 0
        print(f'hop{hop},iter{i},{throughput_mbps:.2f},{loss_pct:.2f},{jitter_ms:.3f},{send_time:.2f},{recv_time:.2f},{send_rate:.2f},{recv_rate:.2f}')
except Exception as e:
    print(f'hop{hop},iter{i},ERROR')
" >> ${RESULTS_DIR}/udp_${label}/raw_data.csv
        
        sleep 3
    done
    
    python3 -c "
hop=${hop}
src='${src}'
dst='${dst}'
data = []
with open('${RESULTS_DIR}/udp_${label}/raw_data.csv') as f:
    for line in f:
        parts = line.strip().split(',')
        if parts[0] == f'hop{hop}' and parts[1] != 'ERROR':
            data.append([float(p) for p in parts[2:]])

if data:
    avg = [sum(d[i] for d in data) / len(data) for i in range(8)]
    print(f'U-{label}-{hop},{hop},{src},{dst},UDP,${bandwidth}M,{avg[0]:.2f},{avg[1]:.2f},{avg[2]:.3f},N/A,{avg[3]:.2f},{avg[4]:.2f},{avg[5]:.2f},{avg[6]:.2f}')
" >> ${RESULTS_DIR}/results_summary.csv
}

run_category() {
    local category=$1
    
    log_info "Running category: $category"
    update_checklist "$category" "x"
    
    case $category in
        ping)
            for hop in 1 2 3 4; do
                IFS=':' read -r src dst <<< "${HOPS[$hop]}"
                run_ping_test $hop $src $dst
            done
            ;;
        tcp)
            for hop in 1 2 3 4; do
                IFS=':' read -r src dst <<< "${HOPS[$hop]}"
                run_tcp_test $hop $src $dst
            done
            ;;
        udp_0)
            for hop in 1 2 3 4; do
                IFS=':' read -r src dst <<< "${HOPS[$hop]}"
                run_udp_test $hop $src $dst "0" "0"
            done
            ;;
        udp_2)
            for hop in 1 2 3 4; do
                IFS=':' read -r src dst <<< "${HOPS[$hop]}"
                run_udp_test $hop $src $dst "2" "2"
            done
            ;;
        udp_5)
            for hop in 1 2 3 4; do
                IFS=':' read -r src dst <<< "${HOPS[$hop]}"
                run_udp_test $hop $src $dst "5" "5"
            done
            ;;
        udp_10)
            for hop in 1 2 3 4; do
                IFS=':' read -r src dst <<< "${HOPS[$hop]}"
                run_udp_test $hop $src $dst "10" "10"
            done
            ;;
        udp_25)
            for hop in 1 2 3 4; do
                IFS=':' read -r src dst <<< "${HOPS[$hop]}"
                run_udp_test $hop $src $dst "25" "25"
            done
            ;;
    esac
    
    update_checklist "$category" "x"
}

main() {
    parse_args "$@"
    
    # Setup results directory
    if [ "$CATEGORY" != "all" ]; then
        get_results_dir
    else
        RESULTS_DIR="${BASE_DIR}/unicast_v3_$(date +%Y%m%d_%H%M%S)"
        mkdir -p ${RESULTS_DIR}
    fi
    
    # Create checklist if running all
    if [ "$CATEGORY" = "all" ]; then
        create_checklist
        echo "test_id,hop,src,dst,type,bandwidth,throughput_mbps,loss_pct,jitter_ms,rtt_avg_ms,send_time_s,recv_time_s,send_rate_mbps,recv_rate_mbps" > ${RESULTS_DIR}/results_summary.csv
    fi
    
    # Verify connectivity
    log_info "Verifying network connectivity..."
    for id in 15 11 10 5 16; do
        mgmt_ip=$(get_mgmt_ip $id)
        if ! ssh -o StrictHostKeyChecking=no -o ConnectTimeout=5 $mgmt_ip "echo ok" >/dev/null 2>&1; then
            log_warn "Cannot reach Drone $id at $mgmt_ip"
        else
            log_info "Drone $id ($mgmt_ip) is reachable"
        fi
    done
    
    start_servers
    sleep 2
    
    if [ "$CATEGORY" = "all" ]; then
        run_category "ping"
        run_category "tcp"
        run_category "udp_0"
        run_category "udp_2"
        run_category "udp_5"
        run_category "udp_10"
        run_category "udp_25"
        
        log_info "=== All Tests Completed ==="
        echo ""
        cat ${RESULTS_DIR}/results_summary.csv
    else
        run_category "$CATEGORY"
        log_info "Category $CATEGORY completed"
    fi
}

log_warn() { 
    echo -e "${YELLOW}[WARN]${NC} $1" 
    echo "$(date '+%Y-%m-%d %H:%M:%S') [WARN] $1" >> ${RESULTS_DIR}/test.log
}

main "$@"
