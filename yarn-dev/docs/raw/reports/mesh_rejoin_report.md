# B.A.T.M.A.N. Mesh 節點 Rejoin Recovery 優化報告

> **日期**：2026-03-23 ~ 2026-03-25  
> **測試環境**：Drone 15 → Drone 11 → Drone 16（single path, 2 hops）  
> **目標**：找出 mesh 節點離開再回來時 recovery 時間過長的根因，並實作解法  

---

## 1. 問題描述

在 SDR mesh 網路中，當一個中繼節點（drone-11）因維護或異常而短暫離線再回來時，端到端的通訊恢復時間（recovery）遠超預期。

**預期**：< 2 秒  
**實際**：10 ~ 21 秒（連續操作時更嚴重）

這在需要快速重組的無人機編隊場景中是不可接受的。

---

## 2. 測試拓樸

```
                    2 hops, single path
 ┌──────────┐         ┌──────────┐         ┌──────────┐
 │ Drone-15 │  wlan0  │ Drone-11 │  wlan0  │ Drone-16 │
 │ (Source) │ ◄─────► │ (Relay)  │ ◄─────► │  (Dest)  │
 │ 10.0.0.15│  IBSS   │ 10.0.0.11│  IBSS   │ 10.0.0.16│
 └──────────┘         └──────────┘         └──────────┘
      A        OGM ◄──     B       OGM ◄──      C
```

- **協定**：batman-adv BATMAN_IV（OGM-based routing）
- **OGM interval**：200ms（預設 1000ms）
- **Ad-hoc mode**：5GHz IBSS（ch149, 5745MHz）
- **Recovery 定義**：從 `bat0 ready`（start 完成）到第一個成功的 ICMP reply

---

## 3. 實驗歷程

### 3.1 初始測量（Phase 1-3）

使用 `cleanup` + `setup` 方法（完全拆除 IBSS + batman，再重建）：

| OGM interval | Run 1 | Run 2+ (avg) | 方法 |
|-------------|-------|-------------|------|
| 200ms | 3.2s | 12.6s | cleanup/setup |
| 500ms | 9.4s | 12.9s | cleanup/setup |
| 700ms | 8.9s | 13.0s | cleanup/setup |

**關鍵發現**：Run 1 明顯快於後續 Run，且 OGM interval 對 Run 2+ 幾乎沒有影響。

### 3.2 改進測量方法（Phase 4-5）

改用 `stop`/`start` 方法（保留 IBSS，只重建 bat0），更貼近實際使用場景：

| OGM interval | Run 1 | Run 2+ (avg) | 方法 |
|-------------|-------|-------------|------|
| 200ms | 1.3s | 10.8s | stop/start |
| 500ms | 7.2s | 10.6s | stop/start |
| 700ms | 7.7s | 10.9s | stop/start |

同時測試了固定 bat0 MAC（`02:00:00:00:00:0b`），**結果無影響**。

### 3.3 首次根因分析（Phase 6） — 後來證實部分有誤

透過 pcap 分析提出假說：

> 「Recovery 瓶頸是 TQ 爬升速度。drone-11 回來後 TQ 從 0 開始爬，
> 需要達到 ~160 的轉送閾值才能轉送封包，因此需要 ~10 秒。」

並基於此假說測試 `hop_penalty`（降低 TQ 衰減）：

```
hop_penalty=30（原本）: Run 2+ = 10.7s
hop_penalty=5（調整）:  Run 2+ < 0.2s ← 看似解決！
```

**但這個結論在後續實驗中被推翻。**

---

## 4. 驗證與修正

### 4.1 hop_penalty 系統化測試（Phase 8）

用自動化腳本 `hop_penalty_test.sh` 掃描 penalty=5,10,15,20,25,30：

```
penalty   run1    run2    run3    avg
5         1.7     1.9     1.7     1.8
10        1.7     1.7     1.7     1.7
15        1.7     1.7     1.9     1.8
20        1.7     1.7     2.0     1.8
25        1.7     1.7     1.7     1.7
30        1.7     1.7     1.9     1.8
```

**所有 penalty 值結果一致（~1.7s），hop_penalty 無影響。**

原因：測試間隔 ~40s，mesh 有充分時間穩定，每次都相當於 Run 1。

### 4.2 重現 Run 2+ 劣化

縮短測試間隔至 3 秒後，成功重現劣化：

```
hop_penalty=30, 間隔 3s:          hop_penalty=5, 間隔 3s:
  Run 1:  1.7s                      Run 1:  19.5s（殘留）
  Run 2:  21.5s  ← 劣化！          Run 2:  21.0s
  Run 3:  21.0s                     Run 3:  21.0s
  Run 4:  22.5s                     Run 4:  22.5s
  Run 5:  21.0s                     Run 5:  21.0s
```

**結論**：hop_penalty=5 在快速連續測試下也無效。Phase 6 的假說被推翻。

### 4.3 Phase 6 根因修正

透過 tshark + originator table 即時監控，發現 Phase 6 的分析有三個錯誤：

