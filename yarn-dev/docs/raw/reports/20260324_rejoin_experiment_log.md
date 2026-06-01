# Mesh Node Rejoin 實驗紀錄

> 日期：2026-03-23 ~ 2026-03-24
> 測試環境：Drone 15 → Drone 11 → Drone 16（single path, 2 hops）

---

## 實驗時間軸

### Phase 1：初次測量（2026-03-23）
- 使用 `cleanup` + `setup` 方法
- OGM interval 初始設定錯誤（只設了 drone-15，其他為 default 1000ms）
- Recovery ~27s（TC-1 OGM=200ms，實際 1000ms）
- 修正後 OGM=200ms：Recovery ~11s

### Phase 2：修正 OGM + 多次測量（2026-03-23）
- 確認所有節點 OGM 正確
- TC-1 OGM=200ms 重測：3.1s（首次），後續 ~16s
- 結論：首次測量與後續差異大

### Phase 3：自動化測試（2026-03-23）
- 寫 `tc1_test_runner.py`，每 OGM 跑 10 次
- v1：偵測邏輯有問題（awk 欄位解析錯誤）
- v2：修正偵測，cleanup+setup 方法
- **結果**：
  - OGM=200ms：Run1=3.2s, Avg(2+)=12.6s
  - OGM=500ms：Run1=9.4s, Avg(2+)=12.9s
  - OGM=700ms：Run1=8.9s, Avg(2+)=13.0s
- **Raw data**：`scripts/tc1_raw_data.csv`（29 筆）

### Phase 4：定義 Recovery + stop/start 方法（2026-03-24）
- 用戶指出 Recovery 應從 `bat0 ready` 開始算，而非 `指令發出`
- 改用 `stop`/`start` 方法（保留 IBSS，只重建 bat0）
- script 執行時間從 6s → 0.3s
- v3：加入 tcpdump 監控（bat0 + wlan0 雙介面）
- **結果**：
  - OGM=200ms：Run1=1.3s, Avg(2+)=10.8s
  - OGM=500ms：Run1=7.2s, Avg(2+)=10.6s
  - OGM=700ms：Run1=7.7s, Avg(2+)=10.9s
- **Raw data**：`scripts/tc1_raw_data_v3.csv`（30 筆）
- **Pcaps**：`scripts/pcaps/`（60 個 pcap 檔案）

### Phase 5：固定 bat0 MAC + OGM=1000ms 補完（2026-03-24）
- 修改 `batman_setup.sh`，使用 `02:00:00:00:00:{drone-id}`
- 驗證：stop/start 後 MAC 保持不變 ✅
- **TC-1 結果**：與 Phase 4 一致（Run 2+ ~10.8s），固定 MAC 無影響
- **TC-2 結果**：~30.8s（固定 MAC、ARP flush 都無效）
- **OGM=1000ms 補完**：Run 1 ~3.6-4.2s，Run 2+ 僅 1 筆 16.7s
- **結論**：瓶頸不在 ARP，而在 batman originator TTL（stale route ~10s）

### Phase 6：技術分析 + pcap 根因分析（2026-03-24）
- 分析文件提供的 batman-adv Recovery 機制
- 確認目前環境：BATMAN_IV, hop_penalty=30, DAT=enabled
- **用 pcap 證據找到根本原因**（見下方詳細分析）

---

## 根因分析：為什麼 Recovery 需要 10 秒？

### 背景：batman-adv 路由機制

```
┌────────┐    OGM     ┌────────┐    OGM     ┌────────┐
│drone-15│ ←──────── │drone-11│ ←──────── │drone-16│
│ A      │           │ B      │           │ C      │
└────────┘           └────────┘           └────────┘
```

batman-adv 使用 **OGM（Originator Message）** 廣播來建立路由：

1. **每個節點定期廣播 OGM**（每 200ms 一次）
2. **鄰居收到 OGM 後，計算 TQ（Transmission Quality）**
   - TQ = 0~255，代表「從自己到該鄰居的鏈路品質」
   - TQ=255：完美鏈路
   - TQ=100：中等
   - TQ=0：不可用
