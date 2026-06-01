#!/bin/bash
#
# MT7612U IBSS 吞吐量測試 — drone-151 ↔ drone-152
# 測試方式: 通过 SSH 配置两端 wlan1，然后在 drone-152 執行 iperf3 client 到 drone-151
#
# 使用: sudo ./test_mt7612u_ibss.sh [command]
#   command:
#     setup       - 在兩端建立 IBSS (不測試)
#     test        - 完整測試: setup + ping + iperf + cleanup
#     ping        - 仅 ping 測試
#     iperf       - 仅 iperf 測試
#     cleanup     - 恢復 wlan1 為 managed mode
#     status      - 顯示兩端狀態
#
# 前提:
#   - 兩台 drone 已開機，SSH 可連接
#   - wlan1 (MT7612U) 實體存在且可用
#   - iperf3 已安裝 (drone-151/152 應已有)
#

set -e

DRONE1="k200@10.101.129.151"
DRONE2="k200@10.101.129.152"
IF1="wlan1"
IF2="wlan1"

# IP 配置 (IBSS 網路)
IP1="192.168.100.151/24"
IP2="192.168.100.152/24"

ESSID="mt7612u-ibss-test"
FREQ="5180"      # ch36, 5GHz
BANDWIDTH="80"   # 20, 40, 80 (MHz)

# iperf 參數
IPERF_DURATION=15
IPERF_PORT=5201

LOG_FILE="/tmp/mt7612u_ibss_$(date +%Y%m%d_%H%M%S).log"
RESULT_FILE="/tmp/mt7612u_ibss_result_$(date +%Y%m%d_%H%M%S).csv"

log() {
    echo -e "\033[0;32m[$(date +%H:%M:%S)] $1\033[0m" | tee -a "$LOG_FILE"
}

error() {
    echo -e "\033[0;31m[$(date +%H:%M:%S)] ERROR: $1\033[0m" | tee -a "$LOG_FILE" >&2
}

# 檢查 root (本機腳本執行不需要，但 SSH 到 drone 會用 sudo)
check_local_root() {
    if [ "$EUID" -ne 0 ]; then
        error "此腳本需要 local root 權限 (sudo) 以操作 ${IF1} 等界面"
        exit 1
    fi
}

# --- Drone 操作輔助函數 ---
drun() {
    local drone=$1
    shift
    ssh "$drone" "sudo $*" 2>&1 | tee -a "$LOG_FILE"
}

drun_nosudo() {
    local drone=$1
    shift
    ssh "$drone" "$*" 2>&1 | tee -a "$LOG_FILE"
}

# 1. 在兩端建立 IBSS
ibss_setup() {
    log "========== IBSS Setup =========="
    log "Drone-151 ($IF1) ↔ Drone-152 ($IF2)"
    log "ESSID=$ESSID, Freq=$FREQ, BW=${BANDWIDTH}MHz"

    # === Drone-151 ===
    log "設定 drone-151 wlan1..."
    drun "$DRONE1" "ip link set $IF1 down" || true
    drun "$DRONE1" "iw dev $IF1 set type ibss" || true
    drun "$DRONE1" "ip link set $IF1 up"

    local join1="iw dev $IF1 ibss join $ESSID $FREQ"
    case "$BANDWIDTH" in
        20)  join1="$join1" ;;
        40)  join1="$join1 HT40+" ;;
        80)  join1="$join1 80MHz" ;;
        *) error "不支援的頻寬: $BANDWIDTH"; exit 1 ;;
    esac
    join1="$join1 fixed-freq"
    drun "$DRONE1" "$join1"

    sleep 2
    drun "$DRONE1" "ip addr flush dev $IF1" || true
    drun "$DRONE1" "ip addr add $IP1 dev $IF1"
    drun_nosudo "$DRONE1" "iw dev $IF1 station dump | head -12"

    # === Drone-152 ===
    log "設定 drone-152 wlan1..."
    drun "$DRONE2" "ip link set $IF2 down" || true
    drun "$DRONE2" "iw dev $IF2 set type ibss" || true
    drun "$DRONE2" "ip link set $IF2 up"

    local join2="iw dev $IF2 ibss join $ESSID $FREQ"
    case "$BANDWIDTH" in
        20)  join2="$join2" ;;
        40)  join2="$join2 HT40+" ;;
        80)  join2="$join2 80MHz" ;;
    esac
    join2="$join2 fixed-freq"
    drun "$DRONE2" "$join2"

    sleep 2
    drun "$DRONE2" "ip addr flush dev $IF2" || true
    drun "$DRONE2" "ip addr add $IP2 dev $IF2"
    drun_nosudo "$DRONE2" "iw dev $IF2 station dump | head -12"

    log "IBSS 建立完成"
}

# 2. 檢查 peer link
check_peers() {
    log "檢查 peer link 狀態..."

    log "--- Drone-151 station dump ---"
    drun_nosudo "$DRONE1" "iw dev $IF1 station dump" | grep -E "Station|mesh plink|tx bitrate|rx bitrate" | tee -a "$LOG_FILE"

    log "--- Drone-152 station dump ---"
    drun_nosudo "$DRONE2" "iw dev $IF2 station dump" | grep -E "Station|mesh plink|tx bitrate|rx bitrate" | tee -a "$LOG_FILE"
}

