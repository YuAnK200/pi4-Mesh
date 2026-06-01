#!/bin/bash
#
# MT7916 batman-adv throughput test (drone-5 <-> drone-16)
# Tests 20/40/80 MHz on bat0 interface
# Run from management machine (this host)
#

set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RESULTS_DIR="${SCRIPT_DIR}/results/mt7916_batman_$(date +%Y%m%d_%H%M%S)"
mkdir -p "$RESULTS_DIR"

DRONE5="k200@10.101.129.5"
DRONE16="k200@10.101.129.16"
REMOTE_SCRIPT="/home/k200/scripts/batman_setup_mt7916.sh"
TEST_IP_5="10.0.0.5"
TEST_IP_16="10.0.0.16"
DURATION=10

echo "=== MT7916 Batman-adv Bandwidth Test ==="
echo "Results dir: $RESULTS_DIR"
echo ""

# Ensure both nodes are ready
echo "[1/4] Ensuring batman is up on both nodes..."
ssh -o StrictHostKeyChecking=no "$DRONE5" "sudo systemctl is-active batman" >/dev/null || { echo "ERROR: batman not running on drone-5"; exit 1; }
ssh -o StrictHostKeyChecking=no "$DRONE16" "sudo systemctl is-active batman" >/dev/null || { echo "ERROR: batman not running on drone-16"; exit 1; }
echo "✓ Both batman services active"

# Verify connectivity
echo "[2/4] Verifying connectivity..."
ssh -o StrictHostKeyChecking=no "$DRONE5" "ping -c 2 -W 2 $TEST_IP_16" >/dev/null 2>&1 || { echo "ERROR: drone-5 cannot ping drone-16"; exit 1; }
ssh -o StrictHostKeyChecking=no "$DRONE16" "ping -c 2 -W 2 $TEST_IP_5" >/dev/null 2>&1 || { echo "ERROR: drone-16 cannot ping drone-5"; exit 1; }
echo "✓ Bidirectional ping OK"

# Test sequence
BWS=(20 40 80)
for bw in "${BWS[@]}"; do
    echo ""
    echo "========================================"
    echo "Testing ${bw}MHz (bat0)"
    echo "========================================"
    
    # 1. Set bandwidth on both (parallel)
    echo "  Setting ${bw}MHz mesh..."
    ssh -o StrictHostKeyChecking=no "$DRONE5" "sudo ${REMOTE_SCRIPT} set-bw $bw" >/dev/null 2>&1 &
    ssh -o StrictHostKeyChecking=no "$DRONE16" "sudo ${REMOTE_SCRIPT} set-bw $bw" >/dev/null 2>&1 &
    wait
    sleep 3
    
    # 2. Verify width
    width5=$(ssh -o StrictHostKeyChecking=no "$DRONE5" "iw dev mesh0 info 2>/dev/null | sed -n 's/.*width:[[:space:]]*\([0-9]*\)[[:space:]]*MHz.*/\1/p' | head -1")
    width16=$(ssh -o StrictHostKeyChecking=no "$DRONE16" "iw dev mesh0 info 2>/dev/null | sed -n 's/.*width:[[:space:]]*\([0-9]*\)[[:space:]]*MHz.*/\1/p' | head -1")
    echo "  Widths: drone-5=${width5}MHz, drone-16=${width16}MHz"
    
    # 3. Wait ESTAB
    echo -n "  Waiting peer link"
    for i in $(seq 1 20); do
        pl5=$(ssh -o StrictHostKeyChecking=no "$DRONE5" "iw dev mesh0 station dump 2>/dev/null | grep 'mesh plink' | awk '{print \$3}' | head -1")
        pl16=$(ssh -o StrictHostKeyChecking=no "$DRONE16" "iw dev mesh0 station dump 2>/dev/null | grep 'mesh plink' | awk '{print \$3}' | head -1")
        if [ "$pl5" = "ESTAB" ] && [ "$pl16" = "ESTAB" ]; then
            echo " ✓"
            break
        fi
        echo -n "."
        sleep 1
    done
    if [ "$pl5" != "ESTAB" ] || [ "$pl16" != "ESTAB" ]; then
        echo " ⚠ Peer link not ESTAB, continuing anyway..."
    fi
    
    # 4. Start iperf3 server on drone-5 (bat0 IP)
    echo "  Starting iperf3 server on drone-5 (10.0.0.5)..."
    ssh -o StrictHostKeyChecking=no "$DRONE5" "pkill -f iperf3 2>/dev/null; nohup iperf3 -s -B $TEST_IP_5 > /tmp/iperf_bat0.log 2>&1 & sleep 2; echo \$(pgrep -f 'iperf3 -s') > /tmp/iperf3.pid" 2>/dev/null
    sleep 2
    
    # 5. Run client on drone-16
    echo "  Running iperf3 client from drone-16 to drone-5..."
    result=$(ssh -o StrictHostKeyChecking=no "$DRONE16" "iperf3 -c $TEST_IP_5 -t $DURATION -P 1 2>&1")
    
    # Parse output
    tcp_bw=$(echo "$result" | sed 's/^\[[^]]*\] *//' | awk '/sender/ {print $5}' | tail -1)
    echo "  TCP: ${tcp_bw:-N/A} Mbps"
    
    # 6. Save result
    local_file="${RESULTS_DIR}/batman_${bw}MHz.log"
    echo "$result" > "$local_file"
    echo "${bw}MHz,bat0,${tcp_bw},Mbps" >> "${RESULTS_DIR}/summary.csv"
    
    # 7. Stop server
    ssh -o StrictHostKeyChecking=no "$DRONE5" "pkill -f 'iperf3 -s' 2>/dev/null || true"
    
    echo "  ✓ ${bw}MHz test complete"
done

# Restore 80MHz
echo ""
echo "Restoring 80MHz..."
ssh -o StrictHostKeyChecking=no "$DRONE5" "sudo ${REMOTE_SCRIPT} restore" >/dev/null 2>&1 &
ssh -o StrictHostKeyChecking=no "$DRONE16" "sudo ${REMOTE_SCRIPT} restore" >/dev/null 2>&1 &
wait

echo ""
echo "========================================"
echo "All tests complete!"
echo "Results: $RESULTS_DIR"
echo "CSV: ${RESULTS_DIR}/summary.csv"
cat "${RESULTS_DIR}/summary.csv"
