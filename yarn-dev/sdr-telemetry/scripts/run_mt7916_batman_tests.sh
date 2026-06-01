#!/bin/bash
#
# MT7916 Mesh + batman 多頻寬測試
# 協調器: 在 management 機器執行，SSH 到 drone-15/16
#
set -e

DRONE15="k200@10.101.129.15"
DRONE16="k200@10.101.129.16"
REMOTE_SCRIPT="/home/k200/test_mt7916_bandwidth.sh"
DURATION=15
RESULTS_DIR="results"
mkdir -p "$RESULTS_DIR"
CSV_FILE="${RESULTS_DIR}/mt7916_batman_bandwidth_$(date +%Y%m%d_%H%M%S).csv"

echo "Bandwidth,TCP_Mbps,UDP_Mbps,UDP_Loss_pct,Notes" > "$CSV_FILE"

# 頻寬序列
BWS=(20 40 80)

for bw in "${BWS[@]}"; do
    echo ""
    echo "============================================="
    echo "測試中: ${bw}MHz"
    echo "============================================="

    # 1. 同步切換頻寬 (兩台同時)
    echo "  切換 mesh 頻寬至 ${bw}MHz..."
    ssh "${DRONE15}" "sudo ${REMOTE_SCRIPT} set-bw ${bw}" >/dev/null &
    ssh "${DRONE16}" "sudo ${REMOTE_SCRIPT} set-bw ${bw}" >/dev/null &
    wait
    sleep 2

    # 2. 等待 ESTAB
    echo "  等待 peer link ESTAB..."
    ESTAB=0
    for i in $(seq 1 15); do
        pl15=$(ssh "${DRONE15}" "sudo ${REMOTE_SCRIPT} status 2>/dev/null" | grep "mesh plink:" | awk '{print $3}' | head -1)
        pl16=$(ssh "${DRONE16}" "sudo ${REMOTE_SCRIPT} status 2>/dev/null" | grep "mesh plink:" | awk '{print $3}' | head -1)
        if [ "$pl15" = "ESTAB" ] && [ "$pl16" = "ESTAB" ]; then
            echo "  ✓ Peer link ESTAB ( drone-15: $pl15, drone-16: $pl16 )"
            ESTAB=1
            break
        fi
        echo -n "."
        sleep 1
    done
    if [ $ESTAB -ne 1 ]; then
        echo "  ⚠ Peer link 未完全 ESTAB，繼續測試可能不準"
    fi

    # 確認当前频宽
    width15=$(ssh "${DRONE15}" "/usr/sbin/iw dev mesh0 info 2>/dev/null" | sed -n 's/.*width:[[:space:]]*\([0-9]*\)[[:space:]]*MHz.*/\1/p' | head -1)
    echo "  drone-15 mesh width: ${width15}MHz"

    # 3. 啟動 iperf3 server on drone-15
    echo "  啟動 iperf3 server on drone-15..."
    ssh "${DRONE15}" "iperf3 -s -B 10.0.0.15 > /tmp/iperf_svr.log 2>&1 & echo \$! > /tmp/iperf3.pid" >/dev/null
    sleep 2

    # 4. TCP 測試
    echo "  TCP 測試 (${DURATION}s)..."
    tcp_out=$(ssh "${DRONE16}" "iperf3 -c 10.0.0.15 -t ${DURATION} -P 1 -B 10.0.0.16 2>&1")
    # 解析
    tcp_bw=$(echo "$tcp_out" | sed 's/^\[[^]]*\] *//' | awk '/sender/ {print $5}' | tail -1)
    if [ -z "$tcp_bw" ]; then
        echo "    TCP: 解析失敗"
        tcp_bw=0
    else
        echo "    TCP: ${tcp_bw} Mbps"
    fi

    # 5. UDP 測試
    echo "  UDP 測試 (${DURATION}s)..."
    udp_out=$(ssh "${DRONE16}" "iperf3 -c 10.0.0.15 -u -b 1000M -l 1472 -t ${DURATION} -P 1 -B 10.0.0.16 2>&1")
    # 取得 sender line
    udp_line=$(echo "$udp_out" | sed 's/^\[[^]]*\] *//' | awk '/sender/ {print; exit}')
    udp_bw=$(echo "$udp_line" | awk '{print $5}')
    udp_loss=$(echo "$udp_line" | awk '{print $7}' | tr -d '%')
    [ -z "$udp_loss" ] && udp_loss=0
    echo "    UDP: ${udp_bw:-N/A} Mbps, loss=${udp_loss}%"

    # 6. 停止 server
    ssh "${DRONE15}" "pkill -F /tmp/iperf3.pid 2>/dev/null || true" >/dev/null
    rm -f /tmp/iperf3.pid 2>/dev/null || true

    # 7. 記錄
    notes=""
    if [ "$width15" != "$bw" ]; then
        notes="mesh width mismatch (expected ${bw}, got ${width15})"
    fi
    echo "${bw}MHz,bat0,${tcp_bw},${udp_bw},${udp_loss},"$notes"" >> "$CSV_FILE"
done

# 恢復 80MHz
echo ""
echo "恢復 mesh 至 80MHz..."
ssh "${DRONE15}" "sudo ${REMOTE_SCRIPT} restore" >/dev/null
ssh "${DRONE16}" "sudo ${REMOTE_SCRIPT} restore" >/dev/null

echo ""
echo "✅ 測試完成"
echo "結果檔: $CSV_FILE"
echo ""
echo "=== 總結 ==="
column -t -s, "$CSV_FILE" | cat
