# 無線網卡效能測試報告

日期: 2026-03-28

## 測試環境

| 項目 | 值 |
|------|-----|
| 節點 | drone-15, drone-16 |
| 頻率 | 5745 MHz (Channel 149) |
| 模式 | IBSS (ad-hoc) |
| Mesh | Batman-adv |

## 網卡規格

| 網卡 | 介面 | 硬體 | VHT-IBSS | 最大 IBSS 頻寬 |
|------|------|------|----------|----------------|
| BCM4345 | wlan0 | 樹莓派5 內建 (SDIO) | ✗ | 20 MHz |
| MT7916 | wlan2 | PCIe | ✗ | 20 MHz |
| MT7612U | wlan1 | USB | ✓ | 80 MHz |

## VHT-IBSS 支援比較

### MT7612U (支援 VHT-IBSS)

```bash
$ iw phy phy1 info | grep -A10 'Supported interface modes'
    Supported interface modes:
         * IBSS
         * managed
         * AP
         ...
$ iw phy phy1 info | grep VHT
        * [ VHT_IBSS ]: VHT-IBSS
```

### MT7916 (不支援 VHT-IBSS)

```bash
$ iw phy phy2 info | grep -A10 'Supported interface modes'
    Supported interface modes:
         * IBSS
         * managed
         * AP
         ...
         # 無 VHT_IBSS 標記
```

## MT7916 頻寬測試

### 測試指令與結果

#### 1. 基本 20MHz (成功)

```bash
sudo iw dev wlan2 ibss join batman-net 5745
```

**結果**：
```
channel 149 (5745 MHz), width: 20 MHz, center1: 5745 MHz
```

#### 2. HT40+ (失敗)

```bash
sudo iw dev wlan2 ibss join batman-net 5745 HT40+
```

**結果**：
```
command failed: Invalid argument (-22)
```

#### 3. HT40+ with fixed-freq (失敗)

```bash
sudo iw dev wlan2 ibss join batman-net 5745 HT40+ fixed-freq
```

**結果**：
```
command failed: Invalid argument (-22)
```

#### 4. Channel 36 HT40+ (失敗)

```bash
sudo iw dev wlan2 ibss join batman-net 5180 HT40+
```

**結果**：
```
command failed: Invalid argument (-22)
```

#### 5. Channel 36 80MHz (失敗)

```bash
sudo iw dev wlan2 ibss join batman-net 5180 80MHz
```

**結果**：
```
command failed: Invalid argument (-22)
```

### MT7916 VHT Capabilities

```bash
/usr/sbin/iw phy phy2 info | grep -A15 'VHT Capabilities'
```

**輸出**：
```
VHT Capabilities (0x00001020):
    Max MPDU length: 3895
    Supported Channel Width: neither 160 nor 80+80
    short GI (80 MHz)
    SU Beamformee
VHT RX MCS set:
    1 streams: MCS 0-9
    2 streams: not supported
    ...
```

### 結論

**MT7916 驅動不支援 VHT-IBSS**，只能使用 20 MHz IBSS。

## MT7612U 測試結果 (from peer)

| 頻寬 | 頻率 | Ping avg | TCP | UDP max | Loss |
|------|------|----------|-----|---------|------|
| 20 MHz | 5745 MHz | 0.37 ms | 17 Mbps | 28 Mbps | 0% |
| HT40 | 5745 MHz | 0.55 ms | **165 Mbps** | **205 Mbps** | 0% |
| 80 MHz | 5745 MHz | — | **223 Mbps** | **242 Mbps** | 0.6-1.5% |

### MT7612U 設定指令

```bash
sudo iw reg set TW
sudo ip link set wlan1 down
sudo iw dev wlan1 set type ibss
sudo ip link set wlan1 up
sudo iw dev wlan1 ibss join batman-net 5745 HT40+ fixed-freq
```

## MT7916 效能測試結果 (20MHz)

| 方向 | TCP | UDP max | Loss |
|------|-----|---------|------|
| drone-15 → drone-16 | 13.0 Mbps | 22.2 Mbps | 0% |
| drone-16 → drone-15 | 20.4 Mbps | 35.1 Mbps | 0% |

## 頻寬支援總結

| 網卡 | 20 MHz | 40 MHz | 80 MHz | 160 MHz | VHT-IBSS |
|------|--------|--------|--------|---------|----------|
| BCM4345 | ✓ | ✗ | N/A | N/A | ✗ |
| MT7916 | ✓ | ✗ | ✗ | ✗ | ✗ |
| MT7612U | ✓ | ✓ | ✓ | N/A | ✓ |

## 效能比較 (20MHz IBSS)

| 網卡 | TCP | UDP max | 備註 |
|------|-----|---------|------|
| BCM4345 | ~51 Mbps | ~73 Mbps | (from peer) |
| MT7916 | 13-20 Mbps | 22-35 Mbps | (this test) |
| MT7612U | 17 Mbps | 28 Mbps | (from peer, 20MHz only) |

## 關鍵發現

1. **MT7916 不支援 VHT-IBSS**：驅動限制，無法使用 HT40/80MHz
2. **MT7612U 支援 VHT-IBSS**：可達 242 Mbps (80MHz)
3. **MT7916 效能較低**：可能因為驅動不完整或硬體配置

## 下一步

1. ✅ 確認 MT7916 VHT-IBSS 不支援
2. ✅ 參考 MT7612U 設定嘗試 MT7916
3. 待測試 BCM ↔ BCM
4. 待解決 drone-15/16 的 MT7612U 驅動問題
