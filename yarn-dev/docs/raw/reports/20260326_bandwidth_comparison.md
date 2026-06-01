# Mesh 頻寬效能比較報告

## 測試環境

| 項目 | 值 |
|------|-----|
| 日期 | 2026-03-26 |
| 頻率 | 5745 MHz (Ch149) |
| 測試輪數 | 5 rounds |

## 硬體

| 節點 | 介面 | 硬體 | 最大頻寬 |
|------|------|------|----------|
| drone-15 | wlan0 | Broadcom BCM4345 | 20 MHz |
| drone-16 | wlan2 | MediaTek MT7612U | **80 MHz** |

## MTK 頻寬測試 (MTK → BCM)

| MTK 頻寬 | TCP | UDP max | UDP Loss |
|----------|-----|---------|----------|
| 20 MHz (no HT) | 16.0 Mbps | 28.6 Mbps | 0% |
| 40 MHz (HT40) | 4.9 Mbps | 8.6 Mbps | 34% |
| **80 MHz (VHT80)** | **44.5 Mbps** | **52.7 Mbps** | 21% |

### 發現

1. **80MHz 效能最佳**: TCP 44.5 Mbps, 比 20MHz 快 2.8x
2. **40MHz 不穩定**: 可能是 HT40 在 IBSS mode 下的兼容性問題
3. **80MHz 有 21% UDP loss**: 因為接收端 BCM 只有 20MHz

## 完整比較

| 方向 | TX 頻寬 | RX 頻寬 | TCP | UDP max | UDP Loss |
|------|---------|---------|-----|---------|----------|
| BCM→BCM | 20 MHz | 20 MHz | **48.9 Mbps** | **76.0 Mbps** | 0% |
| BCM→MTK | 20 MHz | 20 MHz | 20.5 Mbps | 34.3 Mbps | 0% |
| MTK→BCM | 20 MHz | 20 MHz | 16.0 Mbps | 28.6 Mbps | 0% |
| **MTK→BCM** | **80 MHz** | 20 MHz | **44.5 Mbps** | 52.7 Mbps | 21% |

## 分析

### 瓶頸

- **接收端頻寬限制**: MTK 80MHz → BCM 20MHz 有 21% loss
- **兩端頻寬需匹配**: BCM→BCM (20/20) 無 loss，效能最佳

### 建議

| 場景 | 建議配置 | 原因 |
|------|----------|------|
| 高頻寬需求 | BCM→BCM | 48.9/76.0 Mbps, 0% loss |
| USB 發送端 | MTK 80MHz → BCM | 44.5 Mbps TCP, 但有 loss |
| 穩定性優先 | MTK 20MHz → BCM | 16.0 Mbps, 0% loss |

## 下一步

若需要測試 MTK 80MHz → MTK 80MHz，需要兩端都用 MTK 網卡。

## 原始數據

- MTK 20MHz → BCM: `/tmp/usb_nic_test_20260326_121153/E-mtk2bcm/`
- MTK 40MHz → BCM: `/tmp/usb_nic_test_20260326_*/F-mtk40_2bcm/`
- MTK 80MHz → BCM: `/tmp/usb_nic_test_20260326_*/G-mtk80_2bcm/`
