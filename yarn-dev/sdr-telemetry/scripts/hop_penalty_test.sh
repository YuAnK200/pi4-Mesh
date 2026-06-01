#!/usr/bin/env bash
# hop_penalty_test.sh
# 測試 hop_penalty 對 mesh rejoin recovery 的影響
#
# 用法:
#   ./hop_penalty_test.sh                    # 預設測 penalty=5,10,15,20,25,30
#   ./hop_penalty_test.sh 5 10 30            # 指定 penalty 值
#   ./hop_penalty_test.sh --runs 5           # 指定每個 penalty 跑幾次
#   ./hop_penalty_test.sh --reset            # 先重置所有節點
#
# 輸出:
#   結果印在 stdout
#   原始 ping log: /tmp/hp_test_{penalty}_{run}.log (在 drone-15 上)
#   CSV 結果: /tmp/hp_test_results.csv

set -euo pipefail

# === 設定 ===
DRONE15_MGMT="10.101.129.15"
DRONE11_MGMT="10.101.129.11"
DRONE16_MGMT="10.101.129.16"
OGM_INTERVAL=200
WAIT_BASELINE=5       # 停止前等待 ping 穩定 (秒)
WAIT_STOP=15          # 停止後等待 (秒) — 確保鄰居淘汰路由
WAIT_RECOVERY=20      # 啟動後等待恢復 (秒)
WAIT_BETWEEN=15       # 每次測試間等待 (秒) — 確保 OGM seq 過期
PING_INTERVAL=0.2     # ping 間隔 (秒)

# === 參數解析 ===
PENALTIES=(5 10 15 20 25 30)
RUNS=3
DO_RESET=false

