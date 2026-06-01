# Mesh 雙向效能比較報告

## 測試環境

| 項目 | 值 |
|------|-----|
| 日期 | 2026-03-25/26 |
| 頻率 | 5745 MHz (Ch149) |
| 頻寬 | 20 MHz |
| 測試輪數 | 5 rounds |

## 硬體配置

| 節點 | 介面 | 硬體 |
|------|------|------|
| drone-15 | wlan0 | Broadcom BCM4345 (內建) |
| drone-16 | wlan0 | Broadcom BCM4345 (內建) |
| drone-16 | wlan2 | MediaTek MT7612U (USB) |

## 完整比較結果

| 方向 | 發送端 | 接收端 | Ping avg | TCP | UDP max |
|------|--------|--------|----------|-----|---------|
| **BCM→BCM** | Broadcom | Broadcom | 3.73 ms | **48.9 Mbps** | **76.0 Mbps** |
| BCM→MTK | Broadcom | MT7612U | 2.51 ms | 20.5 Mbps | 34.3 Mbps |
| MTK→BCM | MT7612U | Broadcom | 2.35 ms | 16.0 Mbps | 28.6 Mbps |

## 分析

### Throughput 矩陣

|  | 接收: BCM | 接收: MTK |
|--|-----------|-----------|
| **發送: BCM** | **48.9 / 76.0** | 20.5 / 34.3 |
| **發送: MTK** | 16.0 / 28.6 | - |

### 關鍵發現

1. **BCM→BCM 效能最佳**: TCP 48.9 Mbps, UDP 76.0 Mbps
2. **接收端影響**: BCM 接收比 MTK 接收快 **2.2x** (48.9 vs 20.5 Mbps)
3. **發送端影響**: BCM 發送比 MTK 發送快 **1.3x** (20.5 vs 16.0 Mbps)
4. **瓶頸在接收端**: 接收端硬體對吞吐量影響比發送端更大

### 對稱性

- BCM→MTK: 20.5 Mbps (TCP), 34.3 Mbps (UDP)
- MTK→BCM: 16.0 Mbps (TCP), 28.6 Mbps (UDP)
- **非對稱**: BCM 發送比 MTK 發送快約 28%

## 結論

| 配置 | TCP | UDP | 建議場景 |
|------|-----|-----|----------|
| BCM→BCM | **48.9 Mbps** | **76.0 Mbps** | 高頻寬需求 |
| BCM→MTK | 20.5 Mbps | 34.3 Mbps | 需要 USB 接收端 |
| MTK→BCM | 16.0 Mbps | 28.6 Mbps | 需要 USB 發送端 |

**建議**: 優先使用 Broadcom BCM4345 內建網卡以獲得最佳效能。

## 原始數據

- BCM → BCM: `/tmp/usb_nic_test_20260325_224331/A-bcm2bcm/`
- BCM → MTK: `/tmp/usb_nic_test_20260326_112554/D-bcm2mtk/`
- MTK → BCM: `/tmp/usb_nic_test_20260326_121153/E-mtk2bcm/`
