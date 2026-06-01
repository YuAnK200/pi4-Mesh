#!/bin/bash
#
# MT7916 Batman-adv Comprehensive Stability Test
# Drones: drone-5 (10.101.129.5) <-> drone-16 (10.101.129.16)
# Output: results/mt7916_batman_YYYYMMDD_HHMMSS/
#
# set -e  # disabled - background SSH + wait patterns incompatible

# --- 設定 ---
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TIMESTAMP=$(date +%Y%m%d_%H%M%S)
RESULTS_DIR="${SCRIPT_DIR}/results/mt7916_batman_${TIMESTAMP}"
mkdir -p "$RESULTS_DIR"

DRONE5="k200@10.101.129.5"
DRONE16="k200@10.101.129.16"
REMOTE_SCRIPT="/home/k200/scripts/batman_setup.sh"
IP_5="10.0.0.5"
IP_16="10.0.0.16"
MESH_IF="mesh0"

# 測試參數
DURATION_SHORT=10
DURATION_MEDIUM=30
DURATION_LONG=3600
REPEAT_COUNT=10

# Logging
log() { echo -e "[$(date +%H:%M:%S)] $1"; }
run() { echo ">>> $*"; "$@" 2>&1 | tee -a "$RESULTS_DIR/raw.log"; }

log "========================================"
log "MT7916 Batman-adv Stability Test"
log "Start time: $(date)"
log "Results: $RESULTS_DIR"
log "========================================"

# --- 輔助函數 ---
check_batman() {
    for drone in "$DRONE5" "$DRONE16"; do
        if ! ssh -o StrictHostKeyChecking=no "$drone" "systemctl is-active batman" | grep -q active; then
            log "ERROR: batman not active on $drone"
            return 1
        fi
    done
    return 0
}
wait_estab() {
    local max=${1:-15}
    for i in $(seq 1 $max); do
        pl5=$(ssh -o StrictHostKeyChecking=no "$DRONE5" "iw dev $MESH_IF station dump 2>/dev/null | grep 'mesh plink' | awk '{print \$3}' | head -1")
        pl16=$(ssh -o StrictHostKeyChecking=no "$DRONE16" "iw dev $MESH_IF station dump 2>/dev/null | grep 'mesh plink' | awk '{print \$3}' | head -1")
        if [ "$pl5" = "ESTAB" ] && [ "$pl16" = "ESTAB" ]; then
            return 0
        fi
        sleep 1
    done
    log "WARN: Peer link not ESTAB after ${max}s"
    return 1
}
set_bw() {
    local bw=$1
    ssh -tt -o StrictHostKeyChecking=no "$DRONE5" "sudo ${REMOTE_SCRIPT} set-bw $bw" >/dev/null 2>&1 || true
    ssh -tt -o StrictHostKeyChecking=no "$DRONE16" "sudo ${REMOTE_SCRIPT} set-bw $bw" >/dev/null 2>&1 || true
    sleep 3
    wait_estab 15 || true
}
iperf_server_start() {
    ssh -o StrictHostKeyChecking=no "$DRONE5" "killall -9 iperf3 2>/dev/null; sleep 1; iperf3 -s -B $IP_5 -D" >/dev/null 2>&1 || true
    # wait for port
    local port_ready=false
    for i in $(seq 1 15); do
        if ssh -o StrictHostKeyChecking=no "$DRONE5" "ss -tlnp 2>/dev/null | grep -q :5201"; then
            port_ready=true
            break
        fi
        sleep 1
    done
    if [ "$port_ready" != "true" ]; then
        log "ERROR: iperf3 server failed to start on port 5201"
        return 1
    fi
}
iperf_server_stop() {
    ssh -o StrictHostKeyChecking=no "$DRONE5" "killall -9 iperf3 2>/dev/null; true" >/dev/null 2>&1 || true
}
iperf_run() {
    local duration=$1
    ssh -o StrictHostKeyChecking=no "$DRONE16" "iperf3 -c $IP_5 -t $duration -P 1 2>&1"
}
parse_tcp_bw() {
    # iperf3 last line: sender or receiver line
    local out="$1"
    echo "$out" | sed 's/^\[[^]]*\] *//' | awk '/sender/ {print $5}' | tail -1
}