# 3. Ping 測試 (從 152 ping 151)
do_ping() {
    log "========== Ping 測試 =========="
    log "drone-152 → drone-151 (via IBSS)"

    # 手动添加 ARP (避免 ARP resolution 失敗)
    local mac1=$(drun_nosudo "$DRONE1" "ip link show $IF1 | grep -oP 'link/ether\\s+\\K[0-9a-f:]+'")
    log "drone-151 wlan1 MAC: $mac1"

    drun "$DRONE2" "ip neigh replace ${IP1%/*} lladdr $mac1 dev $IF2 nud permanent" || true

    log "執行 ping..."
    drun "$DRONE2" "ping -c 5 -I $IF2 ${IP1%/*} -W 2"
}

# 4. iperf3 測試 (drone-152 client → drone-151 server)
do_iperf() {
    log "========== iperf3 吞吐量測試 =========="

    # Server: drone-151
    log "drone-151 啟動 iperf3 server..."
    drun "$DRONE1" "nohup iperf3 -s -B ${IP1%/*} -p $IPERF_PORT > /tmp/iperf3_svr.log 2>&1 & echo \$! > /tmp/iperf3.pid" >/dev/null
    sleep 2

    # Client: drone-152
    log "drone-152 執行 iperf3 client..."
    local result

    # TCP
    log "TCP (${IPERF_DURATION}s)..."
    result=$(drun "$DRONE2" "iperf3 -c ${IP1%/*} -t $IPERF_DURATION -P 1 -B ${IP2%/*} -p $IPERF_PORT" 2>&1 | \
        sed 's/^\[[^]]*\] *//' | awk '/sender/ {br=$5} END{print br}')
    log "TCP: ${result:-err} Mbps"

    # UDP
    log "UDP (${IPERF_DURATION}s, max)..."
    local udp_line=$(drun "$DRONE2" "iperf3 -c ${IP1%/*} -u -b 1000M -l 1472 -t $IPERF_DURATION -P 1 -B ${IP2%/*} -p $IPERF_PORT" 2>&1 | \
        sed 's/^\[[^]]*\] *//' | awk '/sender/ {print; exit}')
    local udp_bw=$(echo "$udp_line" | awk '{print $5}')
    local udp_loss=$(echo "$udp_line" | awk '{print $7}' | tr -d '%')
    [ -z "$udp_loss" ] && udp_loss=0
    log "UDP: ${udp_bw:-err} Mbps, loss=${udp_loss}%"

    # 記錄到 CSV
    echo "Bandwidth,TestType,TCP_Mbps,UDP_Mbps,UDP_Loss_pct,Date" >> "$RESULT_FILE"
    echo "${BANDWIDTH}MHz,IBSS_direct,${result:-0},${udp_bw:-0},${udp_loss},$(date +%F)" >> "$RESULT_FILE"

    # 停止 server
    drun "$DRONE1" "pkill -F /tmp/iperf3.pid 2>/dev/null; rm -f /tmp/iperf3.pid" >/dev/null || true
}

# 5. 清理 (恢復 managed mode)
ibss_cleanup() {
    log "========== 清理 =========="
    log "恢復 wlan1 為 managed mode..."

    drun "$DRONE1" "ip link set $IF1 down; iw dev $IF1 set type managed; ip link set $IF1 up" 2>/dev/null || true
    drun "$DRONE2" "ip link set $IF2 down; iw dev $IF2 set type managed; ip link set $IF2 up" 2>/dev/null || true

    log "清理完成"
}

# 狀態檢查
show_status() {
    echo "=== Drone-151 wlan1 ==="
    drun_nosudo "$DRONE1" "iw dev $IF1 link 2>/dev/null | head -5 || echo 'no link'"
    drun_nosudo "$DRONE1" "ip addr show $IF1 2>/dev/null | grep inet || echo 'no IP'"

    echo ""
    echo "=== Drone-152 wlan1 ==="
    drun_nosudo "$DRONE2" "iw dev $IF2 link 2>/dev/null | head -5 || echo 'no link'"
    drun_nosudo "$DRONE2" "ip addr show $IF2 2>/dev/null | grep inet || echo 'no IP'"
}

# 主程式
main() {
    local cmd=${1:-status}

    case "$cmd" in
        setup)
            check_local_root
            ibss_setup
            ;;
        test)
            check_local_root
            ibss_setup
            sleep 3
            check_peers
            do_ping
            do_iperf
            ibss_cleanup
            log "測試完成，結果: $RESULT_FILE"
            ;;
        ping)
            check_local_root
            ibss_setup
            do_ping
            ibss_cleanup
            ;;
        iperf)
            check_local_root
            ibss_setup
            do_iperf
            ibss_cleanup
            ;;
        cleanup)
            ibss_cleanup
            ;;
        status)
            show_status
            ;;
        *)
            echo "MT7612U IBSS 測試 (drone-151 ↔ drone-152)"
            echo ""
            echo "用法: sudo $0 {setup|test|ping|iperf|cleanup|status}"
            echo ""
            echo "說明:"
            echo "  setup   - 在兩端建立 IBSS，不離開 (可手動測試)"
            echo "  test    - 完整流程: setup → ping → iperf → cleanup"
            echo "  ping    - 仅 ping 測試 (自動 setup/cleanup)"
            echo "  iperf   - 仅吞吐量測試 (自動 setup/cleanup)"
            echo "  cleanup - 恢復 wlan1 為 managed mode"
            echo "  status  - 顯示當前連線狀態"
            echo ""
            echo "測試參數:"
            echo "  頻寬:    ${BANDWIDTH}MHz (20/40/80)"
            echo "  頻率:    ${FREQ} MHz (ch36)"
            echo "  ESSID:   $ESSID"
            echo "  IP:      $IP1 ↔ $IP2"
            exit 1
            ;;
    esac
}

main "$@"
