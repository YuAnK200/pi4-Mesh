#!/bin/bash
# Fetch iperf results from all drones
# Usage: ./fetch_iperf_results.sh

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RESULTS_DIR="${SCRIPT_DIR}/results"
mkdir -p ${RESULTS_DIR}

# Drone list: hostname, ssh_ip, batman_ip
declare -a DRONES=(
    "drone-5:10.101.129.5:10.0.0.5"
    "drone-10:10.101.129.10:10.0.0.10"
    "drone-11:10.101.129.11:10.0.0.11"
    "drone-15:10.101.129.15:10.0.0.15"
    "drone-16:10.101.129.16:10.0.0.16"
)

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

log_info() { echo -e "${GREEN}[INFO]${NC} $1"; }

echo "=== Multicast iPerf Results Collection ==="
echo ""

for drone in "${DRONES[@]}"; do
    IFS=':' read -r hostname ssh_ip batman_ip <<< "$drone"
    
    echo "--- $hostname ($ssh_ip) ---"
    
    # Get latest log file and show last result
    result=$(ssh -o StrictHostKeyChecking=no -o ConnectTimeout=10 $ssh_ip \
        "ls -t iperf_mcast_*.log 2>/dev/null | head -1" 2>/dev/null)
    
    if [ -n "$result" ]; then
        ssh -o StrictHostKeyChecking=no $ssh_ip "tail -n 1 $result" 2>/dev/null || echo "No data"
        
        # Copy log file
        scp -o StrictHostKeyChecking=no -o ConnectTimeout=10 \
            "$ssh_ip:$result" "${RESULTS_DIR}/${hostname}_${result}" 2>/dev/null
        log_info "Saved: ${hostname}_${result}"
    else
        echo "No log file found"
    fi
    
    echo ""
done

echo "=== Summary ==="
echo "Results saved to: ${RESULTS_DIR}/"
ls -la ${RESULTS_DIR}/
