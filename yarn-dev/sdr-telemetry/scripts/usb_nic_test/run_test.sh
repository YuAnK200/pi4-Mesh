#!/usr/bin/env bash
# run_test.sh - 執行 USB NIC 效能測試
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/config.sh"

CONFIG="${1:?用法: $0 <A-wlan0|B-wlan2> [rounds]}"
ROUNDS="${2:-$ROUNDS}"
DURATION="${3:-10}"  # iperf duration, default 10s for faster testing

RESULTS_DIR="$OUTDIR/$CONFIG"
mkdir -p "$RESULTS_DIR"

echo "=== USB NIC 效能測試 ==="
echo "Config: $CONFIG"
echo "Rounds: $ROUNDS"
echo "Duration: ${DURATION}s"
echo "Output: $RESULTS_DIR"
echo ""

# CSV header
echo "config,test_id,hop,round,metric,value,unit" > "$RESULTS_DIR/results.csv"

log_result() {
    echo "$CONFIG,$1,$2,$3,$4,$5,$6" >> "$RESULTS_DIR/results.csv"
}

# ========== Ping 測試 ==========
run_ping_test() {
    local hop="$1"
    local src_ip="$2"
    local dst_ip="$3"
    local label="$4"
    
    echo "  Ping ${label} (${src_ip} → ${dst_ip})"
    mkdir -p "$RESULTS_DIR/ping"
    
    for i in $(seq 1 $ROUNDS); do
        echo -n "    Round $i/$ROUNDS..."
        local outfile="$RESULTS_DIR/ping/${label}_round${i}.txt"
        
        ssh_cmd "$src_ip" "ping -c 50 -i 0.05 $dst_ip" > "$outfile" 2>&1 || true
        
        # 用 python 解析 ping 結果
        python3 -c "
import re
with open('$outfile') as f:
    content = f.read()
# rtt line: rtt min/avg/max/mdev = 0.805/1.234/1.620/0.123 ms
m = re.search(r'rtt min/avg/max/mdev = ([\d.]+)/([\d.]+)/([\d.]+)/([\d.]+)', content)
loss_m = re.search(r'(\d+)% packet loss', content)
if m:
    print(f'min_rtt,{m.group(1)},ms')
    print(f'avg_rtt,{m.group(2)},ms')
    print(f'max_rtt,{m.group(3)},ms')
    print(f'jitter,{m.group(4)},ms')
if loss_m:
    print(f'loss,{loss_m.group(1)},%')
" 2>/dev/null | while IFS=',' read -r metric value unit; do
            log_result "PING" "$hop" "$i" "$metric" "$value" "$unit"
        done
        
        # 顯示結果
        local avg=$(grep -oP 'avg_rtt,\K[\d.]+' "$RESULTS_DIR/results.csv" | tail -1)
        local loss=$(grep "PING,$hop,$i,loss" "$RESULTS_DIR/results.csv" | tail -1 | cut -d',' -f5)
        echo " avg=${avg:-?}ms loss=${loss:-?}%"
        sleep 0.5
    done
}

# ========== TCP 測試 ==========
run_tcp_test() {
    local hop="$1"
    local src_ip="$2"
    local dst_ip="$3"
    local label="$4"
    
    echo "  TCP ${label} (${src_ip} → ${dst_ip})"
    mkdir -p "$RESULTS_DIR/tcp"
    
    ssh_cmd "$dst_ip" "pkill iperf3 2>/dev/null; iperf3 -s -p $IPERF_PORT -D" || true
    sleep 1
    
    for i in $(seq 1 $ROUNDS); do
        echo -n "    Round $i/$ROUNDS..."
        local outfile="$RESULTS_DIR/tcp/${label}_round${i}.json"
        
        ssh_cmd "$src_ip" "iperf3 -c $dst_ip -p $IPERF_PORT -t $DURATION -J" > "$outfile" 2>&1 || true
        
        python3 -c "
import json
try:
    with open('$outfile') as f:
        d = json.load(f)
    tp = d['end']['sum_received']['bits_per_second'] / 1e6
    retx = d['end']['sum_sent'].get('retransmits', 0)
    print(f'throughput,{tp:.2f},Mbps')
    print(f'retransmits,{retx},')
except Exception as e:
    print('throughput,-1,Mbps')
" 2>/dev/null | while IFS=',' read -r metric value unit; do
            log_result "TCP" "$hop" "$i" "$metric" "$value" "$unit"
        done
        
        local tp=$(grep "TCP,$hop,$i,throughput" "$RESULTS_DIR/results.csv" | tail -1 | cut -d',' -f5)
        echo " ${tp:-?} Mbps"
        sleep 1
    done
    
    ssh_cmd "$dst_ip" "pkill iperf3 2>/dev/null" || true
}

