# Mesh 節點重新加入測試 — Single Path

> Ref: [20260319_mesh_node_rejoin_test_plan.md](./20260319_mesh_node_rejoin_test_plan.md) §1 單一路徑

## 測試目的
評估 Mesh 網路在節點 **離開（Leave）與重新加入（Join）** 時：
- 路由收斂速度
- 資料流恢復能力
- OGM interval 對整體效能的影響

### Recovery 定義

```
T1 (stop)           T_batman_up (bat0 ready)    T3 (ping success)
     |                       |                           |
     |←── stop ── 5s ── start ──→|←── mesh convergence ──→|
     |                       |                           |
     |                       |←─ Batman Recovery ────────→|
     |                       |    (T3 - T_batman_up)      |
```

- **Batman Recovery** = T3 − T_batman_up：bat0 就緒到 ping 恢復（唯一衡量指標）
- TQ 不作為衡量指標（與 ping 結果不一致）

---

## 測試拓樸

```
Drone 15 ——→ Drone 11 ——→ Drone 16
(A)          (B)          (C)
10.0.0.15    10.0.0.11    10.0.0.16
```

| Role | Hostname | Batman IP | Mgmt IP |
|------|----------|-----------|---------|
| A (source) | drone-15 | 10.0.0.15 | 10.101.129.15 |
| B (relay) | drone-11 | 10.0.0.11 | 10.101.129.11 |
| C (sink) | drone-16 | 10.0.0.16 | 10.101.129.16 |

---

## Pre-test

```bash
# 1. 確認 mesh 連通
for ip in 10.0.0.15 10.0.0.11 10.0.0.16; do
  ping -c 2 -W 1 $ip && echo "$ip OK" || echo "$ip FAIL"
done

# 2. 確認 batman neighbor
ssh 10.101.129.15 "sudo batctl o"
ssh 10.101.129.11 "sudo batctl o"
ssh 10.101.129.16 "sudo batctl o"

# 3. 設定 OGM interval（所有節點一致）
for mgmt in 10.101.129.15 10.101.129.11 10.101.129.16; do
  ssh $mgmt "sudo batctl it 200"
done
```

---

## TC-1：中繼節點離開與重加入（B = drone-11）

ref. 原始規劃 §1 情境 1

### 步驟

| # | 動作 | 指令 | 記錄 |
|---|------|------|------|
| 1 | drone-16 啟動 iperf server | `ssh 10.101.129.16 "iperf3 -s -D"` | |
| 2 | drone-15 啟動 iperf client | `ssh 10.101.129.15 "iperf3 -c 10.0.0.16 -t 0 -i 1" &` | baseline throughput |
| 3 | 確認路由走 drone-11 | `ssh 10.101.129.15 "sudo batctl o \| grep 10.0.0.16"` | nexthop = drone-11 |
| 4 | **移除 drone-11** | `date +%s.%N; ssh 10.101.129.11 "sudo /home/k200/scripts/batman_setup.sh cleanup"` | **T1** |
| 5 | 監控 iperf 中斷 | 觀察 iperf 輸出 | 中斷時刻 |
| 6 | **重啟 drone-11** | `date +%s.%N; ssh 10.101.129.11 "sudo /home/k200/scripts/batman_setup.sh"` | **T2**（指令發出） |
| 6b | 設定 OGM interval | `ssh 10.101.129.11 "sudo batctl it 200"` | ⚠️ 必須執行 |
| 6c | 記錄 bat0 就緒時間 | `date +%s.%N`（SSH 回傳後立即記錄） | **T_batman_up** |
| 7 | 監控 ping 恢復 | `ping -D -O -i 0.5 -W 1 10.0.0.16` | **T3** |

### 時間戳記錄方式

```bash
# 步驟 6+6c 合併執行，確保 T_batman_up 精確
T2=$(date +%s.%N)
ssh 10.101.129.11 "sudo /home/k200/scripts/batman_setup.sh && sudo batctl it 200"
T_batman_up=$(date +%s.%N)
echo "T2=$T2  T_batman_up=$T_batman_up  script_duration=$(( ${T_batman_up%%.*} - ${T2%%.*} ))s"
```

### 觀察重點
- 路由是否快速重建
- 資料流是否自動恢復
- Batman recovery (T3 - T_batman_up) 與 OGM 的關係

### Pass Criteria
| 指標 | 門檻 | 備註 |
|------|------|------|
| Total rejoin time (T3-T2) | 參考值 | 包含 script 執行時間 |
| **Batman recovery (T3-T_batman_up)** | < 3 秒 | OGM 實際影響範圍 |
| Throughput 恢復 | > baseline 90% | |

