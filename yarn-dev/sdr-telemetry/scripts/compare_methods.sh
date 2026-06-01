#!/usr/bin/env bash
# compare_methods.sh
# 比較 batman_setup.sh vs mesh_rejoin.sh 的 recovery，附 tcpdump 證據
#
# 輸出:
#   /tmp/compare_results/  - pcap + ping log + 分析報告

set -euo pipefail

DRONE15="10.101.129.15"
DRONE11="10.101.129.11"
DRONE16="10.101.129.16"
OUTDIR="/tmp/compare_results"
OGM=200

run_on() { ssh -o ConnectTimeout=5 -o StrictHostKeyChecking=no "$1" "${@:2}" 2>/dev/null; }

mkdir -p "$OUTDIR"

# ===== 重置 mesh =====
echo "重置 mesh..."
for m in $DRONE15 $DRONE11 $DRONE16; do
    run_on "$m" "sudo pkill -9 iperf3; pkill -9 ping; sudo pkill -9 tcpdump; sudo ip link del bat0 2>/dev/null" || true
done
for m in $DRONE15 $DRONE11 $DRONE16; do
    run_on "$m" "sudo /home/k200/scripts/batman_setup.sh setup" | tail -1
    run_on "$m" "sudo batctl it $OGM; sudo batctl -m bat0 hop_penalty 30" 2>/dev/null || true
done
sleep 15

echo "驗證..."
if ! run_on "$DRONE15" "ping -c 2 -W 2 10.0.0.16" | grep -q "2 received"; then
    echo "❌ mesh 異常"; exit 1
fi
echo "✅ mesh 正常"
echo ""

