# 無線網卡效能測試計畫

日期: 2026-03-28

## 測試目標

比較三種無線網卡在 mesh (IBSS) 模式下的效能，並測試不同頻寬的支援性。

## 網卡規格

| 網卡 | 介面 | 硬體 | 最大頻寬 | 協議 |
|------|------|------|----------|------|
| **BCM4345** | wlan0 | 樹莓派5 內建 (SDIO) | 20 MHz (2.4G) / HT40 (5G) | 802.11ac |
| **MT7612U** | wlan1 | USB (0e8d:7612) | HT40 + VHT 80 MHz | 802.11ac |
| ~~MT7916~~ | ~~wlan2~~ | ~~PCIe~~ | **未安裝** | — |

## 測試組合

| # | 組合 | 介面 | 頻寬測試 | 說明 |
|---|------|------|----------|------|
| 1 | BCM ↔ BCM | wlan0 ↔ wlan0 | 20 MHz | baseline |
| 2 | MT7612U ↔ MT7612U | wlan1 ↔ wlan1 | 20/40/80 MHz | 測試最高頻寬 |
| ~~3~~ | ~~MT7916 ↔ MT7916~~ | — | — | **無此網卡，跳過** |

## 測試節點

| 節點 | 管理 IP | 網卡 |
|------|---------|------|
| drone-151 | 10.101.129.151 | BCM (wlan0), MT7612U (wlan1) |
| drone-152 | 10.101.129.152 | BCM (wlan0), MT7612U (wlan1) |

## 測試項目

每組測試：
- **Ping RTT** (50 packets, 20ms interval)
- **TCP throughput** (5 rounds × 10s)
- **UDP max throughput** (5 rounds × 10s)

## 頻寬測試策略

### BCM4345 ↔ BCM4345 (wlan0)
```
頻寬: 20 MHz only
頻段: 5 GHz (ch 36-140, no 149+)
備註: 支援 HT-IBSS，無 VHT-IBSS
```

### MT7612U ↔ MT7612U (wlan1)
```
嘗試順序: 20 → 40 → 80 MHz
頻段: 5 GHz (ch 36-165, 含 149+)
備註: 支援 VHT-IBSS，可嘗試 80 MHz
命令: iw dev wlan1 ibss join batman-net 5745 [HT40+|80MHz]
```

## 測試流程

### Phase 1: 環境確認 ✅ 完成
見下方「環境確認結果」章節。

### Phase 2: BCM ↔ BCM (20MHz)
1. 設置兩台使用 wlan0
2. 測試 ping/TCP/UDP

### Phase 3: MT7612U ↔ MT7612U
1. 設置兩台使用 wlan1 (20MHz)
2. 測試 20MHz 效能
3. 嘗試 40/80MHz
4. 記錄成功/失敗

## 測試結果

### 實際頻寬支援表
| 網卡 | 20 MHz | 40 MHz | 80 MHz | 160 MHz | VHT-IBSS |
|------|--------|--------|--------|---------|----------|
| BCM4345 | ✓ | ✓ (5G) | ✗ | N/A | ✗ |
| MT7612U | ✓ | ✓ | ✓ | N/A | ✓ |

### 效能比較表 (with batman-adv)
| 組合 | 介面 | 頻寬 | MCS | PHY rate | 頻率 | Ping avg | TCP avg | UDP max (≤1% loss) |
|------|------|------|-----|----------|------|----------|---------|---------------------|
| BCM ↔ BCM | wlan0 | 20 MHz | HT MCS7 | 72.2 Mbps | ch36 | 0.88 ms | **51 Mbps** | **73 Mbps** |
| MT7612U ↔ MT7612U | wlan1 | 20 MHz | HT MCS0 | 14.4 Mbps | ch149 | 0.37 ms | **17 Mbps**¹ | **28 Mbps**¹ |
| MT7612U ↔ MT7612U | wlan1 | HT40 | HT MCS15 SGI | 300 Mbps | ch149 | 0.55 ms | **165 Mbps** | **205 Mbps** |
| MT7612U ↔ MT7612U | wlan1 | 80 MHz | VHT-MCS9 SGI | 866.7 Mbps | ch149 | — | **223 Mbps** | **242 Mbps** |

¹ 20 MHz 在 ch149 效能異常低，driver 自動協商到 MCS0。實際 IBSS 無法強制更高 MCS。

### MCS 調整測試

使用 `iw dev wlan1 set bitrates` 強制 MCS 等級：

| 頻寬 | 強制 MCS | 實際 PHY rate | 命令 |
|------|----------|---------------|------|
| HT40 | HT MCS15 | 300 Mbps (SGI) | `iw dev wlan1 set bitrates ht-mcs-5 15` |
| 80 MHz | VHT 2:9 | 866.7 Mbps (SGI) | `iw dev wlan1 set bitrates vht-mcs-5 2:9` |

**結果**：
- HT40 MCS15 = 300 Mbps PHY → TCP **165 Mbps**, UDP **205 Mbps**
- 80MHz VHT-MCS9 = 866.7 Mbps PHY → TCP **~200 Mbps**, UDP **~242 Mbps**

