#!/bin/bash
# Single Link Diagnostic Test - 10 iterations
# Usage: ./link_diagnostic_10x.sh

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RESULTS_DIR="${SCRIPT_DIR}/results/link_diagnostic_10x_$(date +%Y%m%d_%H%M%S)"
DURATION=30
PORT=5201
ITERATIONS=10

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
mkdir -p ${RESULTS_DIR}/ping ${RESULTS_DIR}/tcp ${RESULTS_DIR}/udp_5 ${RESULTS_DIR}/udp_10

get_mgmt_ip() { echo "${DRONES[$1]}" | cut -d':' -f1; }
get_batman_ip() { echo "${DRONES[$1]}" | cut -d':' -f2; }

start_server() {
    local mgmt_ip=$1
    ssh -o StrictHostKeyChecking=no $mgmt_ip "pkill iperf3 2>/dev/null; iperf3 -s -D -p ${PORT}" &
}

run_ping_test() {
    local src=$1
    local dst=$2
    local iter=$3
    local src_mgmt=$(get_mgmt_ip $src)
    local dst_batman=$(get_batman_ip $dst)
    
    ssh -o StrictHostKeyChecking=no $src_mgmt \
        "ping -c 20 ${dst_batman}" > ${RESULTS_DIR}/ping/${src}_to_${dst}_iter${iter}.txt 2>&1
}

run_tcp_test() {
    local src=$1
    local dst=$2
    local iter=$3
    local src_mgmt=$(get_mgmt_ip $src)
    local dst_batman=$(get_batman_ip $dst)
    
    ssh -o StrictHostKeyChecking=no $src_mgmt \
        "iperf3 -c ${dst_batman} -p ${PORT} -t ${DURATION} --json" > ${RESULTS_DIR}/tcp/${src}_to_${dst}_iter${iter}.json 2>&1
}

run_udp_test() {
    local src=$1
    local dst=$2
    local bw=$3
    local iter=$4
    local src_mgmt=$(get_mgmt_ip $src)
    local dst_batman=$(get_batman_ip $dst)
    
    ssh -o StrictHostKeyChecking=no $src_mgmt \
        "iperf3 -c ${dst_batman} -p ${PORT} -u -b ${bw}M -t ${DURATION} --json" > ${RESULTS_DIR}/udp_${bw}/${src}_to_${dst}_iter${iter}.json 2>&1
}

# Main
log_info "Starting Single Link Diagnostic Test (10 iterations)"
log_info "Results: ${RESULTS_DIR}"

# Start servers
for id in 15 11 10 5 16; do
    start_server $(get_mgmt_ip $id)
done
sleep 3

# Test each link
for link_id in 1 2 3 4; do
    IFS=':' read -r src dst <<< "${LINKS[$link_id]}"
    echo ""
    log_info "=== Link $link_id: $src → $dst ==="
    
    for iter in $(seq 1 $ITERATIONS); do
        log_test "Link $link_id iteration $iter/$ITERATIONS"
        
        # Ping
        run_ping_test $src $dst $iter
        sleep 1
        
        # TCP
        run_tcp_test $src $dst $iter
        sleep 2
        
        # UDP 5M
        run_udp_test $src $dst 5 $iter
        sleep 2
        
        # UDP 10M
        run_udp_test $src $dst 10 $iter
        sleep 2
    done
done

log_info "=== Test Complete ==="

# Process results
echo ""
log_info "=== Results Summary ==="

python3 << 'EOF'
import json
import os
import re

results_dir = "/home/k200/workspace/yarn/sdr-telemetry/scripts/results/link_diagnostic_10x_$(date +%Y%m%d_%H%M%S)".replace("$(date +%Y%m%d_%H%M%S)", os.environ.get('RESULTS_DIR', '').split('/')[-1])

# Get the actual results directory
import glob
dirs = glob.glob("/home/k200/workspace/yarn/sdr-telemetry/scripts/results/link_diagnostic_10x_*")
results_dir = dirs[-1] if dirs else ""

print(f"Results dir: {results_dir}")
print()

links = [("15", "11"), ("11", "10"), ("10", "5"), ("5", "16")]

for src, dst in links:
    print(f"=== Link {src} → {dst} ===")
    
    # Ping
    rtt_values = []
    for i in range(1, 11):
        f = f"{results_dir}/ping/{src}_to_{dst}_iter{i}.txt"
        if os.path.exists(f):
            with open(f) as file:
                content = file.read()
                m = re.search(r'rtt min/avg/max/mdev = ([\d.]+)/([\d.]+)/([\d.]+)/([\d.]+)', content)
                if m:
                    rtt_values.append(float(m.group(2)))
    if rtt_values:
        print(f"  Ping: {sum(rtt_values)/len(rtt_values):.2f} ms (avg)")
    
    # TCP
    tcp_values = []
    for i in range(1, 11):
        f = f"{results_dir}/tcp/{src}_to_{dst}_iter{i}.json"
        if os.path.exists(f):
            try:
                with open(f) as file:
                    d = json.load(file)
                    tcp = d['end']['sum_received']['bits_per_second'] / 1e6
                    tcp_values.append(tcp)
            except:
                pass
    if tcp_values:
        print(f"  TCP:  {sum(tcp_values)/len(tcp_values):.2f} Mbps (avg)")
    
    # UDP 5M
    udp5_values = []
    for i in range(1, 11):
        f = f"{results_dir}/udp_5/{src}_to_{dst}_iter{i}.json"
        if os.path.exists(f):
            try:
                with open(f) as file:
                    d = json.load(file)
                    udp = d['end']['sum']['bits_per_second'] / 1e6
                    loss = d['end']['sum'].get('lost_percent', 0)
                    udp5_values.append((udp, loss))
            except:
                pass
    if udp5_values:
        avg_udp = sum(v[0] for v in udp5_values) / len(udp5_values)
        avg_loss = sum(v[1] for v in udp5_values) / len(udp5_values)
        print(f"  UDP5: {avg_udp:.2f} Mbps, Loss: {avg_loss:.2f}%")
    
    print()
EOF