| Phase 6 原結論 | Phase 8 新證據 | 修正 |
|--------------|-------------|------|
| TQ < 160 時封包被丟棄 | TQ=26 時 ping 已通，TQ=9 時 reply 已回 | **batman-adv 沒有 TQ 最低轉送閾值** |
| 瓶頸是 TQ 爬升速度 | 單次測試 T+1s 即有路由（TQ=26） | **瓶頸是路由是否存在，不是 TQ 值** |
| hop_penalty 影響轉送閾值 | hop_penalty=5 和 30 結果相同 | **hop_penalty 影響 TQ 衰減，不影響路由建立** |

**真正的瓶頸：drone-11 的 originator table 路由建立延遲。**

---

## 5. 真正的根因（Phase 9）

### 5.1 OGM Sequence Number 跳躍

每次 `stop/start` 執行 `ip link del bat0` → `ip link add bat0`，batman-adv 介面被摧毀再重建，**sequence counter 從隨機值重新開始**。

pcap 證據：

```
stop/start 前:  seq = 1,297,046,619
stop/start 後:  seq = 2,972,338,898  ← 跳躍 +1,675,292,279！
再次 stop/start: seq =   480,407,478  ← 跳躍 -2,491,931,445！
```

### 5.2 Sliding Window 重置

batman-adv 用 **64 個 OGM 的 sliding window** 計算 TQ。收到 seq 跳躍十億的 OGM 時：

1. 接收端認為這是全新的 originator
2. Sliding window 完全重置
3. TQ 從 0 開始重新計算
4. 需要 64 × 200ms = **12.8 秒** 才能填滿 window

### 5.3 長間隔 vs 快速連續測試

| | 長間隔（30s+） | 快速連續（3s） |
|---|---|---|
| stop 後 originator table | stale entry 存在（TQ=191） | stale entry TQ 偏低（118） |
| start 後 d16 路由 | 立即可用（~1.6s） | 需要 15-20s 才出現 |
| OGM seq | 只跳一次，有時間填滿 window | 反覆跳躍，window 永遠填不滿 |

**長間隔較快是因為其他節點的 stale route 還在**，drone-11 只需建立自己的 originator entry 即可。快速連續測試時，反覆的 seq 跳躍導致所有節點的 sliding window 累積劣化。

### 5.4 drone-11 originator table 時間軸對比

| 時間 | 單次測試（mesh 穩定） | 快速連續（間隔 3s） |
|------|-------------------|------------------|
| T+0.5s | ❌ no route | ❌ no route |
| T+1s | ✅ TQ=26，ping 通 | ❌ no route |
| T+5s | TQ=110 | ❌ no route |
| T+10s | TQ=143 | ❌ no route |
| T+15s | TQ=147 | ✅ 開始出現路由 |
| T+20s | — | TQ=39 |
| T+25s | — | TQ=96 |

---

## 6. 解法：保留 bat0 介面（Phase 10）

### 6.1 核心改動

將 `ip link del/add bat0` 改為 `batctl if del/add wlan0`：

```
舊方法（ip link del bat0）:
  stop:  ip link del bat0         → 介面摧毀，seq counter 消失
  start: ip link add bat0         → 新介面，seq 從隨機值開始

新方法（batctl if del/add）:
  stop:  batctl if del wlan0      → 只移除 wlan0，bat0 介面保留
         ip link set bat0 down
  start: ip link set bat0 up      → bat0 仍在，seq counter 延續
         batctl if add wlan0
```

### 6.2 OGM Sequence 驗證

```
Before stop:      seq 1,941,681,141
After 1st start:  seq   773,671,580  ← 首次跳（舊介面殘留）
After 2nd start:  seq   773,671,612  ← +32（連續！✅）
After 3rd start:  seq   773,671,644  ← +32（連續！✅）
```

第 2 次以後的 start，sequence number 連續遞增，sliding window 不重置。

### 6.3 快速連續測試驗證

| Cycle | 舊方法 (ip link del) | 新方法 (batctl if del/add) |
|-------|---------------------|--------------------------|
| 1 | ~21s | 0.0s |
| 2 | ~21s | 0.0s |
| 3 | ~21s | 0.0s |
| 4 | ~21s | 0.0s |
| 5 | ~21s | 0.0s |

### 6.4 10-cycle 最終驗證

用持續 ping（interval=0.2s）精確測量 10 個 cycle 的 gap：

```
Gap  1:  5.9s    (= stop 等待 5s + recovery ~0.9s)
Gap  2:  6.1s
Gap  3:  5.9s
Gap  4:  5.9s
Gap  5:  6.1s
Gap  6:  5.9s
Gap  7:  5.9s
Gap  8:  5.9s
Gap  9:  5.9s
Gap 10:  6.1s
```

**10 個 cycle 完全穩定，recovery ≈ 1.0s，無劣化。**

### 6.5 OGM Interval Sweep（新方法）