### 結果紀錄（v3：stop/start + tcpdump + fixed MAC）

**TC-1（中繼節點 drone-11 rejoin）：**

| OGM (ms) | Batman Recovery (Run 1) | Batman Recovery (Avg Run 2+) | n (Run 2+) |
|----------|------------------------|-----------------------------|------------|
| 200 | **1.34s** | **10.77s** | 9 |
| 500 | **7.20s** | **10.64s** | 9 |
| 700 | **7.70s** | **10.87s** | 8 |
| 1000 | **~3.6-4.2s** ¹ | **16.7s** ² | 1 ² |

> ¹ OGM=1000ms Run 1 數據來自 Run 3/5/7/9（ping 時機問題，部分 Run 的 Run 1 數據遺失）
> ² OGM=1000ms Run 2+ 僅 1 筆有效數據（16.7s），樣本不足

**Raw data**: `scripts/tc1_raw_data_v3.csv`（34 筆）

#### 關鍵發現（tcpdump 分析）

**TC-1（中繼節點 rejoin）：**
- `batman_setup.sh start`：~0.3s ✅ 已優化
- ARP resolution：~1.4s ✅ 非瓶頸
- **Route convergence：~10s** ← 真正瓶頸（stale route 清除）
- Run 1 vs Run 2+：首次測試 mesh 已穩定（1.3s），後續測試需等 stale route 過期（10.7s）
- OGM 差異：只在 Run 1 顯著（200ms=1.3s vs 700ms=7.7s）

**TC-2（目的地節點 rejoin）：**
- Recovery ~30s（固定 MAC、ARP flush 都無效）
- 瓶頸：目的地節點 rejoin 需要更長的路由重建時間
- 推測：batman 的 originator 對目的地的 route 需要更長的 TTL timeout

> ⚠️ **關鍵發現**：`batman_setup.sh cleanup + setup` 會將 OGM interval 重設為預設值 1000ms。
> 測試時必須在 rejoin 後立即執行 `sudo batctl it <interval>`。

---

## TC-2：終端節點離開與重加入（C = drone-16）

ref. 原始規劃 §1 情境 2

### 步驟

| # | 動作 | 指令 | 記錄 |
|---|------|------|------|
| 1 | drone-16 啟動 iperf server | `ssh 10.101.129.16 "iperf3 -s -D"` | |
| 2 | drone-15 啟動 iperf client | `ssh 10.101.129.15 "iperf3 -c 10.0.0.16 -t 0 -i 1" &` | baseline throughput |
| 3 | **移除 drone-16** | `date +%s.%N; ssh 10.101.129.16 "sudo /home/k200/scripts/batman_setup.sh cleanup"` | **T1** |
| 4 | 確認 iperf 中斷 | 觀察 iperf 輸出 | |
| 5 | **重啟 drone-16** | `date +%s.%N; ssh 10.101.129.16 "sudo /home/k200/scripts/batman_setup.sh"` | **T2** |
| 5b | 設定 OGM interval | `ssh 10.101.129.16 "sudo batctl it 200"` | ⚠️ 必須執行 |
| 6 | 重啟 iperf server | `ssh 10.101.129.16 "iperf3 -s -D"` | |
| 7 | 重啟 iperf client | `ssh 10.101.129.15 "iperf3 -c 10.0.0.16 -t 0" &` | |
| 8 | 監控 ping/iperf 恢復 | `ping -D -O -i 0.5 -W 1 10.0.0.16` | **T3** |

### 觀察重點
- Session 是否中斷
- TCP 是否自動重連
- Mesh routing 恢復速度

### Pass Criteria
| 指標 | 門檻 |
|------|------|
| Mesh route recovery (T3-T2) | < 3 秒 |
| iperf TCP reconnect | 成功自動重連 |

### 結果紀錄

| OGM (ms) | T1 (leave) | T2 (rejoin) | T3 (recover) | Recovery (T3-T2) | TCP Reconnect | Remark |
|----------|------------|-------------|--------------|------------------|---------------|--------|
| 200 | 1774234785.04 | 1774234801.45 | 1774234844.25 | **~43s** | 成功 | bat0 MAC 變更導致 ARP 快取失效 |
| 500 | | | | | | |
| 700 | | | | | | |
| 1000 | | | | | | |

> ⚠️ **TC-2 恢復較慢原因**：`batman_setup.sh` 重建 bat0 時產生新 MAC 位址。
> drone-15 的 ARP 快取仍記錄舊 MAC，導致封包無法送達，直到 ARP 過期重新解析（~30s）。