**瓶頸分析**：PHY rate 從 300→866.7 Mbps (2.9x)，但實際吞吐量僅 165→223 Mbps (1.35x)。
原因為 IBSS 模式不支援 A-MPDU/A-MSDU frame aggregation，加上 batman-adv overhead。
80 MHz 的高 PHY rate 無法有效轉換為吞吐量，且 UDP 有 25-30% loss。

### 關鍵發現

1. **MT7612U 明優於 BCM4345**：在 HT40 以上頻寬，MT7612U 吞吐量為 BCM 的 3-4 倍
2. **MT7612U IBSS 需要 batman-adv**：純 IBSS 無法轉送 L3 資料，需搭配 batman-adv
3. **MT7612U IBSS 需要 `iw reg set TW` + `fixed-freq`**：否則兩節點不會合併同一 BSS
4. **BCM4345 限 20 MHz**：不支援 HT40 IBSS
5. **80 MHz UDP 有少量 loss (0.6-1.5%)**：建議實務使用 HT40 或限制 80M UDP target
6. **MCS 已到上限，瓶頸不在 PHY rate**：IBSS 缺乏 A-MPDU aggregation，80MHz PHY 866.7Mbps 實際僅 ~220 Mbps
7. **實務建議用 HT40 MCS15**：300 Mbps PHY → 165/205 Mbps 實際吞吐，穩定 0% loss

### 測試條件
- 測試日期: 2026-03-28
- 測試節點: drone-151 ↔ drone-152
- Regulatory domain: TW
- Kernel: 6.12.75+rpt-rpi-2712
- batman-adv: 2024.2 (BATMAN_IV)
- iperf3 每輪 10 秒，5 輪

### MT7612U Mesh 設定步驟 (參考 `setup_mesh.sh`)

```bash
# 兩台同時執行:
sudo iw reg set TW
sudo modprobe batman-adv
sudo ip link set wlan1 down
sudo iw dev wlan1 set type ibss
sudo ip link set wlan1 up
sudo iw dev wlan1 ibss join batman-net 5745 HT40+ fixed-freq
sleep 2
sudo ip link add name bat0 type batadv
sudo batctl if add wlan1
sudo ip link set bat0 up
sudo ip addr add 10.0.0.X/24 dev bat0

# 建立連線後強制 MCS (可選):
sudo iw dev wlan1 set bitrates ht-mcs-5 15      # HT40: MCS15
sudo iw dev wlan1 set bitrates vht-mcs-5 2:9    # 80MHz: VHT MCS9 2spatial
```

頻寬選項: `HT40+` (40 MHz) 或 `80MHz` (80 MHz)，均使用 ch149 (5745 MHz)。

---

## 附錄: Phase 1 環境確認結果 (2026-03-28)

兩節點均已 SSH 以 `k200` 帳號登入確認，系統需先安裝 `iw` (`sudo apt install iw`)。

### drone-151 (10.101.129.151)

| 項目 | 值 |
|------|-----|
| 平台 | Raspberry Pi 5 (aarch64) |
| OS | Debian GNU/Linux 13 (trixie), kernel 6.12.75 |
| phy0 (BCM4345, 內建 SDIO) | wlan0, addr `2c:cf:67:e2:c9:81` |
| phy1 (MT7612U, USB `0e8d:7612`) | wlan1, addr `00:c0:ca:b9:6b:ed` |
| MT7916 (PCIe) | **不存在** |

phy0 (BCM4345) 詳細:
- Band 1 (2.4 GHz): HT20, MCS 0-7, 1 stream
- Band 2 (5 GHz): HT20/HT40, VHT 80MHz short GI, MCS 0-9, 2 streams
- VHT-IBSS: **不支援**
- 5 GHz ch 149+: **disabled**
- 支援 IBSS, managed, AP, monitor, mesh point

phy1 (MT7612U) 詳細:
- Band 1 (2.4 GHz): HT20/HT40, MCS 0-15, 2 streams
- Band 2 (5 GHz): HT20/HT40, VHT 80MHz short GI, MCS 0-9, 2 streams
- VHT-IBSS: **支援** (`[ VHT_IBSS ]`)
- 5 GHz ch 149+: **enabled** (149-165, 20 dBm)
- 支援 IBSS, managed, AP, AP/VLAN, monitor, mesh point

RFKill: 全部 unblocked。

### drone-152 (10.101.129.152)

| 項目 | 值 |
|------|-----|
| 平台 | Raspberry Pi 5 (aarch64) |
| OS | Debian GNU/Linux 13 (trixie), kernel 6.12.75 |
| phy0 (BCM4345, 內建 SDIO) | wlan0, addr `2c:cf:67:d6:2e:2c` |
| phy1 (MT7612U, USB `0e8d:7612`) | wlan1, addr `00:c0:ca:ba:9e:72` |
| MT7916 (PCIe) | **不存在** |

兩台硬體配置完全相同。MT7916 網卡未安裝，測試計畫僅保留 BCM ↔ BCM 與 MT7612U ↔ MT7612U 兩組。