| OGM (ms) | cyc1 | cyc2 | cyc3 | cyc4 | cyc5 | avg |
|----------|------|------|------|------|------|-----|
| 200 | 0.0 | 0.0 | 0.0 | 0.0 | 0.0 | **0.0s** |
| 500 | 0.0 | 0.0 | 0.0 | 0.0 | 0.0 | **0.0s** |
| 700 | 0.0 | 0.0 | 0.0 | 0.0 | 0.0 | **0.0s** |
| 1000 | 0.0 | 0.0 | 0.0 | 0.0 | 0.0 | **0.0s** |

**新方法讓 OGM interval 對 recovery 完全無影響。** 因為路由一直存在，不需要重新發現。

---

## 7. 結果摘要

### 7.1 改善幅度

| 指標 | 改善前（舊方法） | 改善後（新方法） | 倍數 |
|------|--------------|--------------|------|
| 單次 recovery | 1.3 ~ 1.7s | **< 1s** | ~1.5x |
| 連續 recovery (Run 2+) | 10.8 ~ 21.5s | **< 1s** | **>20x** |
| 連續穩定性 | 劣化（10 次後 >20s） | **穩定（10 次仍 <1s）** | ∞ |
| OGM interval 敏感度 | 有（Run 1 受影響） | **無** | — |

### 7.2 實作方式

修改 `mesh_rejoin.sh`（已部署到各 drone）：

```bash
# stop（保留 bat0 介面，只移除 wlan0）
batctl -m bat0 if del wlan0
ip link set bat0 down

# start（重新加入 wlan0，seq counter 延續）
ip link set bat0 up
batctl -m bat0 if add wlan0
```

---

## 8. 實驗過程中的錯誤與修正

本實驗經歷多次假說→驗證→推翻的迭代，以下記錄重要的方法論修正：

### 8.1 Phase 6 根因分析錯誤

| 項目 | 原假說 | 修正後 |
|------|-------|-------|
| 轉送機制 | TQ < 160 時丟棄封包 | batman-adv 沒有 TQ 最低閾值，有路由即轉送 |
| hop_penalty 效果 | penalty=5 可將 Run 2+ 從 10.7s → <0.2s | hop_penalty 對 recovery 無影響 |
| 瓶頸 | TQ 爬升速度 | originator table 路由建立延遲 |

**原因**：Phase 6 分析基於 pcap 時間軸推斷因果關係，但沒有直接驗證「TQ < 160 時封包是否被丟棄」。Phase 8 透過即時監控 originator table 修正了這個錯誤。

### 8.2 hop_penalty_test.sh 測試設計問題

| 問題 | 影響 | 修正 |
|------|------|------|
| Python 陣列展開缺逗號 | 平均值計算 crash | 改用 `IFS=,` 展開 |
| Recovery 公式假設不正確 | SSH 延遲導致計算偏差 | 改用 `max_gap - WAIT_STOP` |
| 測試間隔過長（~40s） | 無法觸發劣化，所有 run 像 Run 1 | 縮短間隔至 3s 後重現 |

### 8.3 Phase 7 方法比較問題

`compare_plan.md` 描述 `batman_setup.sh stop` 會斷開 IBSS，但實際 `stop` 模式不碰 IBSS（斷 IBSS 在 `cleanup` 模式）。因此方法 A 和方法 B 做的事幾乎一樣，「兩種方法無差異」是 trivial 的結論。

---

## 9. 待研究事項

| 項目 | 優先級 | 說明 |
|------|-------|------|
| TC-2 穩定性 | 高 | 目的地節點 rejoin 時有 MESH_DOWN 的情況（3/5 cycle 失敗） |
| batman-adv 版本差異 | 中 | drone-15 是 2025.4，drone-11/16 是 2024.2，行為可能不同 |
| 多節點拓樸 | 中 | 目前只測 3-node single path，需要驗證多路徑場景 |

---

## 10. 附錄：環境資訊

| 節點 | 管理 IP | batman IP | wlan0 MAC | bat0 MAC | batman-adv | kernel |
|------|---------|----------|-----------|----------|------------|--------|
| drone-15 | 10.101.129.15 | 10.0.0.15 | 2c:cf:67:de:47:e4 | 02:00:00:00:00:0f | 2025.4 | 6.18.9 |
| drone-11 | 10.101.129.11 | 10.0.0.11 | e4:5f:01:f4:a2:40 | 02:00:00:00:00:0b | 2024.2 | 6.12.62 |
| drone-16 | 10.101.129.16 | 10.0.0.16 | 2c:cf:67:de:45:74 | 02:00:00:00:00:10 | 2024.2 | 6.12.62 |

### 工具與腳本

| 腳本 | 用途 |
|------|------|
| `batman_setup.sh` | 完整 IBSS + batman 建置（setup/cleanup/stop/start） |
| `mesh_rejoin.sh` v2 | **最終解法** — 用 `batctl if del/add` 保留 seq counter |
| `hop_penalty_test.sh` | hop_penalty 自動化掃描測試 |
| `tc1_test_runner.py` | Phase 3-5 自動化測試腳本 |
| `single_path_rejoin/` | Phase 7 方法比較測試工具組 |