while [[ $# -gt 0 ]]; do
    case $1 in
        --runs) RUNS="$2"; shift 2 ;;
        --reset) DO_RESET=true; shift ;;
        --help|-h)
            echo "用法: $0 [penalty值...] [--runs N] [--reset]"
            echo "例:  $0 5 10 30 --runs 5 --reset"
            exit 0
            ;;
        *)
            if [[ "$1" =~ ^[0-9]+$ ]]; then
                PENALTIES=()
                while [[ $# -gt 0 && "$1" =~ ^[0-9]+$ ]]; do
                    PENALTIES+=("$1"); shift
                done
            else
                echo "未知參數: $1"; exit 1
            fi
            ;;
    esac
done

# === 函數 ===

run_on() {
    local mgmt="$1"; shift
    ssh -o ConnectTimeout=5 -o StrictHostKeyChecking=no "$mgmt" "$@" 2>/dev/null
}

reset_mesh() {
    echo "重置 mesh..."
    for mgmt in $DRONE15_MGMT $DRONE11_MGMT $DRONE16_MGMT; do
        run_on "$mgmt" "sudo pkill -9 iperf3; pkill -9 ping; sudo pkill -9 tcpdump; sudo ip link del bat0 2>/dev/null" || true
    done
    for mgmt in $DRONE15_MGMT $DRONE11_MGMT $DRONE16_MGMT; do
        run_on "$mgmt" "sudo /home/k200/scripts/batman_setup.sh setup" | tail -1
        run_on "$mgmt" "sudo batctl it $OGM_INTERVAL" || true
    done
    echo "等待 mesh 穩定..."
    sleep 15
    echo "驗證連通..."
    if run_on "$DRONE15_MGMT" "ping -c 2 -W 2 10.0.0.16" | grep -q "2 received"; then
        echo "✅ mesh 正常"
    else
        echo "❌ mesh 異常，請檢查節點狀態"
        exit 1
    fi
}

set_penalty() {
    local penalty="$1"
    for mgmt in $DRONE15_MGMT $DRONE11_MGMT $DRONE16_MGMT; do
        run_on "$mgmt" "sudo batctl -m bat0 hop_penalty $penalty" 2>/dev/null || true
    done
}

verify_mesh() {
    if run_on "$DRONE15_MGMT" "ping -c 1 -W 2 10.0.0.16" | grep -q "1 received"; then
        return 0
    else
        return 1
    fi
}

run_single_test() {
    local penalty="$1"
    local run="$2"
    local log_file="/tmp/hp_test_${penalty}_${run}.log"
    
    # 清理舊 ping
    run_on "$DRONE15_MGMT" "pkill -9 ping" || true
    sleep 1
    
    # 啟動 ping
    run_on "$DRONE15_MGMT" "nohup ping -D -O -i $PING_INTERVAL -W 1 10.0.0.16 > $log_file 2>&1 &"
    sleep "$WAIT_BASELINE"
    
    # 確認 ping 有在運作
    local ping_count
    ping_count=$(run_on "$DRONE15_MGMT" "grep 'bytes from' $log_file | wc -l")
    if [ "$ping_count" -lt 5 ]; then
        echo "ERR"
        return
    fi
    
    # Stop drone-11
    run_on "$DRONE11_MGMT" "sudo /home/k200/scripts/batman_setup.sh stop" > /dev/null
    sleep "$WAIT_STOP"
    
    # Start drone-11 + 設定
    local t_up
    t_up=$(date +%s.%N)
    run_on "$DRONE11_MGMT" "sudo /home/k200/scripts/batman_setup.sh start && sudo batctl it $OGM_INTERVAL && sudo batctl -m bat0 hop_penalty $penalty" > /dev/null
    sleep "$WAIT_RECOVERY"
    
    # 計算 recovery：直接用 max_gap - WAIT_STOP 作為 recovery 估算
    # max_gap ≈ stop 離線時間 + recovery 時間
    local rec
    rec=$(run_on "$DRONE15_MGMT" "cat $log_file" | grep 'bytes from' | awk -F'[][]' '{print $2}' | python3 -c "
import sys
ts = [float(x.strip()) for x in sys.stdin if x.strip()]
if len(ts) < 10:
    print('MESH_DOWN')
    sys.exit()
max_gap = 0
for i in range(1, len(ts)):
    gap = ts[i] - ts[i-1]
    if gap > max_gap:
        max_gap = gap
# recovery = total_gap - stop_duration
# stop_duration ≈ WAIT_STOP (the sleep after stop command)
recovery = max_gap - $WAIT_STOP
if recovery < 0: recovery = 0
print(f'{recovery:.1f}')
" 2>/dev/null)
    
    echo "${rec:-ERR}"
}

# === 主程式 ===

echo "=========================================="
echo "hop_penalty 測試"
echo "=========================================="
echo "penalty 值: ${PENALTIES[*]}"
echo "每個跑: ${RUNS} 次"
echo "OGM interval: ${OGM_INTERVAL}ms"
echo ""

# 建立 CSV
CSV_FILE="/tmp/hp_test_results.csv"
echo "penalty,run,recovery_s,timestamp" > "$CSV_FILE"

if $DO_RESET; then
    reset_mesh
    echo ""
fi

# 檢查 mesh
if ! verify_mesh; then
    echo "❌ mesh 未連通，嘗試重置..."
    reset_mesh
fi

echo "開始測試..."
echo ""

# 表頭
printf "%-8s" "penalty"
for run in $(seq 1 "$RUNS"); do
    printf "  run%-4s" "$run"
done
printf "  %-8s\n" "avg"
printf "%-8s" "--------"
for run in $(seq 1 "$RUNS"); do
    printf "  ------"
done
printf "  --------\n"

for penalty in "${PENALTIES[@]}"; do
    set_penalty "$penalty"
    
    printf "%-8s" "$penalty"
    
    recs=()
    for run in $(seq 1 "$RUNS"); do
        rec=$(run_single_test "$penalty" "$run")
        printf "  %-6s" "$rec"
        echo "$penalty,$run,$rec,$(date -Iseconds)" >> "$CSV_FILE"
        
        if [[ "$rec" =~ ^[0-9] ]]; then
            recs+=("$rec")
        fi
        
        sleep "$WAIT_BETWEEN"
    done
    
    # 計算平均
    if [ ${#recs[@]} -gt 0 ]; then
        avg=$(python3 -c "vals = [$(IFS=,; echo "${recs[*]}")]; print(f'{sum(vals)/len(vals):.1f}')")
    else
        avg="N/A"
    fi
    printf "  %-8s\n" "$avg"
done

echo ""
echo "結果已存到: $CSV_FILE"
echo ""

# 恢復 hop_penalty=30
for mgmt in $DRONE15_MGMT $DRONE11_MGMT $DRONE16_MGMT; do
    run_on "$mgmt" "sudo batctl -m bat0 hop_penalty 30" 2>/dev/null || true
done
echo "已恢復 hop_penalty=30"
