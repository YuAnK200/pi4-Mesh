#!/bin/bash
#
# MT7916 Mesh 多頻寬吞吐量測試 — 協調器
# 從本地機器執行，自動 SSH 到 drone-15/16 進行同步測試
#
# 測試設計:
#   For each bandwidth (20, 40, 80):
#     1. 兩端同時切換 mesh 至目標頻寬
#     2. 等待 peer link ESTAB
#     3. drone-15 啟動 iperf3 server
#     4. drone-16 執行 client 測試 (TCP + UDP)
#     5. 收集結果到 CSV
#
# 使用: ./run_mt7916_tests.sh [options]
#
# 選項:
#   --only 20|40|80     僅測試指定頻寬 (預設全測)
#   --mode mesh|bat     仅測試單一介面 (預設兩者都測)
#   --skip-tcp          跳過 TCP 測試
#   --skip-udp         跳過 UDP 測試
#   --duration SEC      iperf3 測試秒數 (預設 15)
#
# 輸出: results/mt7916_YYYYMMDD_HHMMSS.csv
#

set -e

# 設定
DRONE15="k200@10.101.129.15"
DRONE16="k200@10.101.129.16"
SCRIPT_NAME="test_mt7916_bandwidth.sh"
LOCAL_SCRIPT="/home/k200/workspace/yarn/docs/${SCRIPT_NAME}"
REMOTE_DIR="/home/k200"

# 測試參數
BANDWIDTHS=(20 40 80)   # 160 已知不支援，跳過
MODES=("mesh" "bat")    # mesh0 (直接) vs bat0 (經由 batman-adv)
DURATION=15
SKIP_TCP=0
SKIP_UDP=0
TEST_ONLY=""

# 解析參數
while [[ $# -gt 0 ]]; do
    case $1 in
        --only) BANDWIDTHS=("$2"); shift 2 ;;
        --mode) MODES=("$2"); shift 2 ;;
        --skip-tcp) SKIP_TCP=1; shift ;;
        --skip-udp) SKIP_UDP=1; shift ;;
        --duration) DURATION="$2"; shift 2 ;;
        *) echo "未知參數: $1"; exit 1 ;;
    esac
done

# 顏色
GREEN='\033[0;32m'; YELLOW='\033[1;33m'; RED='\033[0;31m'; NC='\033[0m'
log() { echo -e "${GREEN}[$(date +%H:%M:%S)] $1${NC}"; }
warn() { echo -e "${YELLOW}[$(date +%H:%M:%S)] WARN: $1${NC}"; }
error() { echo -e "${RED}[$(date +%H:%M:%S)] ERROR: $1${NC}" >&2; }

# 檢查本地檔案
if [ ! -f "$LOCAL_SCRIPT" ]; then
    error "找不到測試腳本: $LOCAL_SCRIPT"
    exit 1
fi

# 同步腳本到兩台 drone
log "同步測試腳本到 drone-15/16..."
scp -q "$LOCAL_SCRIPT" "${DRONE15}:${REMOTE_DIR}/" >/dev/null
scp -q "$LOCAL_SCRIPT" "${DRONE16}:${REMOTE_DIR}/" >/dev/null

# 確保權限
ssh "${DRONE15}" "chmod +x ${REMOTE_DIR}/${SCRIPT_NAME}" >/dev/null
ssh "${DRONE16}" "chmod +x ${REMOTE_DIR}/${SCRIPT_NAME}" >/dev/null

# 檢查mesh初始狀態
log "檢查初始 mesh 狀態..."
ssh "${DRONE15}" "sudo ${REMOTE_DIR}/${SCRIPT_NAME} status" 2>&1 | head -20

# 結果目錄
RESULT_DIR="results"
mkdir -p "$RESULT_DIR"
CSV_FILE="${RESULT_DIR}/mt7916_$(date +%Y%m%d_%H%M%S).csv"
echo "Bandwidth,Interface,TCP_Mbps,UDP_Mbps,UDP_Loss_pct,Date,Duration_sec" > "$CSV_FILE"

log "結果將儲存至: $CSV_FILE"
echo ""

# --- 輔助函數 ---

# 在兩端設定頻寬
set_bw_both() {
    local bw=$1
    log "兩端同步切換至 ${bw}MHz..."
    ssh "${DRONE15}" "sudo ${REMOTE_DIR}/${SCRIPT_NAME} set-bw ${bw}" >/dev/null 2>&1 &
    ssh "${DRONE16}" "sudo ${REMOTE_DIR}/${SCRIPT_NAME} set-bw ${bw}" >/dev/null 2>&1 &
    wait
    sleep 2  # 給點時間讓 link 穩定
}

# 等待 peer link ESTAB (最多 30 秒)
wait_for_estab() {
    local drone=$1
    local max_tries=15
    local tried=0

    while [ $tried -lt $max_tries ]; do
        local plink=$(ssh "$drone" "sudo ${REMOTE_DIR}/${SCRIPT_NAME} status 2>/dev/null" 2>/dev/null | grep "mesh plink:" | awk '{print $3}' | head -1)
        if [ "$plink" = "ESTAB" ]; then
            log "[$drone] peer link ESTAB ✓"
            return 0
        fi
        tried=$((tried+1))
        sleep 1
    done

    warn "[$drone] peer link未 estab (當前: $plink)，繼續..."
    return 1
}

