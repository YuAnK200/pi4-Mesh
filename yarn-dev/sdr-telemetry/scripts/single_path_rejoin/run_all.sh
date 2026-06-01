#!/usr/bin/env bash
# run_all.sh - 一鍵執行全部測試
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/config.sh"

echo "=========================================="
echo "Single Path Rejoin 完整測試"
echo "=========================================="
echo "方法 A: batman_setup.sh"
echo "方法 B: mesh_rejoin.sh"
echo "每種跑 ${RUNS} 次"
echo ""

# Step 1: 建立環境
echo ">>> Step 1: 建立環境"
"$SCRIPT_DIR/01_setup_env.sh"
echo ""

# Step 2: 驗證環境
echo ">>> Step 2: 驗證環境"
"$SCRIPT_DIR/02_verify_env.sh"
echo ""

# Step 3: 測試方法 A
echo ">>> Step 3: 測試方法 A (batman_setup.sh)"
for run in $(seq 1 "$RUNS"); do
    echo "--- Method A Run $run/$RUNS ---"
    "$SCRIPT_DIR/05_run_test.sh" A "$run"
    echo ""
    sleep "$STABILIZE_WAIT"
done

# Step 4: 測試方法 B
echo ">>> Step 4: 測試方法 B (mesh_rejoin.sh)"
# 先確保 mesh 是完整的（用 batman_setup.sh 重建）
echo "重建 mesh..."
"$SCRIPT_DIR/01_setup_env.sh" > /dev/null
sleep "$STABILIZE_WAIT"

for run in $(seq 1 "$RUNS"); do
    echo "--- Method B Run $run/$RUNS ---"
    "$SCRIPT_DIR/05_run_test.sh" B "$run"
    echo ""
    sleep "$STABILIZE_WAIT"
done

# Step 5: 分析
echo ">>> Step 5: 分析"
"$SCRIPT_DIR/06_analyze.sh"

echo ""
echo "=========================================="
echo "測試完成"
echo "=========================================="
echo "結果: $OUTDIR/"
echo "報告: $OUTDIR/report.txt"
