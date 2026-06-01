# Mesh 效能比較報告

## 測試環境

| 項目 | 值 |
|------|-----|
| 日期 | 2026-03-25 |
| 頻率 | 5745 MHz (Ch149) |
| 頻寬 | 20 MHz |
| 測試輪數 | 5 rounds |

## 節點配置

| 節點 | 接收端介面 | 硬體 |
|------|------------|------|
| local | wlx00c0cab96bed | USB 網卡 |
| drone-15 | wlan0 | Broadcom BCM4345 (內建) |
| drone-16 | wlan0 | Broadcom BCM4345 (內建) |

## 測試結果

### Throughput 比較

| 方向 | 發送端 | 接收端 | TCP | UDP max |
|------|--------|--------|-----|---------|
| BCM → local | drone-15 (BCM) | local (USB) | 20.3 Mbps | 34.1 Mbps |
| BCM → BCM | drone-15 (BCM) | drone-16 (BCM) | **48.9 Mbps** | **76.0 Mbps** |
| local → BCM | local (USB) | drone-16 (BCM) | 9.6 Mbps | 16.2 Mbps |

### 分析

| 方向 | 說明 |
|------|------|
| BCM → local | 中等效能，USB 接收端限制 |
| BCM → BCM | 最佳效能，2x 於 USB 接收 |
| local → BCM | 最低效能，USB 發送端限制 |

### 關鍵發現

1. **接收端影響大**: BCM 內建接收比 USB 接收快 **2.3x**
2. **發送端影響大**: USB 發送比 BCM 發送慢 **5x**
3. **對稱性**: BCM→BCM 雙向效能應該相同（待驗證）

## RTCP 測試（待完成）

- [ ] 720p RTCP RTT
- [ ] 1080p RTCP RTT

**問題**: GStreamer rtpbin RTCP 雙向通信配置需調試

## 原始數據

- BCM → local: `/tmp/usb_nic_test_20260325_220803/A-wlan0/`
- BCM → BCM: `/tmp/usb_nic_test_20260325_224331/A-bcm2bcm/`
- local → BCM: `/tmp/usb_nic_test_20260325_235641/C-local2bcm/`
