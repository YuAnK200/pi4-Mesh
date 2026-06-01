#!/bin/bash
#
# MT7916 batman-adv throughput test (drone-5 <-> drone-16)
# Tests 20/40/80 MHz on bat0 using iperf3
#

set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TIMESTAMP=$(date +%Y%m%d_%H%M%S)
RESULTS_DIR="${SCRIPT_DIR}/results/mt7916_batman_${TIMESTAMP}"
mkdir -p "$RESULTS_DIR"

CSV_FILE="${RESULTS_DIR}/summary.csv"
echo "Bandwidth,Metric,Value,Unit" > "$CSV_FILE"

DRONE5="k200@10.101.129.5"
DRONE16="k200@10.101.129.16"
REMOTE_SCRIPT="/home/k200/scripts/batman_setup_mt7916.sh"
IP_5="10.0.0.5"
IP_16="10.0.0.16"
DURATION=15

log() { echo -e "[$(date +%H:%M:%S)] $1"; }

log "=== Starting MT7916 batman-adv bandwidth test ==="
log "Results: $RESULTS_DIR"

# Check services
log "Checking batman service status..."
for drone in "$DRONE5" "$DRONE16"; do
    if ! ssh -o StrictHostKeyChecking=no "$drone" "systemctl is-active batman" | grep -q active; then
        log "ERROR: batman not active on $drone"
        exit 1
    fi
done
log "✓ Both batman services active"

# Connectivity check
log "Verifying connectivity..."
ssh -o StrictHostKeyChecking=no "$DRONE5" "ping -c 2 -W 2 $IP_16" >/dev/null 2>&1 || { log "FAIL: 5->16 ping"; exit 1; }
ssh -o StrictHostKeyChecking=no "$DRONE16" "ping -c 2 -W 2 $IP_5" >/dev/null 2>&1 || { log "FAIL: 16->5 ping"; exit 1; }
log "✓ Bidirectional ping OK"

BWS=(20 40 80)
for bw in "${BWS[@]}"; do
    log ""
    log "--- Testing ${bw}MHz ---"
    
    # Set bandwidth on both
    log "Setting mesh to ${bw}MHz..."
    ssh -o StrictHostKeyChecking=no "$DRONE5" "sudo ${REMOTE_SCRIPT} set-bw $bw" >/dev/null 2>&1 &
    ssh -o StrictHostKeyChecking=no "$DRONE16" "sudo ${REMOTE_SCRIPT} set-bw $bw" >/dev/null 2>&1 &
    wait
    sleep 3
    
    # Verify settings
    w5=$(ssh -o StrictHostKeyChecking=no "$DRONE5" "iw dev mesh0 info 2>/dev/null | sed -n 's/.*width:[[:space:]]*\([0-9]*\)[[:space:]]*MHz.*/\1/p' | head -1")
    w16=$(ssh -o StrictHostKeyChecking=no "$DRONE16" "iw dev mesh0 info 2>/dev/null | sed -n 's/.*width:[[:space:]]*\([0-9]*\)[[:space:]]*MHz.*/\1/p' | head -1")
    log "Actual width: drone-5=${w5}MHz, drone-16=${w16}MHz"
    
    # Wait ESTAB
    log "Waiting mesh peer link ESTAB..."
    ESTAB=0
    for i in $(seq 1 20); do
        pl5=$(ssh -o StrictHostKeyChecking=no "$DRONE5" "iw dev mesh0 station dump 2>/dev/null | grep 'mesh plink' | awk '{print \$3}' | head -1")
        pl16=$(ssh -o StrictHostKeyChecking=no "$DRONE16" "iw dev mesh0 station dump 2>/dev/null | grep 'mesh plink' | awk '{print \$3}' | head -1")
        if [ "$pl5" = "ESTAB" ] && [ "$pl16" = "ESTAB" ]; then
            log "✓ Peer link ESTAB"
            ESTAB=1
            break
        fi
        sleep 1
    done
    [ $ESTAB -eq 1 ] || log "⚠ Peer link not fully ESTAB"
    
    # Start iperf3 server (daemon)
    log "Starting iperf3 server on drone-5..."
    ssh -o StrictHostKeyChecking=no "$DRONE5" "pkill -f 'iperf3.*-s' 2>/dev/null; sleep 1; iperf3 -s -B $IP_5 -D" >/dev/null 2>&1
    sleep 2
    if ! ssh -o StrictHostKeyChecking=no "$DRONE5" "ss -tln | grep -q :5201"; then
        log "ERROR: iperf3 server not listening"
    fi
    
    # Run client test
    log "Running iperf3 client (${DURATION}s)..."
    RAW=$(ssh -o StrictHostKeyChecking=no "$DRONE16" "iperf3 -c $IP_5 -t $DURATION -P 1 2>&1")
    echo "$RAW" > "${RESULTS_DIR}/iperf_${bw}MHz.log"
    
    TCP_BW=$(echo "$RAW" | tail -1 | awk '{print $(NF-3)}')
    [ -z "$TCP_BW" ] && TCP_BW="N/A"
    log "TCP Throughput: ${TCP_BW} Mbps"
    
    # Save to CSV
    echo "${bw}MHz,TCP,${TCP_BW},Mbps" >> "$CSV_FILE"
done

# Cleanup server
ssh -o StrictHostKeyChecking=no "$DRONE5" "pkill -f 'iperf3.*-s' 2>/dev/null" >/dev/null

# Restore 80MHz
log ""
log "Restoring 80MHz..."
ssh -o StrictHostKeyChecking=no "$DRONE5" "sudo ${REMOTE_SCRIPT} restore" >/dev/null 2>&1 &
ssh -o StrictHostKeyChecking=no "$DRONE16" "sudo ${REMOTE_SCRIPT} restore" >/dev/null 2>&1 &
wait
log "✓ Restored 80MHz"

log ""
log "========================================"
log "Test complete!"
log "Results: $RESULTS_DIR"
log ""
log "=== Summary ==="
column -t -s, "$CSV_FILE"