3. **轉送封包時，檢查 TQ**
   - 當 A 要送封包給 C，需經過 B 轉送
   - A 查自己的路由表：到 C 的 nexthop 是 B
   - **B 收到封包後，會檢查自己到 C 的 TQ**
   - 如果 TQ 太低，**B 會丟棄封包，不轉送**

關鍵概念：**封包能否轉送，取決於轉送節點（B）到目的地（C）的 TQ，不是發送端（A）的 TQ。**

### 問題場景：drone-11 離開再回來

```
Before stop:
  drone-15 → drone-11(TQ=255) → drone-16 ✅ 正常轉送

Stop (drone-11 下線):
  drone-15 → ❌ 無法到達 drone-16

After start (drone-11 回來):
  drone-15 → drone-11(TQ=105) → ❌ drone-11 到 drone-16 的 TQ 太低，丟棄封包！
  等待 TQ 爬升...
  drone-15 → drone-11(TQ=166) → drone-16 ✅ 開始轉送
```

### pcap 證據時間軸

```
時間    事件                              證據來源
──────  ────────────────────────────────  ────────────
Sec 3   drone-11 OGM 減少（stop 開始）     wlan0 pcap
Sec 4   drone-11 OGM = 0（完全下線）       wlan0 pcap
Sec 4-8 drone-15 持續送 ICMP request      bat0 pcap
        drone-11 不轉送（下線中）
        drone-16 收不到任何封包            d16 bat0 pcap

Sec 8.6 ARP 解析成功（02:00:00:00:00:10） bat0 pcap
Sec 9.2 drone-11 回來，收到 ICMP request  d11 wlan0 pcap
        但 TQ=105（太低），**丟棄不轉送**  ← 關鍵！
Sec 9.7 同上，request 再次被丟棄          d11 wlan0 pcap
                                              d16 bat0 pcap（仍無封包）

Sec 10.2 TQ 爬升到 ~166                   TQ monitor
Sec 10.2 drone-11 開始轉送 request        d11 wlan0 pcap
Sec 10.2 drone-16 收到 request + 回覆     d16 bat0 pcap
Sec 10.7 雙向穩定                         所有 pcap
```

### 根因結論

**10 秒 Recovery 的組成：**

```
0s    T_batman_up（bat0 就緒）
0-4s  OGM 交換，TQ 從 0 開始爬升
4-6s  TQ 達到 ~100（路由存在但不能轉送）
6-8s  TQ 達到 ~150（接近閾值）
8s    TQ 達到 ~166（超過閾值，開始轉送） ← Recovery
```

**瓶頸不是路由建立（route exists from sec ~6），而是 TQ 達到轉送閾值（~150-160）。**

### 這解釋了 Run 1 vs Run 2+ 的差異

| 情境 | Stop 前 TQ | Stop 後 TQ 恢復 | Recovery |
|------|-----------|----------------|----------|
| Run 1（mesh 剛穩定） | 255 | 255（幾乎沒降） | ~1.5s |
| Run 2+（mesh 有殘留） | ~190 | 從 0 重新爬升到 160+ | ~10s |

Run 1 時，mesh 剛穩定，drone-11 的 OGM sequence number 還在有效範圍內，
TQ 幾乎沒有下降。Run 2+ 時，前一次測試的 OGM sequence 已經過期，
需要從頭建立，TQ 從 0 開始爬。

### 改善方向（基於根因）

| 方案 | 原理 | 難度 | 結果 |
|------|------|------|------|
| 降低 hop_penalty (30→5) | TQ 下降更慢，更快達到轉送閾值 | 低 | ✅ **Run 2+ 從 10.7s → <0.2s** |
| 降低 TQ forwarding threshold | 讓 TQ ~100 就能轉送 | 中（需改 kernel source） | 未測 |
| stop 前發送低 TQ 的 OGM | 讓其他節點主動降低 TQ，而非等 timeout | 中 | 未測 |
| 保留 OGM sequence number | stop/start 不重置 sequence，TQ 不從 0 開始 | 中（改 script） | 未測 |

