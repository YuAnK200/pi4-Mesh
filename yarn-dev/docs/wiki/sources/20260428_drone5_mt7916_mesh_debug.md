---
title: "Drone-5 MT7916 Mesh 測試報告"
type: source
tags: [debug, mt7916, mesh, ubuntu, kernel-6.8]
sources: [raw/reports/20260428_drone5_mt7916_mesh_debug.md]
updated: 2026-04-28
---

# Drone-5 MT7916 Mesh 測試報告 — Summary

Ubuntu 24.04 (kernel 6.8) + MT7916 PCIe mesh point 實測結果。PHY 確認、mesh0 建立方法驗證成功。

## 環境
- OS: Ubuntu 24.04 (kernel 6.8.0-1052-raspi)
- NIC: MT7916 PCIe (14c3:7906)
- 5G MAC: `00:0a:52:0d:ca:62` (phy1 → mesh0)
- 2.4G: BCM4345 (`2c:cf:67:ec:9b:5c`)

## 驗證結果 ✅

### Mesh Point 建立（kernel 6.8）
```bash
sudo iw reg set TW
sudo ip link set wlp1s0 down && sudo iw dev wlp1s0 del
sudo iw phy phy1 interface add mesh0 type mp
sudo ip link set mesh0 up
sudo iw dev mesh0 mesh join batman-net freq 5180
```
成功建立 `mesh0`，type 保持 mesh point，channel 設定完成。

### PHY 對應
- phy1 → MT7916 5G (`00:0a:52:0d:ca:62/63`)
- phy0 → BCM4345 2.4G (`2c:cf:67:ec:9b:5c`)

## 限制（kernel 6.8）
- 無法切換至 40/80 MHz（Channel is disabled / Invalid argument）
- batman-adv 路由收斂慢（plink ESTAB 但 `ping 10.0.0.15` → `No route to host`）
- TCP 20 MHz ~4.3 Mbps（vs 6.12 的 16.4 Mbps）
- UDP 接收丟包率 ~37%

## 結論
MT7916 在 6.8 可運作於 mesh point，**但建議使用 kernel ≥ 6.12** 以獲得完整吞吐與穩定路由。