# ========== UDP 測試 ==========
run_udp_test() {
    local hop="$1"
    local src_ip="$2"
    local dst_ip="$3"
    local bw="$4"
    local label="$5"
    
    echo "  UDP ${label} (${src_ip} → ${dst_ip}, -b $bw)"
    mkdir -p "$RESULTS_DIR/udp_${label}"
    
    ssh_cmd "$dst_ip" "pkill iperf3 2>/dev/null; iperf3 -s -p $IPERF_PORT -D" || true
    sleep 1
    
    local bw_flag="-b 0"
    [ "$bw" != "0" ] && bw_flag="-b ${bw}"
    
    for i in $(seq 1 $ROUNDS); do
        echo -n "    Round $i/$ROUNDS..."
        local outfile="$RESULTS_DIR/udp_${label}/${label}_round${i}.json"
        
        ssh_cmd "$src_ip" "iperf3 -c $dst_ip -p $IPERF_PORT -u $bw_flag -t $DURATION -J" > "$outfile" 2>&1 || true
        
        python3 -c "
import json
try:
    with open('$outfile') as f:
        d = json.load(f)
    tp = d['end']['sum']['bits_per_second'] / 1e6
    jit = d['end']['sum'].get('jitter_ms', 0)
    loss = d['end']['sum'].get('lost_percent', 0)
    print(f'throughput,{tp:.2f},Mbps')
    print(f'jitter,{jit:.3f},ms')
    print(f'loss,{loss:.2f},%')
except:
    print('throughput,-1,Mbps')
" 2>/dev/null | while IFS=',' read -r metric value unit; do
            log_result "UDP-${label}" "$hop" "$i" "$metric" "$value" "$unit"
        done
        
        local tp=$(grep "UDP-${label},$hop,$i,throughput" "$RESULTS_DIR/results.csv" | tail -1 | cut -d',' -f5)
        local loss=$(grep "UDP-${label},$hop,$i,loss" "$RESULTS_DIR/results.csv" | tail -1 | cut -d',' -f5)
        echo " ${tp:-?} Mbps loss=${loss:-?}%"
        sleep 1
    done
    
    ssh_cmd "$dst_ip" "pkill iperf3 2>/dev/null" || true
}

# ========== 主測試 ==========

echo "=== Phase 1: Ping ==="
run_ping_test "1" "$SRC" "$RELAY_BAT" "1hop"
run_ping_test "2" "$SRC" "$DST_BAT" "2hop"

echo ""
echo "=== Phase 2: TCP ==="
run_tcp_test "1" "$SRC" "$RELAY_BAT" "1hop"
run_tcp_test "2" "$SRC" "$DST_BAT" "2hop"

echo ""
echo "=== Phase 3: UDP ==="
run_udp_test "1" "$SRC" "$RELAY_BAT" "0" "max_1hop"
run_udp_test "2" "$SRC" "$DST_BAT" "0" "max_2hop"
run_udp_test "2" "$SRC" "$DST_BAT" "10M" "10M_2hop"
run_udp_test "2" "$SRC" "$DST_BAT" "25M" "25M_2hop"

echo ""
echo "=== $CONFIG 測試完成 ==="
echo "結果: $RESULTS_DIR/results.csv"