#### hop_penalty=5 實驗結果

```
hop_penalty=30（原本）:
  Run 1:  1.3s
  Run 2+: 10.7s ← 瓶頸

hop_penalty=5（調整後）:
  Run 1:  1.4s
  Run 2+: <0.2s ← 幾乎無縫切換！
```

**原理**：hop_penalty 減少後，轉送節點的 TQ 衰減變小。
轉送節點到目的地的 TQ 不會從 ~190 降到 ~7，而是從 ~190 降到 ~150+。
150 已超過轉送閾值（~150），所以封包不被丟棄。

**實施方式**：
```bash
# 在所有節點上設定
sudo batctl -m bat0 hop_penalty 5
# 或加到 batman_setup.sh 的 start/setup 指令中
```

---

## Phase 7：方法比較測試（2026-03-25）

用 `scripts/single_path_rejoin/` 工具測試兩種方法：
- 方法 A：`batman_setup.sh stop/start`（完整 IBSS 重建）
- 方法 B：`mesh_rejoin.sh stop/start`（只動 bat0）

#### 結果（10 runs 驗證）

| 方法 | Avg | Min | Max | n |
|------|-----|-----|-----|---|
| A (batman_setup.sh) | **1.66s** | 1.62s | 1.74s | 5 |
| B (mesh_rejoin.sh) | **1.60s** | 1.43s | 1.77s | 5 |

#### pcap 證據

兩種方法的 OGM 行為完全一致：
- d11 OGM silent: 都是 5s
- d11 OGM resume: 都在 sec 11
- d11 OGM rate（恢復後 2s）: 都是 19-20/s
- ICMP gap: 都 "no significant gap"

#### 結論

**兩種方法沒有顯著差異。** Recovery ~1.6s 不受 stop/start 方法影響。
Phase 4 的 10.7s 是 mesh 狀態問題（連續快速測試導致劣化），不是方法問題。

之前的 10.7s 可能原因：
1. 連續快速測試導致 mesh 狀態累積劣化
2. OGM interval 在 rejoin 後被重設為 1000ms（未正確設定）
3. TC filter 累積的 drop 計數影響判斷

---

## Phase 8：hop_penalty 測試 + 根因修正（2026-03-25）

### 目的

用 `scripts/hop_penalty_test.sh` 系統化測試 hop_penalty=5,10,15,20,25,30 對 recovery 的影響。

### hop_penalty_test.sh 問題修正

1. **Python 平均值 bug**：`vals = [1.6 1.6 1.6]` 少逗號 → 改用 `IFS=,` 展開陣列
2. **Recovery 計算公式錯誤**：原本用 `gap_start + WAIT_STOP + 0.3` 估算 T_batman_up，SSH 延遲導致偏差 → 改用 `max_gap - WAIT_STOP`

### 測試結果

所有 penalty 值的 recovery 都在 1.5~1.8s，**無法區分差異**：

```
penalty   run1     run2     run3     avg
5         1.7     1.9     1.7     1.8
10        1.7     1.7     1.7     1.7
15        1.7     1.7     1.9     1.8
20        1.7     1.7     2.0     1.8
25        1.7     1.7     1.7     1.7
30        1.7     1.7     1.9     1.8
```

**原因**：測試間隔太長（~40s），mesh 有充分時間穩定，每次都像 Run 1。

### 關鍵發現：快速連續測試重現劣化

縮短測試間隔（3s）後成功重現 Phase 4 的長 recovery：

```
hop_penalty=30, 間隔 3s:
  Run 1:  1.7s
  Run 2:  21.5s  ← 劣化！
  Run 3:  21.0s
  Run 4:  22.5s
  Run 5:  21.0s

hop_penalty=5, 間隔 3s:
  Run 1:  19.5s  ← 前一輪殘留效應
  Run 2:  21.0s
  Run 3:  21.0s
  Run 4:  22.5s
  Run 5:  21.0s
```