# ===== 測試函數 =====
run_test() {
    local method="$1"      # batman_setup 或 mesh_rejoin
    local script="$2"      # 實際 script 路徑
    local label="$3"       # 標籤
    
    echo "=========================================="
    echo "測試: $label"
    echo "=========================================="
    
    local pcap_wlan="$OUTDIR/${method}_wlan0.pcap"
    local pcap_bat="$OUTDIR/${method}_bat0.pcap"
    local ping_log="$OUTDIR/${method}_ping.log"
    
    # 清理
    run_on "$DRONE15" "pkill -9 ping; sudo pkill -9 tcpdump" || true
    run_on "$DRONE16" "sudo pkill -9 iperf3" || true
    sleep 2
    
    # 啟動 tcpdump
    run_on "$DRONE15" "sudo tcpdump -i wlan0 -n -w ${pcap_wlan} 'ether proto 0x4305 or arp or icmp' > /dev/null 2>&1 &"
    run_on "$DRONE15" "sudo tcpdump -i bat0 -n -w ${pcap_bat} 'arp or icmp' > /dev/null 2>&1 &"
    
    # 啟動 ping
    run_on "$DRONE15" "nohup ping -D -O -i 0.2 -W 1 10.0.0.16 > ${ping_log} 2>&1 &"
    sleep 5
    
    # 確認 ping
    local cnt=$(run_on "$DRONE15" "grep 'bytes from' ${ping_log} | wc -l")
    if [ "$cnt" -lt 10 ]; then
        echo "❌ ping 未運作"; return
    fi
    echo "  Baseline: ${cnt} pings OK"
    
    # Stop
    echo "  Stop drone-11..."
    run_on "$DRONE11" "sudo $script stop" > /dev/null
    local stop_time=$(date +%s.%N)
    sleep 5
    
    # Start
    echo "  Start drone-11..."
    local start_time=$(date +%s.%N)
    run_on "$DRONE11" "sudo $script start" > /dev/null
    local t_up=$(date +%s.%N)
    
    # 確保 OGM 正確
    run_on "$DRONE11" "sudo batctl it $OGM" 2>/dev/null || true
    
    # 等待恢復
    sleep 12
    
    # 停止 tcpdump
    run_on "$DRONE15" "sudo pkill -2 tcpdump; sudo pkill -2 tcpdump" || true
    sleep 1
    
    # 複製 pcap 到本地
    run_on "$DRONE15" "cat ${pcap_wlan}" > "$OUTDIR/${method}_wlan0.pcap" 2>/dev/null || true
    run_on "$DRONE15" "cat ${pcap_bat}" > "$OUTDIR/${method}_bat0.pcap" 2>/dev/null || true
    run_on "$DRONE15" "cat ${ping_log}" > "$OUTDIR/${method}_ping.log" 2>/dev/null || true
    
    # 分析
    echo ""
    echo "  === 結果 ==="
    
    # Ping recovery
    local first_ping=$(run_on "$DRONE15" "grep 'bytes from' ${ping_log} | awk -F'[][]' 'strtonum(\\\$2) > ${t_up} {print \\\$2; exit}'" 2>/dev/null)
    if [ -n "$first_ping" ]; then
        local rec=$(python3 -c "print(f'{$first_ping - $t_up:.2f}')")
        echo "  Recovery (T_batman_up → ping): ${rec}s"
    else
        echo "  Recovery: 未偵測到（用 gap 分析）"
    fi
    
    # Gap analysis
    local gap_info=$(run_on "$DRONE15" "grep 'bytes from' ${ping_log} | awk -F'[][]' '{print \$2}'" 2>/dev/null | python3 -c "
import sys
ts = [float(x.strip()) for x in sys.stdin if x.strip()]
if len(ts) < 2:
    print('NO_DATA')
    sys.exit()
max_gap = 0
for i in range(1, len(ts)):
    gap = ts[i] - ts[i-1]
    if gap > max_gap:
        max_gap = gap
        gap_end = ts[i]
        gap_start = ts[i-1]
t_up = $t_up
rec = gap_end - t_up
if rec < 0: rec = 0
print(f'gap={max_gap:.2f}s  recovery={rec:.2f}s')
")
    echo "  Gap analysis: $gap_info"
    
    # OGM analysis from wlan0 pcap
    echo ""
    echo "  === OGM 分析 (wlan0) ==="
    if [ -s "$OUTDIR/${method}_wlan0.pcap" ]; then
        tshark -r "$OUTDIR/${method}_wlan0.pcap" -T fields -e frame.time_relative -e eth.src -E separator=, -Y "batadv" 2>/dev/null | python3 -c "
import sys
from collections import defaultdict
MACS = {'e4:5f:01:f4:a2:40':'d11','2c:cf:67:de:47:e4':'d15','2c:cf:67:de:45:74':'d16','2c:cf:67:ec:9b:5c':'unk','00:c0:ca:b9:6b:ed':'d15'}
ogm = defaultdict(lambda: defaultdict(int))
for line in sys.stdin:
    p = line.strip().split(',')
    if len(p)<2: continue
    ogm[int(float(p[0]))][MACS.get(p[1].strip(),p[1].strip())] += 1
# Find disruption
had_d11 = False
stop_sec = None
start_sec = None
for sec in sorted(ogm.keys()):
    d11 = ogm[sec].get('d11', 0)
    if d11 > 0: had_d11 = True
    if had_d11 and d11 == 0 and stop_sec is None: stop_sec = sec
    if stop_sec and d11 > 0 and start_sec is None: start_sec = sec
if stop_sec and start_sec:
    print(f'  d11 OGM stop: sec {stop_sec}')
    print(f'  d11 OGM resume: sec {start_sec}')
    print(f'  OGM disruption: {start_sec - stop_sec}s')
    print()
    print(f'  Sec  | d15  | d11  | d16  |')
    for sec in sorted(ogm.keys()):
        if sec < stop_sec - 2 or sec > start_sec + 3: continue
        d15 = ogm[sec].get('d15', 0); d11 = ogm[sec].get('d11', 0); d16 = ogm[sec].get('d16', 0)
        tag = ''
        if sec == stop_sec: tag = ' ← STOP'
        elif sec == start_sec: tag = ' ← START'
        print(f'   {sec:3d} | {d15:4d} | {d11:4d} | {d16:4d} |{tag}')
" 2>/dev/null
    fi
    
    # ICMP analysis from bat0 pcap
    echo ""
    echo "  === ICMP 分析 (bat0) ==="
    if [ -s "$OUTDIR/${method}_bat0.pcap" ]; then
        tshark -r "$OUTDIR/${method}_bat0.pcap" -T fields -e frame.time_relative -e ip.src -e ip.dst -e icmp.type -E separator=, -Y "icmp" 2>/dev/null | python3 -c "
import sys
data = []
for line in sys.stdin:
    p = line.strip().split(',')
    if len(p) < 4: continue
    t = float(p[0])
    if t < 3 or t > 25: continue
    typ = p[3]
    direction = '→' if typ == '8' else '←' if typ == '0' else '?'
    data.append((t, direction))
# Find first reply after disruption
reply_gap = 0
last_req_before = 0
for t, d in data:
    if d == '→': last_req_before = t
    if d == '←' and last_req_before > 0:
        gap = t - last_req_before
        if gap > reply_gap:
            reply_gap = gap
            reply_time = t
if reply_gap > 1:
    print(f'  最長 request→reply gap: {reply_gap:.1f}s')
    print(f'  第一個 reply 時間: sec {reply_time:.1f}')
else:
    print(f'  無明顯 gap（reply 來回正常）')
# Show last 5 before disruption and first 5 after
print()
print('  時間    方向')
for t, d in data[-15:]:
    print(f'  {t:.3f}s  {d}')
" 2>/dev/null
    fi
    
    echo ""
    sleep 5
}

# ===== 執行測試 =====

run_test "batman_setup" "/home/k200/scripts/batman_setup.sh" "batman_setup.sh (完整 IBSS 重建)"

run_test "mesh_rejoin" "/home/k200/scripts/mesh_rejoin.sh" "mesh_rejoin.sh (只動 bat0)"

# ===== 總結 =====
echo "=========================================="
echo "總結"
echo "=========================================="
echo ""
echo "所有檔案在: $OUTDIR/"
ls -la "$OUTDIR/" 2>/dev/null
echo ""
echo "查看 pcap:"
echo "  wireshark $OUTDIR/batman_setup_wlan0.pcap"
echo "  wireshark $OUTDIR/mesh_rejoin_wlan0.pcap"