# 執行單一測試
run_test() {
    local bw=$1
    local iface=$2

    log "=========================================="
    log "開始: ${bw}MHz via ${iface}"
    log "=========================================="

    # 1. 同步切換頻寬
    set_bw_both "$bw"

    # 2. 等待 peer link 建立
    wait_for_estab "${DRONE15}"
    wait_for_estab "${DRONE16}"

    # 3. 啟動 iperf3 server (drone-15, background)
    log "啟動 iperf3 server on drone-15..."
    ssh "${DRONE15}" "nohup sudo ${REMOTE_DIR}/${SCRIPT_NAME} server > /tmp/iperf3_server.log 2>&1 & echo \$! > /tmp/iperf3_server.pid" >/dev/null
    sleep 1

    # 4. 執行 client 測試 (drone-16)
    log "執行 client 測試 on drone-16..."
    local mode_flag=""
    if [ "$iface" = "mesh" ]; then
        mode_flag="client-direct"
    else
        mode_flag="client-bat"
    fi

    # 注意: client 測試腳本內會自動執行 TCP + UDP 兩項並記錄 CSV
    # 但我們要自己抓輸出，因為 CSV 寫在本地，所以改用手動 iperf3 指令

    local result_line=""

    # 4. 執行 client 測試 (drone-16)
    log "執行 client 測試 on drone-16..."

    # TCP
    local tcp_bw=""
    if [ $SKIP_TCP -eq 0 ]; then
        log "  TCP (${DURATION}s)..."
        local tcp_out=$(ssh "${DRONE16}" "iperf3 -c ${PARTNER_IP} -t ${DURATION} -P 1 -B ${LOCAL_IP}" 2>&1)
        # Parse: remove leading "[...]", then get last 'sender' line's 5th field (bitrate)
        tcp_bw=$(echo "$tcp_out" | sed 's/^\[[^]]*\] *//' | awk '/sender/ {br=$5} END{print br}' | tr -d 'Mbits/sec')
        log "    TCP: ${tcp_bw} Mbps"
    else
        tcp_bw=0
    fi

    # UDP
    local udp_bw=""
    local udp_loss=""
    if [ $SKIP_UDP -eq 0 ]; then
        log "  UDP (${DURATION}s)..."
        local udp_out=$(ssh "${DRONE16}" "iperf3 -c ${PARTNER_IP} -u -b 1000M -l 1472 -t ${DURATION} -P 1 -B ${LOCAL_IP}" 2>&1)
        # Extract sender line
        local udp_line=$(echo "$udp_out" | sed 's/^\[[^]]*\] *//' | awk '/sender/ {print; exit}')
        udp_bw=$(echo "$udp_line" | awk '{print $5}' | tr -d 'Mbits/sec')
        udp_loss=$(echo "$udp_line" | awk '{print $7}' | tr -d '%')
        [ -z "$udp_loss" ] && udp_loss=0
        log "    UDP: ${udp_bw} Mbps, loss=${udp_loss}%"
    else
        udp_bw=0; udp_loss=0
    fi

    # 記錄
    echo "${bw}MHz,${iface},${tcp_bw},${udp_bw},${udp_loss},$(date +%Y-%m-%d),${DURATION}" >> "$CSV_FILE"

    # 5. 關閉 server
    ssh "${DRONE15}" "pkill -f 'iperf3 -s' >/dev/null 2>&1 || true"

    log "完成: ${bw}MHz via ${iface}"
    log "=========================================="
    echo ""
}

# --- 主程式 ---
log "MT7916 多頻寬測試開始"
log "頻寬: ${BANDWIDTHS[*]}"
log "模式: ${MODES[*]}"
log "-drone-15: ${DRONE15}"
log "-drone-16: ${DRONE16}"
echo ""

# 初始狀態
log "初始 mesh 狀態:"
ssh "${DRONE15}" "sudo ${REMOTE_DIR}/${SCRIPT_NAME} status" 2>/dev/null | head -15 || true
echo ""

# 逐頻寬測試
for bw in "${BANDWIDTHS[@]}"; do
    for mode in "${MODES[@]}"; do
        # 160MHz 跳過 (已知不支援)
        if [ "$bw" -eq 160 ]; then
            warn "160MHz 不支援，跳過"
            continue
        fi

        run_test "$bw" "$mode"
    done
done

# 恢復 80MHz
log "恢復 mesh 至 80MHz..."
set_bw_both 80

log "✅ 所有測試完成！"
log "結果檔案: $CSV_FILE"
echo ""
echo "=== 總結表 ==="
column -t -s, "$CSV_FILE" | cat

# 複製結果回本地
scp -q "${DRONE15}:${REMOTE_DIR}/$(basename $CSV_FILE)" "${RESULT_DIR}/" 2>/dev/null || true