**hop_penalty=5 在快速連續測試下也無效。** 這推翻了 Phase 6 的 `hop_penalty=5 → Run 2+ <0.2s` 結論。

### Phase 6 根因分析修正

Phase 6 結論「TQ 太低丟棄封包」**有誤**。新的證據：

1. **batman-adv 沒有 TQ 最低轉送閾值**。只要 originator table 中有路由（TQ>0），就會轉送。
   - 實測：drone-11 到 drone-16 TQ=26 時，ping 已通
   - 實測：drone-16 到 drone-11 TQ=9 時，reply 已回

2. **OGM seq 跳轉不影響轉送**，只影響 sliding window TQ 計算速度。
   - Phase 4 pcap 證實 seq 跳轉（5.5 億 → 33 億），但 OGM TQ=255（發送端的 TQ）
   - 接收端重算的 TQ 從 9 開始爬，但路由存在即可轉送

3. **真正的瓶頸：originator table 路由建立延遲**
   - 單次測試（mesh 穩定）：drone-11 start 後 T+1s 即有到 drone-16 的路由
   - 連續測試（mesh 劣化）：drone-11 start 後 **T+15s 才出現路由**

### drone-11 originator table 時間軸對比

| | 單次（mesh 穩定後 30s+） | 連續（間隔 3s） |
|---|---|---|
| T+0.5s | ❌ no route | ❌ no route |
| T+1s | ✅ TQ=26 | ❌ no route |
| T+5s | TQ=110 | ❌ no route |
| T+10s | TQ=143 | ❌ no route |
| T+15s | TQ=147 | ✅ 開始出現 |
| T+20s | — | TQ=39 |
| T+25s | — | TQ=96 |

### 環境差異記錄

| 項目 | Phase 4 (2026-03-24) | Phase 8 (2026-03-25) |
|------|---------------------|---------------------|
| drone-15 batman-adv | 未記錄（可能 2024.x） | **2025.4** (kernel 6.18.9) |
| drone-11 batman-adv | 2024.2 | 2024.2（未變） |
| drone-16 batman-adv | 2024.2 | 2024.2（未變） |
| drone-15 bat0 MAC | 隨機 | 固定 02:00:00:00:00:0f |
| drone-11 bat0 MAC | 隨機（Phase 4）→ 固定（Phase 5） | 固定 02:00:00:00:00:0b |
| mesh 節點數 | 5+（d10, d11, d15, d16, 神秘節點, 00:c0:ca:b9:6b:ed） | 同 |

### Phase 7 補充說明

Phase 7 `compare_plan.md` 描述方法 A（batman_setup.sh）的 stop 會 `iw ibss leave + wlan0 down`，但**實際 `batman_setup.sh stop` 不斷 IBSS**（只刪 bat0）。斷 IBSS 的邏輯在 `cleanup` 模式，Phase 7 實際測試用的是 `stop`，所以方法 A 和方法 B 做的事幾乎一樣，結果相同是預期的。

### 待進一步研究

1. ~~為什麼連續 stop/start 會導致路由建立延遲 15s+？~~ → **已找到原因：OGM sequence 跳躍**
2. **解法實作**：避免 `ip link del bat0`，改用 `batctl if del/add wlan0` 保留 sequence counter
3. TC-2（目的地節點 rejoin）為什麼比 TC-1 慢 3x？
4. drone-15 升級到 batman-adv 2025.4 是否改變了行為？

---

## Phase 9：快速連續測試劣化的根因（2026-03-25）

### 問題

- 長間隔測試（30s+）：recovery ~1.6s
- 快速連續測試（3s 間隔）：recovery ~21s，甚至 mesh 完全壞掉（0 ping success）

### 證據：OGM sequence number 跳躍

