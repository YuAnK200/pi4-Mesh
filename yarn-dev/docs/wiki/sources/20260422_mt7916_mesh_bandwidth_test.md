---
title: "MT7916 Mesh Point + batman-adv 多頻寬測試報告"
type: source
tags: [plan, mt7916, mesh, bandwidth, 20MHz, 40MHz, 80MHz, 160MHz]
sources: [raw/plans/20260422_mt7916_mesh_bandwidth_test.md]
updated: 2026-04-22
---

# MT7916 Mesh + batman-adv 多頻寬測試 — Summary

MT7916 PCIe (Raspberry Pi 5) mesh point + batman-adv 多頻寬吞吐測試，完成 20/40/80 MHz 驗證，160 MHz 受限於 mac80211 不支援。

## 測試環境

- **硬體**: RPi 5 + MT7916 PCIe (14c3:7906)
- **Kernel**: 6.12.75+rpt-rpi-2712
- **Driver**: mt7915e (自編譯，VHT-IBSS 啟用)
- **Mesh**: 802.11s (mesh0) + batman-adv (bat0)
- **頻段**: 5 GHz, Ch36 (5180 MHz)
- **節點**: drone-15 ↔ drone-16

## 測試結果

| 頻寬 | TCP (Mbps) | UDP (Mbps) | UDP Loss |
|------|------------|------------|----------|
| 20 MHz | 16.7 | 19.4 | 0% |
| 40 MHz | 390 | 346 | 0% |
| 80 MHz | 654 | 569 | 0% |
| 160 MHz | N/A | N/A | N/A |

**160 MHz 狀態**: `iw dev mesh0 mesh join ... 160MHz` → `Invalid argument (-22)`
- 硬體 PHY 支援 160 MHz (VHT/HE160)
- **限制**: mac80211 `mesh join` 命令最大 80 MHz

## 結論

- ✅ 20/40/80 MHz 穩定，0% loss
- ✅ 80 MHz 吞吐 ~654 Mbps TCP，符合歷史數據
- ❌ 160 MHz mesh mode 無法啟用（驅動/韌體限制）

## 建議

- 生產環境建議使用 80 MHz 作為最佳吞吐/穩定平衡
- 若需更高吞吐，建議多路徑傳輸或多跳負載分散

## 相關

- [[mt7916]] — MediaTek PCIe WiFi NIC
- [[batman_adv]] — L2 mesh routing
- [[mesh_mac]] — Split MAC implementation