# --- 檢查初始狀態 ---
log "[PRE] Checking batman services..."
check_batman || exit 1
log "✓ Both batman services active"

log "[PRE] Verifying connectivity..."
ssh -o StrictHostKeyChecking=no "$DRONE5" "ping -c 2 -W 2 $IP_16" >/dev/null 2>&1 || exit 1
ssh -o StrictHostKeyChecking=no "$DRONE16" "ping -c 2 -W 2 $IP_5" >/dev/null 2>&1 || exit 1
log "✓ Connectivity OK"

# 收集基本資訊
log "[INFO] Mesh info (drone-5):"
ssh -o StrictHostKeyChecking=no "$DRONE5" "iw dev $MESH_IF info | grep -E 'type|channel|width|freq'" > "$RESULTS_DIR/mesh_info.txt"
cat "$RESULTS_DIR/mesh_info.txt"
ssh -o StrictHostKeyChecking=no "$DRONE5" "cat /sys/class/net/bat0/address" > "$RESULTS_DIR/bat0_mac.txt"
log "bat0 MAC: $(cat $RESULTS_DIR/bat0_mac.txt)"

# ========================================
# TC-01: Baseline Throughput (20/40/80 MHz)
# ========================================
log ""
log "========================================"
log "TC-01: Baseline Throughput"
log "========================================"

BWS=(20 40 80)
for bw in "${BWS[@]}"; do
    log "Testing ${bw}MHz..."
    
    set_bw $bw
    
    iperf_server_start
    sleep 2
    
    RAW=$(iperf_run $DURATION_SHORT)
    echo "$RAW" > "${RESULTS_DIR}/iperf_${bw}MHz.log"
    
    TCP_BW=$(parse_tcp_bw "$RAW")
    [ -z "$TCP_BW" ] && TCP_BW="N/A"
    log "  Throughput: ${TCP_BW} Mbps"
    echo "${bw}MHz,TCP,${TCP_BW},Mbps" >> "$RESULTS_DIR/summary_throughput.csv"
    
    iperf_server_stop
done

# Restore 80MHz
log "Restoring 80MHz..."
ssh -tt -o StrictHostKeyChecking=no "$DRONE5" "sudo ${REMOTE_SCRIPT} restore" >/dev/null 2>&1 || true
ssh -tt -o StrictHostKeyChecking=no "$DRONE16" "sudo ${REMOTE_SCRIPT} restore" >/dev/null 2>&1 || true
sleep 5

# ========================================
# TC-02: Ping Stability
# ========================================
log ""
log "========================================"
log "TC-02: Ping Stability (1000 pings)"
log "========================================"

ssh -o StrictHostKeyChecking=no "$DRONE5" "ping -i 0.2 -c 1000 $IP_16 2>&1" > "${RESULTS_DIR}/ping_5_to_16.log" 2>&1 &
PID1=$!
ssh -o StrictHostKeyChecking=no "$DRONE16" "ping -i 0.2 -c 1000 $IP_5 2>&1" > "${RESULTS_DIR}/ping_16_to_5.log" 2>&1 &
PID2=$!

wait $PID1 $PID2

# Extract stats (rtt min/avg/max/mdev = 0.451/0.591/1.098/0.253 ms)
PING5_STAT=$(tail -1 "$RESULTS_DIR/ping_5_to_16.log" | sed -n 's/.*= \([^ ]*\) ms/\1/p')
PING16_STAT=$(tail -1 "$RESULTS_DIR/ping_16_to_5.log" | sed -n 's/.*= \([^ ]*\) ms/\1/p')
log "5→16 rtt: $PING5_STAT"
log "16→5 rtt: $PING16_STAT"
# Parse avg loss/rtt
AVG5=$(echo "$PING5_STAT" | awk -F/ '{print $2}')
AVG16=$(echo "$PING16_STAT" | awk -F/ '{print $2}')
echo "Direction,Min,Avg,Max,Loss%" >> "$RESULTS_DIR/ping_summary.csv"
echo "5->16,$PING5_STAT" >> "$RESULTS_DIR/ping_summary.csv"
echo "16->5,$PING16_STAT" >> "$RESULTS_DIR/ping_summary.csv"

