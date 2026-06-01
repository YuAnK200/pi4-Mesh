# MT7916 效能測試報告

## 測試環境

| 項目 | 值 |
|------|-----|
| 日期 | 2026-03-28 |
| 網卡 | MEDIATEK MT7916 (PCIe) |
| 測試拓撲 | drone-15 → 10.0.0.5 (經 mesh) |
| 頻率 | 5745 MHz (Ch149) |
| 頻寬 | 20 MHz (no HT) |
| 測試輪數 | 5 rounds |

## 測試結果

### Ping
| 指標 | 結果 |
|------|------|
| Min | 0.39 ms |
| Avg | 2.00 ms |
| Max | 4.09 ms |
| Jitter | 1.51 ms |

### TCP Throughput
| Round | Throughput |
|-------|------------|
| 1 | 17.01 Mbps |
| 2 | 17.12 Mbps |
| 3 | 17.01 Mbps |
| 4 | 17.03 Mbps |
| 5 | 17.04 Mbps |
| **Average** | **17.04 Mbps** |

### UDP Max Throughput
| Round | Throughput | Loss |
|-------|------------|------|
| 1 | 28.69 Mbps | 0% |
| 2 | 28.63 Mbps | 0% |
| 3 | 28.73 Mbps | 0% |
| 4 | 28.71 Mbps | 0% |
| 5 | 28.69 Mbps | 0% |
| **Average** | **28.69 Mbps** | **0%** |

## 與其他網卡比較

| 網卡 | 介面 | TCP | UDP max | 頻寬 |
|------|------|-----|---------|------|
| BCM4345 | wlan0 | 48.9 Mbps | 76.0 Mbps | 20 MHz |
| MTK USB (MT7612U) | wlan2 | 20.5 Mbps | 34.3 Mbps | 20 MHz |
| **MT7916 (PCIe)** | wlan2 | **17.0 Mbps** | **28.7 Mbps** | 20 MHz |

## MT7916 硬體能力

| 項目 | 支援 |
|------|------|
| HT | HT20/HT40 |
| VHT | 160 MHz |
| IBSS | ✓ |
| MCS | 0-15 |

## 問題

目前 MT7916 只使用 **20 MHz (no HT)**，無法發揮完整效能。

可能原因：
1. IBSS 模式限制
2. 韌體/驅動問題
3. 需要其他配置

## 下一步

1. 嘗試提升頻寬 (HT40/VHT80)
2. 測試更多 hop
3. 與其他節點比較

## 原始數據

`/tmp/mt7916_test_20260328_111918/`
