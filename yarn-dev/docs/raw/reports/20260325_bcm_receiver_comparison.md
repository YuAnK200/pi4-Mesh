# BCM 接收端效能比較報告

## 測試環境

| 項目 | 值 |
|------|-----|
| 日期 | 2026-03-25/26 |
| 發送端 | drone-15 (wlan0 Broadcom BCM4345) |
| 頻率 | 5745 MHz (Ch149) |
| 頻寬 | 20 MHz |
| 測試輪數 | 5 rounds |

## 接收端配置

| 測試 | 接收端 | 硬體 | 介面 |
|------|--------|------|------|
| BCM→local | local | USB MT7612U | wlx00c0cab96bed |
| BCM→BCM | drone-16 | Broadcom BCM4345 | wlan0 |
| BCM→MTK | drone-16 | USB MT7612U | wlan2 |

## 比較結果

| 接收端 | 硬體 | Ping avg | TCP | UDP max |
|--------|------|----------|-----|---------|
| BCM→local | USB (MT7612U) | 2.59 ms | 20.3 Mbps | 34.1 Mbps |
| **BCM→BCM** | **Broadcom BCM4345** | 3.73 ms | **48.9 Mbps** | **76.0 Mbps** |
| BCM→MTK | USB (MT7612U) | 2.51 ms | 20.5 Mbps | 34.3 Mbps |

## 分析

### Throughput

| 接收端 | TCP | UDP max | 相對 BCM |
|--------|-----|---------|----------|
| Broadcom BCM4345 | **48.9 Mbps** | **76.0 Mbps** | 100% |
| USB MT7612U | 20.4 Mbps | 34.2 Mbps | 42% |

- **BCM 內建吞吐量是 USB 的 2.2x**
- BCM → local 和 BCM → MTK 結果相同（同一張網卡）

### Latency

| 接收端 | Ping avg | 說明 |
|--------|----------|------|
| USB MT7612U | 2.51-2.59 ms | 較低 |
| Broadcom BCM4345 | 3.73 ms | 較高 |

- USB 網卡的 RTT 較低，但差異不大

### Jitter

- 兩者的 jitter 都在 1.3-1.4 ms 範圍內，差異不大

## 結論

| 指標 | 優勝者 | 差異 |
|------|--------|------|
| TCP/UDP 吞吐量 | **Broadcom BCM4345** | 2.2x |
| Latency | USB MT7612U | 略低 |
| 穩定性 | 相似 | - |

**建議**: 若需要高吞吐量，使用 Broadcom BCM4345 內建網卡。

## 原始數據

- BCM → local: `/tmp/usb_nic_test_20260325_220803/A-wlan0/`
- BCM → BCM: `/tmp/usb_nic_test_20260325_224331/A-bcm2bcm/`
- BCM → MTK: `/tmp/usb_nic_test_20260326_112554/D-bcm2mtk/`