從 `/tmp/fast_cycle.pcap` 分析 drone-11 的 OGM sequence number：

```
sec 0.0:  seq=1297046619
sec 0.0:  seq=2972338898  ← jump +1,675,292,279！
sec 5.1:  seq=480407478   ← jump -2,491,931,445！
```

每次 stop/start 後，sequence number 跳躍 **十億級**。

### 原因

```
ip link del bat0  →  batman-adv 介面被摧毀，sequence counter 重置
ip link add bat0  →  新介面的 sequence counter 從隨機值開始
```

接收端（drone-15）收到 sequence 跳了十億的 OGM：
- 認為這是全新的 originator（不是同一個節點的延續）
- Sliding window 完全重置
- TQ 從 0 開始計算（64 個 OGM 的移動平均）
- 需要 64 × 200ms = 12.8s 才能填滿 window

### 長間隔 vs 快速循環的差異

| | 長間隔（30s+） | 快速循環（3s） |
|---|---|---|
| stop 後 originator table | 有 stale entry（TQ=191） | 有 stale entry（TQ=118, 低） |
| start 後 d16 路由 | 立即可用（~1.6s） | 需要 15-20s 才出現 |
| OGM seq | 只跳一次 | 每次都跳（累積） |
| Sliding window | 重置一次，有時間填滿 | 反覆重置，永遠填不滿 |

### 長間隔為何較快？

長間隔時，stop 後的 stale entry 仍然存在（drone-16 的 OGM 透過 wlan0 廣播）。
start 後，drone-15 的 originator table 中已有到 drone-16 的路由，只需等 drone-11 恢復轉送即可。
所以 recovery ≈ drone-11 的 batman 收斂時間（~1.6s），而非完整的 sliding window 填滿時間（~13s）。

### originator table 時間軸（快速循環）

```
Cycle 1 start 後:
  +3s: 只有 d11 (TQ=12)，d16 不在    ← sliding window 未填滿
  +5s: d11 (TQ=110)，d16 仍不在       ← 還在填 window

Cycle 2 start 後:
  +2s: d16 終於出現 (TQ=15)           ← window 開始有值
  +5s: d16 (TQ=64)，緩慢爬升

Cycle 3 stop 後:
  d11 (TQ=118), d16 (TQ=68)           ← TQ 沒有完全重設（前一輪的值）
```

### 解法

避免 `ip link del bat0`，改用 `batctl if del/add wlan0`：

```bash
# stop（保留 bat0，只移除 wlan0）
batctl if del wlan0
ip link set bat0 down

# start（重新加入 wlan0）
ip link set bat0 up
batctl if add wlan0
```

這樣 bat0 介面保持存在，sequence counter 不重置，sliding window 保留。

---

## Phase 10：v2 script 實作 + 驗證（2026-03-25）

### 修改

`mesh_rejoin.sh` v2 改用 `batctl if del/add wlan0` 而非 `ip link del bat0`：

- stop：`batctl if del wlan0` + `ip link set bat0 down`（保留 bat0 介面）
- start：`batctl if add wlan0` + `ip link set bat0 up`

### OGM sequence 驗證

```
Before stop:     seq 1941681141
After 1st start: seq 773671580  ← 首次跳（之前 test 殘留）
After 2nd start: seq 773671612  ← +32（連續！）
After 3rd start: seq 773671644  ← +32（連續！）
```

2nd/3rd start sequence 連續，sliding window 不重置。

### 快速循環測試（3s 間隔，乾淨初始化）

| Cycle | Old script (ip link del) | v2 script (batctl if del/add) |
|-------|------------------------|------------------------------|
| 1 | ~21s | **0.0s** |
| 2 | ~21s | **0.0s** |
| 3 | ~21s | **0.0s** |
| 4 | ~21s | **0.0s** |
| 5 | ~21s | **0.0s** |

### OGM interval sweep（v2 script，5 cycles each）

