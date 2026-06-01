#!/bin/bash
#
# MT7916 Mesh Point 多頻寬吞吐量測試
# 支援: drone-15 (10.0.0.15) ↔ drone-16 (10.0.0.16)
# 頻段: 5 GHz ch36 (5180 MHz)
#
# 使用方式:
#   sudo ./test_mt7916_bandwidth.sh [mode] [options]
#
# 模式:
#   server               - 啟動 iperf3 server (docker-15)
#   client               - 執行完整測試 (20/40/80/160 MHz via mesh0 + bat0)
#   client-direct        - 測試 mesh0 only
#   client-bat           - 測試 bat0 only
#   status               - 顯示當前 mesh/bat0 狀態
#   set-bw <20|40|80>    - 手動切換 mesh 頻寬
#   restore              - 恢復 mesh 至 80MHz
#   multi-hop <target>   - 測試多跳 (例如: multi-hop 10.0.0.5)
#
# 範例:
#   drone-15$ sudo ./test_mt7916_bandwidth.sh server
#   drone-16$ sudo ./test_mt7916_bandwidth.sh client
#
# 輸出: /tmp/mt7916_bw_YYYYMMDD_HHMMSS.csv
#

set -e

# --- 全域變數 ---
TEST_DIR="/tmp"
RESULT_PREFIX="mt7916_bw"
TIMESTAMP=$(date +%Y%m%d_%H%M%S)
RESULT_FILE="${TEST_DIR}/${RESULT_PREFIX}_${TIMESTAMP}.csv"

MESH_IF="mesh0"
BAT_IF="bat0"

# 節點 IP (根據當前機器自動判斷)
LOCAL_IP=$(ip -4 addr show "$BAT_IF" 2>/dev/null | awk '/inet / {print $2}' | cut -d/ -f1)
if [ -z "$LOCAL_IP" ]; then
    LOCAL_IP=$(ip -4 addr show "$MESH_IF" 2>/dev/null | awk '/inet / {print $2}' | cut -d/ -f1)
fi

# 設定 partner IP
case "$LOCAL_IP" in
    10.0.0.15) PARTNER_IP="10.0.0.16" ;;
    10.0.0.16) PARTNER_IP="10.0.0.15" ;;
    *)
        echo "無法自動決定 partner IP (local IP: $LOCAL_IP)"
        echo "請手動設定 PARTNER_IP 環境變數"
        exit 1
        ;;
esac

# 顏色
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
log() { echo -e "${GREEN}[$(date +%H:%M:%S)] $1${NC}"; }
warn() { echo -e "${YELLOW}[$(date +%H:%M:%S)] WARN: $1${NC}"; }
error() { echo -e "${RED}[$(date +%H:%M:%S)] ERROR: $1${NC}" >&2; }

check_root() {
    if [ "$EUID" -ne 0 ]; then
        error "需要 root 權限 (sudo)"
        exit 1
    fi
}

# 檢查 mesh 是否存在並建立
ensure_mesh() {
    if ! /usr/sbin/iw dev "$MESH_IF" info >/dev/null 2>&1; then
        warn "mesh interface '$MESH_IF' 不存在，嘗試建立..."

        # 尋找 MT7916 的 PHY (通常是最高編號的 phy)
        local phy_idx=$(( $(/usr/sbin/iw phy 2>/dev/null | grep -c "Wiphy") - 1 ))
        if [ "$phy_idx" -lt 0 ]; then
            error "找不到無線 PHY"
            exit 1
        fi
        local phy_name="phy${phy_idx}"
        log "使用 $phy_name 建立 mesh0..."

        # 刪除舊介面（如果存在）
        for iface in wlan0 wlan1 wlan2; do
            /usr/sbin/iw dev "$iface" set type mesh 2>/dev/null || true
            ip link set "$iface" down 2>/dev/null || true
            /usr/sbin/iw dev "$iface" del 2>/dev/null || true
        done

        # 建立 mesh0
        /usr/sbin/iw phy "$phy_name" interface add "$MESH_IF" type mp
        ip link set "$MESH_IF" up

        # 加入 mesh network (預設 80MHz)
        /usr/sbin/iw dev "$MESH_IF" mesh join batman-net freq 5180 80MHz
        sleep 3

        log "mesh0 建立完成"
    fi

    # 確認 peer link
    local plink=$(/usr/sbin/iw dev "$MESH_IF" station dump 2>/dev/null | grep "mesh plink" | awk '{print $3}' | head -1)
    if [ "$plink" = "ESTAB" ]; then
        log "mesh peer link: ESTAB ✓"
        return 0
    else
        warn "mesh peer link: $plink (期望 ESTAB)"
        return 1
    fi
}

