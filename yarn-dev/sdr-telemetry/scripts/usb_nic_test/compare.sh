#!/usr/bin/env bash
# compare.sh - 比較兩種配置的測試結果
set -euo pipefail

DIR_A="${1:?用法: $0 <config_A_dir> <config_B_dir>}"
DIR_B="${2:?用法: $0 <config_A_dir> <config_B_dir>}"

echo "=== USB NIC 效能比較報告 ==="
echo ""
echo "Config A: $(basename $DIR_A)"
echo "Config B: $(basename $DIR_B)"
echo ""

python3 << 'PYEOF'
import csv
import sys
from collections import defaultdict

dir_a = sys.argv[1]
dir_b = sys.argv[2]

def load_data(csv_file):
    data = defaultdict(list)
    try:
        with open(csv_file) as f:
            reader = csv.DictReader(f)
            for row in reader:
                key = (row['test_id'], row['hop'], row['metric'])
                data[key].append(float(row['value']))
    except:
        pass
    return data

data_a = load_data(f"{dir_a}/results.csv")
data_b = load_data(f"{dir_b}/results.csv")

# 比較表
print("=" * 80)
print(f"{'Test':<15} {'Hop':<5} {'Metric':<12} {'Config A':<12} {'Config B':<12} {'Diff %':<10}")
print("=" * 80)

# 收集所有 key
all_keys = sorted(set(list(data_a.keys()) + list(data_b.keys())))

for key in all_keys:
    test, hop, metric = key
    
    if key in data_a:
        avg_a = sum(data_a[key]) / len(data_a[key])
    else:
        avg_a = None
    
    if key in data_b:
        avg_b = sum(data_b[key]) / len(data_b[key])
    else:
        avg_b = None
    
    # 計算差異
    if avg_a is not None and avg_b is not None and avg_a != 0:
        diff_pct = ((avg_b - avg_a) / avg_a) * 100
        diff_str = f"{diff_pct:+.1f}%"
    else:
        diff_str = "N/A"
    
    a_str = f"{avg_a:.2f}" if avg_a is not None else "N/A"
    b_str = f"{avg_b:.2f}" if avg_b is not None else "N/A"
    
    # 單位
    unit = ""
    if "rtt" in metric or "jitter" in metric:
        unit = "ms"
    elif "throughput" in metric:
        unit = "Mbps"
    elif "loss" in metric:
        unit = "%"
    
    print(f"{test:<15} {hop:<5} {metric:<12} {a_str} {unit:<4} {b_str} {unit:<4} {diff_str:<10}")

print("=" * 80)

# 摘要
print("\n=== 摘要 ===")
print()

# Ping
for hop in ['1', '2']:
    key = ('PING', hop, 'avg_rtt')
    if key in data_a and key in data_b:
        avg_a = sum(data_a[key]) / len(data_a[key])
        avg_b = sum(data_b[key]) / len(data_b[key])
        diff = ((avg_b - avg_a) / avg_a) * 100
        print(f"Ping {hop}-hop RTT: {avg_a:.2f}ms → {avg_b:.2f}ms ({diff:+.1f}%)")

# TCP
for hop in ['1', '2']:
    key = ('TCP', hop, 'throughput')
    if key in data_a and key in data_b:
        avg_a = sum(data_a[key]) / len(data_a[key])
        avg_b = sum(data_b[key]) / len(data_b[key])
        diff = ((avg_b - avg_a) / avg_a) * 100
        print(f"TCP {hop}-hop: {avg_a:.2f}Mbps → {avg_b:.2f}Mbps ({diff:+.1f}%)")

# UDP max
for hop in ['1', '2']:
    key = (f'UDP-max_{hop}hop', hop, 'throughput')
    if key in data_a and key in data_b:
        avg_a = sum(data_a[key]) / len(data_a[key])
        avg_b = sum(data_b[key]) / len(data_b[key])
        diff = ((avg_b - avg_a) / avg_a) * 100
        print(f"UDP max {hop}-hop: {avg_a:.2f}Mbps → {avg_b:.2f}Mbps ({diff:+.1f}%)")

# UDP loss @ 10M
key = ('UDP-10M_2hop', '2', 'loss')
if key in data_a and key in data_b:
    avg_a = sum(data_a[key]) / len(data_a[key])
    avg_b = sum(data_b[key]) / len(data_b[key])
    print(f"UDP 10M loss: {avg_a:.2f}% → {avg_b:.2f}%")
PYEOF