| OGM (ms) | cyc1 | cyc2 | cyc3 | cyc4 | cyc5 | avg |
|----------|------|------|------|------|------|-----|
| 200 | 0.0 | 0.0 | 0.0 | 0.0 | 0.0 | **0.0s** |
| 500 | 0.0 | 0.0 | 0.0 | 0.0 | 0.0 | **0.0s** |
| 700 | 0.0 | 0.0 | 0.0 | 0.0 | 0.0 | **0.0s** |
| 1000 | 0.0 | 0.0 | 0.0 | 0.0 | 0.0 | **0.0s** |

**v2 script 讓 OGM interval 變得無關緊要。** Route 一直存在，不需要重新發現。

### TC-2（目的地節點 rejoin，v2 script）

| Cycle | Recovery | 狀態 |
|-------|----------|------|
| 1 | 0.0s | ✅ |
| 2 | MESH_DOWN | ❌ mesh 劣化 |
| 3 | 0.0s | ✅ |
| 4 | MESH_DOWN | ❌ |
| 5 | MESH_DOWN | ❌ |

TC-2 比 TC-1 不穩定。可能原因：
- 目的地節點停機時，其他節點的路由表受影響更大
- drone-16 的 batman-adv 版本（2025.4）與 drone-11（2024.2）不同，行為可能不同
- 需要更多診斷（originator table 監控 + pcap）

### 環境修正

3-node 拓樸的 TC filter 需要獨立設定（不能用 5-node 的 mesh_tc_filter.sh）：
- drone-15：封鎖 d16, d5, d10, local
- drone-11：不封鎖（relay 節點）
- drone-16：封鎖 d15, d5, d10, local

---

## 數據檔案索引

| 檔案 | 說明 |
|------|------|
| `scripts/tc1_raw_data.csv` | Phase 3 原始數據（29 筆，cleanup/setup 方法） |
| `scripts/tc1_raw_data_v3.csv` | Phase 4-5 原始數據（34 筆，stop/start + fixed MAC） |
| `scripts/pcaps/tc1_{ogm}_{run}_{iface}.pcap` | Phase 4-5 的封包紀錄（59 個） |
| `scripts/evidence/drone15_wlan0_ogm.pcap` | **根因分析**：drone-15 wlan0 OGM |
| `scripts/evidence/drone15_bat0_arp_icmp.pcap` | **根因分析**：drone-15 bat0 ARP/ICMP |
| `scripts/evidence/drone16_bat0.pcap` | **根因分析**：drone-16 bat0（證實 request 消失） |
| `scripts/evidence/drone11_wlan0_forwarding.pcap` | **根因分析**：drone-11 wlan0（證實不轉送） |
| `scripts/tc1_test_runner.py` | 自動化測試腳本（v3） |
| `docs/20260323_rejoin_single_path.md` | 完整測試計畫與結果 |
| `docs/20260324_compare_plan.md` | Phase 7 方法比較測試計畫 |
| `scripts/hop_penalty_test.sh` | Phase 8 hop_penalty 自動化測試腳本 |
| `/tmp/hp_test_results.csv` | Phase 8 hop_penalty 測試結果（drone-15 上） |
| `scripts/single_path_rejoin/` | Phase 7 完整測試工具（8 個 script） |
| `/tmp/single_path_rejoin/` | Phase 7 pcap + ping log（10 個 pcap） |
| `/tmp/fast_cycle.pcap` | Phase 9 快速循環 OGM sequence 證據 |
| `/tmp/orig_monitor.log` | Phase 9 originator table 監控記錄 |
| `/tmp/fast_v2_*.log` | Phase 10 v2 script 快速循環 ping log |
| `/tmp/v2_clean_*.log` | Phase 10 乾淨初始化快速循環 ping log |
| `/tmp/ogm_*.log` | Phase 10 OGM interval sweep ping log |
| `scripts/mesh_rejoin.sh` | v2 script（batctl if del/add） |
| `{drone}/scripts/batman_setup.sh.bak` | 原始 batman_setup.sh 備份 |