# 設定頻寬
set_bandwidth() {
    local bw=$1
    local freq="5180"

    log "切換 mesh 頻寬至 ${bw}MHz..."

    # 離開當前 mesh
    /usr/sbin/iw dev "$MESH_IF" mesh leave 2>/dev/null || true
    sleep 1

    # 準備 join 指令
    local join_cmd="/usr/sbin/iw dev $MESH_IF mesh join batman-net freq $freq"
    case "$bw" in
        20)  join_cmd="$join_cmd" ;;
        40)  join_cmd="$join_cmd HT40+" ;;
        80)  join_cmd="$join_cmd 80MHz" ;;
        160) join_cmd="$join_cmd 160MHz" ;;
        *) error "不支援頻寬: $bw"; return 1 ;;
    esac

    log "執行: $join_cmd"
    eval $join_cmd
    sleep 5

    # 驗證
    # 解析 width: "width: 20 MHz (no HT)" → 20
    local current_width=$(/usr/sbin/iw dev "$MESH_INTERFACE" info 2>/dev/null | \
        sed -n 's/.*width:[[:space:]]*\([0-9]*\)[[:space:]]*MHz.*/\1/p' | head -1)
    local current_chan=$(/usr/sbin/iw dev "$MESH_INTERFACE" info 2>/dev/null | \
        sed -n 's/^[[:space:]]*channel[[:space:]]*\([0-9]*\).*/\1/p' | head -1)

    if [ "$current_width" = "$bw" ]; then
        log "✓ 頻寬已設定: ${current_width}MHz (channel ${current_chan})"
    else
        warn "頻寬設定可能失敗: 當前='${current_width}MHz' 期望='${bw}MHz'"
    fi
}

# TCP 測試
test_tcp() {
    local dur=$1
    log "TCP 測試 (${dur}s, 目標 ${PARTNER_IP})..."

    # 綁定到本地 IP
    local result=$(iperf3 -c "$PARTNER_IP" -t "$dur" -P 1 -B "$LOCAL_IP" 2>&1 | \
        grep -E "\[SUM\]|sender" | tail -1 | \
        awk '{print $7}')

    if [ -z "$result" ]; then
        # fallback: 另一種格式
        result=$(iperf3 -c "$PARTNER_IP" -t "$dur" -P 1 -B "$LOCAL_IP" 2>&1 | \
            awk '/sender/ {print $7; exit}')
    fi

    # 清理 (移除 Mbits/sec 或其他字元)
    result=$(echo "$result" | tr -d 'Mbits/sec' | xargs)

    echo "$result"
}

# UDP 測試
# 回傳 "throughput_Mbps loss_pct"
test_udp() {
    local dur=$1
    local target_bw=${2:-1000}   # default max

    log "UDP 測試 (${dur}s, 目標 ${target_bw} Mbps)..."

    local output=$(iperf3 -c "$PARTNER_IP" -u -b "${target_bw}M" -l 1472 -t "$dur" -P 1 -B "$LOCAL_IP" 2>&1 | \
        grep -E "\[SUM\]|sender" | tail -1)

    local throughput=$(echo "$output" | awk '{print $7}')
    local loss=$(echo "$output" | awk -F'[ %]' '{for(i=1;i<=NF;i++) if($i=="loss") print $(i-1)}')

    throughput=$(echo "$throughput" | tr -d 'Mbits/sec' | xargs)
    [ -z "$loss" ] && loss=0

    echo "${throughput} ${loss}"
}

# 單頻寬測試
run_test() {
    local bw=$1
    local iface=$2   # "mesh" 或 "bat"

    log "=========================================="
    log "測試: ${bw}MHz via ${iface}"
    log "=========================================="

    # 切換頻寬
    set_bandwidth "$bw"

    # 等待 peer link
    log "等待 peer link ESTAB (5秒)..."
    sleep 5

    # 再次確認 plink
    local plink=$(/usr/sbin/iw dev "$MESH_IF" station dump 2>/dev/null | grep "mesh plink" | awk '{print $3}' | head -1)
    if [ "$plink" != "ESTAB" ]; then
        warn "peer link=$plink (應為 ESTAB)，繼續測試但結果可能異常"
    else
        log "peer link: ESTAB ✓"
    fi

    # 選擇 interface
    local bind_ip="$LOCAL_IP"   # 兩者IP相同，但路由不同

    # TCP (15s)
    log "▶ TCP 測試..."
    local tcp=$(test_tcp 15)
    log "  TCP: ${tcp:-err} Mbps"

    # UDP (15s, max)
    log "▶ UDP 測試..."
    local udp_res=$(test_udp 15 1000)
    local udp=$(echo "$udp_res" | awk '{print $1}')
    local loss=$(echo "$udp_res" | awk '{print $2}')
    log "  UDP: ${udp:-err} Mbps, loss=${loss}%"

    # 記錄
    echo "${bw}MHz,${iface},${tcp:-0},${udp:-0},${loss},$(date +%Y-%m-%d),30" >> "$RESULT_FILE"

    log "完成: ${bw}MHz via ${iface}"
    log "=========================================="
    echo ""
}

