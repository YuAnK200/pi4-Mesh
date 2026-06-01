# USB 網卡 (wlan2) vs 內建 (wlan0) 效能測試計畫

## 背景

比較 Broadcom BCM4345 (內建, wlan0) 與 MediaTek MT7921U (USB, wlan2) 的 mesh 效能。

---

## 測試環境

### 無線介面對應 (udev 固定命名)

| 介面 | 硬體 | 用途 |
|------|------|------|
| **wlan0** | Broadcom BCM4345 (樹莓派5 內建) | ✅ mesh 測試 |
| wlan1 | Intel (不支援 ad-hoc) | 跳過 |
| **wlan2** | MediaTek MT7921U (USB) | ✅ mesh 測試 |

### 節點

| 節點 | 管理 IP | batman IP | wlan0 | wlan2 |
|------|---------|-----------|-------|-------|
| drone-15 | 10.101.129.15 | 10.0.0.15 | ✓ | ✓ |
| drone-11 | 10.101.129.11 | 10.0.0.11 | ✓ | ✗ |
| drone-16 | 10.101.129.16 | 10.0.0.16 | ✓ | ✓ |

### 測試拓撲

```
drone-15 ──► drone-11 ──► drone-16
(1-hop)      (1-hop)      (destination)
```

### 對照組

| Config | d15 | d11 | d16 | 說明 |
|--------|-----|-----|-----|------|
| **A-wlan0** | wlan0 | wlan0 | wlan0 | 內建 Broadcom |
| **B-wlan2** | wlan2 | wlan0 | wlan2 | USB MediaTek (d11 沒 USB) |

---

## 測試項目

| Test | Hop | Duration | Rounds |
|------|-----|----------|--------|
| Ping | 1, 2 | 100 pings | 5 |
| TCP | 1, 2 | 30s | 5 |
| UDP max | 1, 2 | 30s | 5 |
| UDP 2M | 2 | 30s | 5 |
| UDP 5M | 2 | 30s | 5 |
| UDP 10M | 2 | 30s | 5 |
| UDP 25M | 2 | 30s | 5 |

---

## 使用方式

```bash
cd scripts/usb_nic_test

# 1. 切換到 Config A (Broadcom)
./setup_mesh.sh A-wlan0

# 2. 執行測試
./run_test.sh A-wlan0 5

# 3. 切換到 Config B (MediaTek)
./setup_mesh.sh B-wlan2

# 4. 執行測試
./run_test.sh B-wlan2 5

# 5. 比較結果
./compare.sh /tmp/usb_nic_test_*/A-wlan0 /tmp/usb_nic_test_*/B-wlan2
```

---

## 數據格式

```csv
config,test_id,hop,round,metric,value,unit
A-wlan0,PING,1,1,avg_rtt,2.50,ms
B-wlan2,TCP,2,1,throughput,52.1,Mbps
```
