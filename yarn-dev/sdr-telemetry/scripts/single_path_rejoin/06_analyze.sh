#!/usr/bin/env bash
# 06_analyze.sh - 分析 pcap + 產生報告
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/config.sh"

REPORT="$OUTDIR/report.txt"

echo "=== 分析結果 ===" > "$REPORT"
echo "" >> "$REPORT"

analyze_method() {
    local method_name="$1"
    local method_label="$2"
    
    echo "===== $method_label =====" >> "$REPORT"
    echo "" >> "$REPORT"
    
    # 收集所有 runs
    local recs=()
    for pcap_file in "$OUTDIR"/${method_name}_*_wlan0.pcap; do
        [ -f "$pcap_file" ] || continue
        local base=$(basename "$pcap_file" _wlan0.pcap)
        local run_num=$(echo "$base" | sed "s/${method_name}_//")
        local ping_log="$OUTDIR/${base}_ping.log"
        local wlan_pcap="$OUTDIR/${base}_wlan0.pcap"
        local bat_pcap="$OUTDIR/${base}_bat0.pcap"
        
        echo "--- Run $run_num ---" >> "$REPORT"
        
        # Recovery from ping log
        if [ -f "$ping_log" ]; then
            local total_pings=$(grep -c 'bytes from' "$ping_log" 2>/dev/null || echo 0)
            local no_answer=$(grep -c 'no answer' "$ping_log" 2>/dev/null || echo 0)
            echo "  Pings: $total_pings success, $no_answer timeout" >> "$REPORT"
        fi
        
        # OGM from wlan0 pcap
        if [ -s "$wlan_pcap" ]; then
            local ogm_info=$(tshark -r "$wlan_pcap" -T fields -e frame.time_relative -e eth.src -E separator=, -Y "batadv" 2>/dev/null | python3 -c "
import sys
from collections import defaultdict
MACS = {'e4:5f:01:f4:a2:40':'d11','2c:cf:67:de:47:e4':'d15','2c:cf:67:de:45:74':'d16','2c:cf:67:ec:9b:5c':'unk','00:c0:ca:b9:6b:ed':'d15'}
ogm = defaultdict(lambda: defaultdict(int))
for line in sys.stdin:
    p = line.strip().split(',')
    if len(p)<2: continue
    ogm[int(float(p[0]))][MACS.get(p[1].strip(),p[1].strip())] += 1
had_d11 = False; stop_s = None; start_s = None
for sec in sorted(ogm.keys()):
    d11 = ogm[sec].get('d11', 0)
    if d11 > 0: had_d11 = True
    if had_d11 and d11 == 0 and stop_s is None: stop_s = sec
    if stop_s and d11 > 0 and start_s is None: start_s = sec
if stop_s and start_s:
    print(f'OGM disruption: sec {stop_s} → {start_s} ({start_s-stop_s}s)')
else:
    print('OGM: no disruption detected')
" 2>/dev/null)
            echo "  $ogm_info" >> "$REPORT"
        fi
        
        # ICMP from bat0 pcap
        if [ -s "$bat_pcap" ]; then
            local icmp_info=$(tshark -r "$bat_pcap" -T fields -e frame.time_relative -e ip.src -e ip.dst -e icmp.type -E separator=, -Y "icmp" 2>/dev/null | python3 -c "
import sys
data = []
for line in sys.stdin:
    p = line.strip().split(',')
    if len(p)<4: continue
    t = float(p[0])
    typ = p[3]
    direction = 'req' if typ == '8' else 'rep' if typ == '0' else '?'
    data.append((t, direction))
# Find longest req→rep gap
last_req = 0; max_gap = 0; gap_rep_time = 0
for t, d in data:
    if d == 'req': last_req = t
    elif d == 'rep' and last_req > 0:
        gap = t - last_req
        if gap > max_gap: max_gap = gap; gap_rep_time = t
if max_gap > 0.5:
    print(f'ICMP gap: {max_gap:.1f}s, first reply at sec {gap_rep_time:.1f}')
else:
    print('ICMP: no significant gap')
" 2>/dev/null)
            echo "  $icmp_info" >> "$REPORT"
        fi
        
        echo "" >> "$REPORT"
    done
}

# 分析兩種方法
analyze_method "batman_setup" "方法 A: batman_setup.sh"
analyze_method "mesh_rejoin" "方法 B: mesh_rejoin.sh"

# 輸出報告
cat "$REPORT"

echo ""
echo "報告已存到: $REPORT"
echo "Pcap 檔案: $OUTDIR/"
ls -la "$OUTDIR"/*.pcap 2>/dev/null || echo "(無 pcap)"