---

## ⚙️ OGM Interval 設定

ref. 原始規劃 §測試參數

```bash
# 設定單一節點
ssh <mgmt_ip> "sudo batctl it <ms>"

# 設定全部節點
for mgmt in 10.101.129.15 10.101.129.11 10.101.129.16; do
  ssh $mgmt "sudo batctl it <ms>"
done
```

| OGM Interval | 特性 |
|-------------|------|
| 200 ms | 收斂快，但控制封包多 |
| 500 ms | 平衡 |
| 700 ms | 偏省資源 |
| 1000 ms | 收斂慢但 overhead 低 |

---

## 📊 Routing 變化紀錄表

ref. 原始規劃 §評估指標

| time | event | OGM (ms) | throughput | TQ | nexthop |
|------|------|----------|-----------|----|---------|
| t1 | node B (drone-11) leave | 200 | ↓ 0 | - | 無 |
| t2 | node B (drone-11) join | 200 | recovering | ↑ 從 0 恢復 | drone-11 |
| t3 | route recovered | 200 | 11.5 Mbits/s | 168+ | drone-11 |

### 實際觀測紀錄（OGM=200ms）

**TC-1 (drone-11 rejoin) v3:**
- `batman_setup.sh start`：~0.3s（stop/start 方法）
- ARP resolution：~1.4s（非瓶頸）
- ICMP 回覆恢復：ARP 後再等 ~5s（TQ 收斂）
- Batman recovery (T3-T_batman_up)：Run 1 = 1.4s / Run 2+ = 10.5s
- OGM 影響：只在 Run 1 顯著（200ms=1.4s vs 700ms=7.7s）

**TC-2 (drone-16 rejoin):**
- iperf 中斷: leave 後 ~4s
- ping 恢復: rejoin 後 ~43s
- 問題: bat0 新 MAC 導致 ARP 快取失效，需等待 ARP 過期（~30s）

---

## 🔧 改進方向

### 瓶頸分解（v3 實測，stop/start + fixed MAC）

```
TC-1 Batman Recovery ~10.7s（Run 2+）
├── batman_setup.sh start    ~0.3s  ✅ 已優化
├── ARP resolution           ~1.4s  ✅ 非瓶頸
└── Route convergence        ~9s    ← 真正瓶頸
    ├── 其他節點清除 stale route（OGM timeout）
    └── 新 OGM 建立路由

TC-2 Batman Recovery ~30s
├── 以上所有                    ~10s
└── 目的地 route 重建           ~20s  ← TC-2 特有的額外瓶頸
```

### 已完成的改進

| 方案 | 狀態 | 效果 |
|------|------|------|
| stop/start 方法 | ✅ | script 從 6s → 0.3s |
| 固定 bat0 MAC | ✅ | TC-1/TC-2 無顯著改善（瓶頸不在 ARP） |
| ARP flush on stop | ❌ 無效 | TC-2 仍 ~30s |

### 待研究的改進方向

| 方案 | 預期效果 | 說明 |
|------|---------|------|
| 縮短 OGM originator TTL | 可能有效 | 其他節點更快清除 stale route |
| stop 前降低 TQ 宣告 | 待研究 | 讓其他節點主動切換路由 |
| 避免 ip link del bat0 | 待研究 | 改用 `batctl if del/add`，保留 bat0 介面 |

---

## 工具指令速查

```bash
# 即時監控路由
watch -n 1 "sudo batctl o"

# TQ 值
sudo batctl o | awk '{print $1, $2, "TQ="$4}'

# ⚠️ rejoin 後必須確認 OGM interval（batman_setup.sh 會重設為 1000ms）
sudo batctl it

# 測量 hop 延遲
for ip in 10.0.0.11 10.0.0.16; do
  echo -n "$ip: "; ping -c 5 -q $ip | tail -1
done

# 取時間戳
date +%s.%N

# 用 ping -D -O 監控恢復（含時間戳 + 逾時訊息）
ping -D -O -i 0.5 -W 1 10.0.0.16

# 檢查 ARP 快取
ip neigh show dev bat0

# 停止 iperf
for mgmt in 10.101.129.15 10.101.129.11 10.101.129.16; do
  ssh $mgmt "pkill iperf3"
done

# 清理所有節點
for mgmt in 10.101.129.15 10.101.129.11 10.101.129.16; do
  ssh $mgmt "sudo /home/k200/scripts/batman_setup.sh cleanup"
done
```
