#!/bin/bash
#
# Master RTCP RTT Test Script - runs all paths with multiple rounds
# Usage: ./run_all_rtcp_rtt_tests.sh [duration_sec] [rounds_per_test]
#
# Example: ./run_all_rtcp_rtt_tests.sh 60 10

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DURATION=${1:-60}
ROUNDS=${2:-10}

declare -A DRONES=(
    ["15"]="10.101.129.15:10.0.0.15"
    ["11"]="10.101.129.11:10.0.0.11"
    ["10"]="10.101.129.10:10.0.0.10"
    ["5"]="10.101.129.5:10.0.0.5"
    ["16"]="10.101.129.16:10.0.0.16"
)

declare -A ETH_PEERS=(
    ["16"]="10.101.129.16:10.0.0.16"
)

MESH_LINKS=(
    "15:11"
    "15:16"
    "15:5"
    "15:10"
)

RESULTS_DIR="${SCRIPT_DIR}/results/rtcp_rtt_$(date +%Y%m%d_%H%M%S)"
mkdir -p ${RESULTS_DIR}

GREEN='\033[0;32m'
BLUE='\033[0;34m'
NC='\033[0m'

log_info() { echo -e "${GREEN}[INFO]${NC} $1"; }
log_test() { echo -e "${BLUE}[TEST]${NC} $1"; }

get_mgmt_ip() { echo "${DRONES[$1]}" | cut -d':' -f1; }
get_batman_ip() { echo "${DRONES[$1]}" | cut -d':' -f2; }

log_info "Starting RTCP RTT Master Test"
log_info "Duration: ${DURATION}s per test"
log_info "Rounds: ${ROUNDS} per path"
log_info "Results: ${RESULTS_DIR}"

TOTAL_TESTS=0
PASSED_TESTS=0

for rx in 16; do
    log_info "=== Testing Ethernet: 10 → ${rx} ==="
    TX_MGMT="10.101.129.10"
    RX_MGMT="10.101.129.${rx}"
    TX_MESH="10.0.0.10"
    RX_MESH="10.0.0.${rx}"
    
    TOTAL_TESTS=$((TOTAL_TESTS + 1))
    
    echo "[Test ${TOTAL_TESTS}] Running Ethernet 10 → ${rx}..."
    bash ${SCRIPT_DIR}/run_rtcp_rtt_test.sh_single ${TX_MGMT} ${TX_MESH} ${RX_MGMT} ${RX_MESH} ${DURATION} ${ROUNDS} ${RESULTS_DIR}/ethernet_10_${rx}
    
    if [ $? -eq 0 ]; then
        PASSED_TESTS=$((PASSED_TESTS + 1))
    fi
done

for link in "${MESH_LINKS[@]}"; do
    IFS=':' read -r tx rx <<< "$link"
    
    TX_MGMT="10.101.129.${tx}"
    RX_MGMT="10.101.129.${rx}"
    TX_MESH="10.0.0.${tx}"
    RX_MESH="10.0.0.${rx}"
    
    log_info "=== Testing Mesh: ${tx} → ${rx} ==="
    
    TOTAL_TESTS=$((TOTAL_TESTS + 1))
    
    echo "[Test ${TOTAL_TESTS}] Running mesh ${tx} → ${rx}..."
    bash ${SCRIPT_DIR}/run_rtcp_rtt_test.sh_single ${TX_MGMT} ${TX_MESH} ${RX_MGMT} ${RX_MESH} ${DURATION} ${ROUNDS} ${RESULTS_DIR}/mesh_${tx}_${rx}
    
    if [ $? -eq 0 ]; then
        PASSED_TESTS=$((PASSED_TESTS + 1))
    fi
done

log_info "=== All Tests Complete: ${PASSED_TESTS}/${TOTAL_TESTS} passed ==="

log_info "=== Generating Summary ==="

python3 << EOF
import os
import glob
import csv

results_dir = "${RESULTS_DIR}"
print(f"Results dir: {results_dir}")
print()

tests = []

# Ethernet
eth_dir = glob.glob(f"{results_dir}/ethernet_*")
for d in eth_dir:
    agg = f"{d}/aggregated.csv"
    if os.path.exists(agg):
        with open(agg) as f:
            reader = csv.DictReader(f)
            rows = list(reader)
            if rows:
                avg_row = [r for r in rows if r.get('round') == 'avg']
                if avg_row:
                    r = avg_row[0]
                    tests.append({
                        'path': d.split('/')[-1].replace('_', ' → '),
                        'avg': float(r['avg_rtt_ms']),
                        'min': float(r['min_rtt_ms']),
                        'max': float(r['max_rtt_ms']),
                        'samples': int(r['samples'])
                    })

# Mesh
mesh_dir = glob.glob(f"{results_dir}/mesh_*")
for d in mesh_dir:
    agg = f"{d}/aggregated.csv"
    if os.path.exists(agg):
        with open(agg) as f:
            reader = csv.DictReader(f)
            rows = list(reader)
            if rows:
                avg_row = [r for r in rows if r.get('round') == 'avg']
                if avg_row:
                    r = avg_row[0]
                    tests.append({
                        'path': d.split('/')[-1].replace('_', ' → '),
                        'avg': float(r['avg_rtt_ms']),
                        'min': float(r['min_rtt_ms']),
                        'max': float(r['max_rtt_ms']),
                        'samples': int(r['samples'])
                    })

print("| Path | Avg RTT | Min RTT | Max RTT | Samples |")
print("|------|---------|---------|---------|---------|")
for t in sorted(tests, key=lambda x: x['avg']):
    print(f"| {t['path']} | **{t['avg']:.2f}ms** | {t['min']:.2f}ms | {t['max']:.2f}ms | {t['samples']} |")

print()
print("All tests < 200ms target: ", "✓ PASS" if all(t['avg'] < 200 for t in tests) else "✗ FAIL")
EOF

log_info "Done!"