# ========================================
# TC-03: Service Restart Recovery
# ========================================
log ""
log "========================================"
log "TC-03: Service Restart Recovery (${REPEAT_COUNT} cycles)"
log "========================================"

> "${RESULTS_DIR}/restart_times.csv"
echo "Cycle,RecoveryTime_s,Success" >> "${RESULTS_DIR}/restart_times.csv"

for i in $(seq 1 $REPEAT_COUNT); do
    log "  Cycle $i/$REPEAT_COUNT: restarting batman..."
    ssh -tt -o StrictHostKeyChecking=no "$DRONE5" "sudo systemctl restart batman" >/dev/null 2>&1 || true
    ssh -tt -o StrictHostKeyChecking=no "$DRONE16" "sudo systemctl restart batman" >/dev/null 2>&1 || true
    
    START=$(date +%s)
    # Wait for ping
    while ! ssh -o StrictHostKeyChecking=no "$DRONE5" "ping -c1 -W1 $IP_16" >/dev/null 2>&1; do
        sleep 0.5
    done
    END=$(date +%s)
    ELAPSED=$((END-START))
    log "    Cycle $i: recovered in ${ELAPSED}s"
    echo "$i,${ELAPSED},OK" >> "${RESULTS_DIR}/restart_times.csv"
done

# ========================================
# TC-04: Bandwidth Switching Stability
# ========================================
log ""
log "========================================"
log "TC-04: Bandwidth Switching (20→40→80 × 3 cycles)"
log "========================================"

CYCLES=3
> "${RESULTS_DIR}/switching.csv"
echo "Cycle,Bandwidth,Throughput_Mbps,ESTAB_Time_s" >> "${RESULTS_DIR}/switching.csv"

for cycle in $(seq 1 $CYCLES); do
    for bw in 20 40 80 40; do
        log "  Cycle ${cycle}, ${bw}MHz"
        set_bw $bw
        # Measure ESTAB time
        ESTAB_TIME=0
        for i in $(seq 1 20); do
            pl5=$(ssh -o StrictHostKeyChecking=no "$DRONE5" "iw dev $MESH_IF station dump 2>/dev/null | grep 'mesh plink' | awk '{print \$3}' | head -1")
            if [ "$pl5" = "ESTAB" ]; then ESTAB_TIME=$i; break; fi
            sleep 1
        done
        log "    ESTAB in ${ESTAB_TIME}s"
        
        iperf_server_start
        sleep 2
        RAW=$(iperf_run $DURATION_MEDIUM)
        TCP_BW=$(parse_tcp_bw "$RAW")
        iperf_server_stop
        
        echo "${cycle},${bw},${TCP_BW},${ESTAB_TIME}" >> "${RESULTS_DIR}/switching.csv"
        log "    Throughput: ${TCP_BW} Mbps"
    done
done

# ========================================
# TC-05: Multi-Stream Throughput
# ========================================
log ""
log "========================================"
log "TC-05: Multi-Stream (Parallel iperf3)"
log "========================================"

> "${RESULTS_DIR}/multistream.csv"
echo "Streams,Throughput_Mbps" >> "${RESULTS_DIR}/multistream.csv"

# Ensure 80MHz
set_bw 80

for p in 1 2 4 8; do
    log "  Testing with -P $p streams..."
    iperf_server_start
    sleep 2
    RAW=$(ssh -o StrictHostKeyChecking=no "$DRONE16" "iperf3 -c $IP_5 -t $DURATION_MEDIUM -P $p 2>&1")
    echo "$RAW" > "${RESULTS_DIR}/multistream_p${p}.log"
    # Try SUM line first (for multi-stream), then fallback to single receiver line
    TCP_BW=$(echo "$RAW" | awk '/\[SUM\].*receiver/ {print $6}' | tail -1)
    [ -z "$TCP_BW" ] && TCP_BW=$(echo "$RAW" | sed 's/^\[[^]]*\] *//' | awk '/receiver/ && /Mbits/ {print $5}' | tail -1)
    [ -z "$TCP_BW" ] && TCP_BW="0"
    log "    Total: ${TCP_BW} Mbps (${p} streams)"
    echo "${p},${TCP_BW}" >> "${RESULTS_DIR}/multistream.csv"
    iperf_server_stop