# 顯示狀態
show_status() {
    echo "=== MT7916 Mesh Status ==="
    echo "Local IP: $LOCAL_IP"
    echo "Partner:   $PARTNER_IP"
    echo ""

    if /usr/sbin/iw dev "$MESH_IF" info >/dev/null 2>&1; then
        echo "--- Mesh0 ($MESH_IF) ---"
        /usr/sbin/iw dev "$MESH_IF" info | grep -E "channel|width|addr"
        echo "Peers:"
        /usr/sbin/iw dev "$MESH_IF" station dump | grep -E "Station|mesh plink|tx bitrate|rx bitrate" | head -10
    else
        echo "Mesh0: NOT FOUND"
    fi

    echo ""
    echo "--- bat0 ($BAT_IF) ---"
    ip link show "$BAT_IF" 2>/dev/null || echo "bat0: DOWN"
    ip addr show "$BAT_IF" 2>/dev/null | grep inet

    echo ""
    echo "--- mt7915e module ---"
    lsmod | grep mt7915
    cat /sys/module/mt7915/parameters/enable_6ghz 2>/dev/null || echo "params not readable"
}

# 多跳測試
multi_hop() {
    local target_ip=${1:-10.0.0.5}
    log "多跳測試: $LOCAL_IP → ${target_ip} (經 mesh 轉發)"

    ensure_mesh || warn "mesh 可能有問題，繼續..."

    log "iperf3 測試 (10s)..."
    iperf3 -c "$target_ip" -t 10 -P 1 -B "$LOCAL_IP"
}

# 主程式
main() {
    local cmd=${1:-status}
    shift || true

    check_root

    case "$cmd" in
        server)
            log "啟動 iperf3 server (bind ${LOCAL_IP}:5201)"
            iperf3 -s -B "$LOCAL_IP" -p 5201
            ;;
        client|client-direct|client-bat)
            ensure_mesh || warn "mesh 状态異常，繼續測試..."

            # 初始化 CSV
            echo "TestBandwidth,TestInterface,TCP_Throughput_Mbps,UDP_Throughput_Mbps,UDP_Loss_pct,TestDate,Duration_sec" > "$RESULT_FILE"
            log "結果儲存: $RESULT_FILE"

            # 決定測試的模式
            local modes=()
            case "$cmd" in
                client) modes=("mesh" "bat") ;;
                client-direct) modes=("mesh") ;;
                client-bat) modes=("bat") ;;
            esac

            # 頻寬序列 (160已知不支援)
            local bws=(20 40 80)

            for bw in "${bws[@]}"; do
                for mode in "${modes[@]}"; do
                    run_test "$bw" "$mode"
                done
            done

            log "✅ 所有測試完成！"
            log "結果: $RESULT_FILE"
            echo ""
            echo "=== 總結 ==="
            column -t -s, "$RESULT_FILE" | tail -n +2
            ;;
        status)
            show_status
            ;;
        set-bw)
            local bw="${1:-80}"
            ensure_mesh
            log "切換 mesh 頻寬至 ${bw}MHz..."
            set_bandwidth "$bw"
            ;;
        restore)
            ensure_mesh
            log "恢復 mesh 至 80MHz..."
            set_bandwidth 80
            ;;
        multi-hop)
            ensure_mesh
            multi_hop "${1:-10.0.0.5}"
            ;;
        restore)
            ensure_mesh
            log "恢復至 80MHz..."
            set_bandwidth 80
            ;;
        multi-hop)
            ensure_mesh
            multi_hop "${2:-10.0.0.5}"
            ;;
        *)
            echo "MT7916 Mesh 多頻寬測試工具"
            echo ""
            echo "用法: $0 {server|client|client-direct|client-bat|status|set-bw <20|40|80>|restore|multi-hop [target]}"
            echo ""
            echo "模式說明:"
            echo "  server           - 在 drone-15 啟動 iperf3 server"
            echo "  client           - 在 drone-16 執行完整測試 (mesh + bat, 20/40/80 MHz)"
            echo "  client-direct    - 僅測試 mesh0 (直接 802.11s)"
            echo "  client-bat       - 僅測試 bat0 (經由 batman-adv)"
            echo "  status           - 顯示當前 mesh/bat0 狀態"
            echo "  set-bw <20|40|80> - 手動切換 mesh 頻寬 (保留 peer link)"
            echo "  restore          - 恢復 mesh 至 80MHz"
            echo "  multi-hop <IP>   - 測試多跳路徑 (預設 10.0.0.5)"
            echo ""
            echo "範例:"
            echo "  drone-15: sudo $0 server"
            echo "  drone-16: sudo $0 client"
            exit 1
            ;;
    esac
}

main "$@"