done

# ========================================
# TC-06: UDP Stress Test
# ========================================
log ""
log "========================================"
log "TC-06: UDP Stress (800Mbit, 1472 bytes)"
log "========================================"

> "${RESULTS_DIR}/udp.csv"
echo "Bandwidth,Target_Mbps,Actual_Mbps,Loss_pct,Jitter_ms" >> "${RESULTS_DIR}/udp.csv"

for bw in 200 500 800; do
    log "  UDP target: ${bw}Mbps..."
    iperf_server_start
    sleep 2
    RAW=$(ssh -o StrictHostKeyChecking=no "$DRONE16" "iperf3 -c $IP_5 -u -b ${bw}M -l 1472 -t $DURATION_MEDIUM 2>&1")
    echo "$RAW" > "${RESULTS_DIR}/udp_${bw}M.log"
    # Parse receiver line - UDP format: [ ID] Interval Transfer Bitrate Jitter Loss-datagrams receiver
    # After removing [ID]: 0.00-5.00 sec 119 MBytes 200 Mbits/sec 0.025 ms 0/84904 (0%) receiver
    UDP_BW=$(echo "$RAW" | sed 's/^\[[^]]*\] *//' | awk '/receiver/ {print $5}')
    UDP_LOSS=$(echo "$RAW" | sed 's/^\[[^]]*\] *//' | awk '/receiver/ {print $10}' | tr -d '()%')
    UDP_JITTER=$(echo "$RAW" | sed 's/^\[[^]]*\] *//' | awk '/receiver/ {print $7}')
    log "    Actual: ${UDP_BW} Mbps, loss: ${UDP_LOSS}%, jitter: ${UDP_JITTER} ms"
    echo "${bw},${UDP_BW},${UDP_LOSS},${UDP_JITTER}" >> "${RESULTS_DIR}/udp.csv"
    iperf_server_stop
done

# ========================================
# TC-07: Long-run 80MHz (1 hour)
# ========================================
log ""
log "========================================"
log "TC-07: Long-run 80MHz (1 hour)"
log "========================================"

log "Starting 1-hour iperf3 (Ctrl-C to stop early)..."
set_bw 80
iperf_server_start
sleep 2

# Run in background, capture output locally
nohup ssh -o StrictHostKeyChecking=no "$DRONE16" "iperf3 -c $IP_5 -t $DURATION_LONG -P 1 --interval 30" > "${RESULTS_DIR}/longrun_full.log" 2>&1 &
IPERF_PID=$!

# Monitor every 30s for 1h
SECONDS=0
while [ $SECONDS -lt $DURATION_LONG ]; do
    sleep 30
    if ! kill -0 $IPERF_PID 2>/dev/null; then
        log "iperf3 finished early"
        break
    fi
    # Quick stats
    if [ -f "${RESULTS_DIR}/longrun_full.log" ]; then
        tail -5 "${RESULTS_DIR}/longrun_full.log" | grep -E 'Mbits|sender'
    fi
done

# Wait iperf to finish
wait $IPERF_PID 2>/dev/null
iperf_server_stop

log "Long-run test complete."

# ========================================
# Cleanup & Summary
# ========================================
log ""
log "========================================"
log "Test Complete!"
log "========================================"
log "Results directory: $RESULTS_DIR"
log ""
log "=== Summary ==="
if [ -f "$RESULTS_DIR/summary_throughput.csv" ]; then
    log "Throughput:"
    column -t -s, "$RESULTS_DIR/summary_throughput.csv" | tail -n +2
fi
if [ -f "$RESULTS_DIR/ping_summary.csv" ]; then
    log "Ping stability:"
    column -t -s, "$RESULTS_DIR/ping_summary.csv" | tail -n +2
fi
if [ -f "$RESULTS_DIR/restart_times.csv" ]; then
    AVG_RESTART=$(awk -F, 'NR>1{sum+=$2}END{printf "%.1f",sum/NR}' "$RESULTS_DIR/restart_times.csv")
    log "Avg restart recovery: ${AVG_RESTART}s"
fi

log "All logs saved to $RESULTS_DIR"
