# TC-1 Extended：跳數對重新加入時間的影響 — 測試規劃文件

**測試腳本**：`tc1_hop_count_157_156_150_154_153.py`  
**建立日期**：2026-04-13  
**測試版本**：TC-1 Extended

---

## 1. 測試目的

驗證 B.A.T.M.A.N. mesh 網路中，**節點跳數（hop count）對 rejoin 恢復時間的影響**。  
當中繼節點 B 斷開後重新加入網路，路由重新收斂的延遲應隨跳數增加而線性增長——因為每多一跳，OGM（Originator Message）就需要再傳播一個週期。

---

## 2. 測試假設（Hypothesis）

> **Convergence 延遲與跳數成正比**：  
> `convergence_s = T_first_recv − T_first_ogm_from_B` 應隨 hop2 → hop3 → hop4 遞增，  
> 因為每個額外跳數都需要至少一個額外的 OGM 傳播週期才能建立端對端路由。

---

## 3. 網路拓撲

```
A(157) ──→ B(156) ──→ 150 ──→ 154 ──→ 153
 sender     relay       2-hop   3-hop   4-hop
           [block]    OGM捕捉
```

| 節點名稱     | 管理 IP（mgmt）      | BAT IP        | 角色               |
|--------------|----------------------|---------------|--------------------|
| drone-157    | 10.101.129.157       | 10.0.0.157    | 發送端 A（sender） |
| drone-156    | 10.101.129.156       | 10.0.0.156    | 中繼 B（block 目標）|
| drone-150    | 10.101.129.150       | 10.0.0.150    | 2-hop 目的地 / OGM 捕捉節點 |
| drone-154    | 10.101.129.154       | 10.0.0.154    | 3-hop 目的地       |
| drone-153    | 10.101.129.153       | 10.0.0.153    | 4-hop 目的地       |

**B 的 wlan0 MAC**：`2c:cf:67:d6:2d:b1`（用於 tcpdump 過濾 OGM）

---

## 4. UDP 流量設計

三條並行 UDP 探測流，由 A(157) 同時發送至不同跳數的目的地：

| 流標籤 | 跳數 | 路徑            | 目的地 UDP Port |
|--------|------|-----------------|----------------|
| hop2   | 2    | 157 → 156 → 150 | 9991           |
| hop3   | 3    | 157 → 156 → 150 → 154 | 9992    |
| hop4   | 4    | 157 → 156 → 150 → 154 → 153 | 9993 |

- **探測間隔**：50 ms（遠低於最小 OGM 週期 200 ms，確保能捕捉到首個恢復封包）

---

## 5. 測試模式

### 5.1 Cold Rejoin（預設：`--clear`）

B 解除封鎖前，A 及所有目的地節點執行 `batctl if del/add wlan0`，清空 originator table。  
→ 模擬最惡劣情境：所有節點忘記舊路由，從頭重建。

### 5.2 Warm Rejoin（`--no-clear`）

A 及目的地節點保留原有 originator table（可能含過期路由）。  
→ 模擬 B 短暫斷線後重新出現，其他節點仍持有舊路由資訊的情境。

---

## 6. 測試參數

| 參數                   | 值                       | 說明                             |
|------------------------|--------------------------|----------------------------------|
| OGM 測試值（ms）       | 1000, 700, 500, 200      | 控制路由收斂速度                 |
| 每個 OGM 執行次數      | 10                       | 統計平均值                       |
| UDP 探測間隔（ms）     | 50                       | 封包間隔，用於偵測斷線與恢復     |
| 基線流量時間（s）      | 3                        | Block 前先建立穩定流量           |
| 中斷持續時間（s）      | 5                        | B 保持封鎖狀態                   |
| 最長恢復等待（s）      | 15                       | 等待最遠流（hop4）恢復的超時時間 |
| 恢復後額外等待（s）    | 3                        | 收集尾端封包                     |
| 每次執行間穩定時間（s）| 12                       | 讓 mesh 回到穩定狀態             |

---

## 7. 測試流程（每次執行）

```
1. full_cleanup()                  清除舊進程與暫存檔
2. 驗證 OGM 值 (batctl it)
3. 取得初始 traceroute (bat0)
4. 啟動 tcpdump @ drone-150       捕捉 B 的 OGM（wlan0，ether proto 0x4305）
5. 啟動 UDP receivers             drone-150 / drone-154 / drone-153
6. 啟動 UDP senders               drone-157 → 三個目的地（並行）
   ↓ 等待 3s 基線流量
7. BLOCK B                        T1 = time.time()
   sudo batctl if del wlan0
   sudo iw dev wlan0 ibss leave
   sudo ip link set wlan0 down
   ↓ 等待 5s
8. [--clear 模式] 清空 originator tables（A + 150 + 154 + 153）
9. UNBLOCK B                      T2 = time.time()
   sudo ip link set wlan0 up
   sudo iw dev wlan0 ibss join batman-net 5745
   sudo batctl if add wlan0
10. 輪詢 hop4(153) 是否恢復（最長 15s）
11. 等待 3s 後收集完整資料
12. 停止 UDP probes 及 tcpdump
13. 下載 pcap 與 recv log 至 controller
14. 解析並記錄指標
15. full_cleanup()
16. 等待 12s（穩定化）
```

---

## 8. 量測指標（Metrics）

| 指標                      | 計算方式                                     | 說明                                          |
|---------------------------|----------------------------------------------|-----------------------------------------------|
| `T1_block`                | 執行封鎖指令時的 Unix timestamp              | B 被封鎖的時刻                                |
| `T2_unblock`              | 執行解封指令時的 Unix timestamp              | B 重新上線的時刻                              |
| `T_first_ogm_from_B`      | pcap 中最大間隔後的首個 OGM timestamp        | B 重新加入後，drone-150 首次收到 B 的 OGM    |
| `hopN_t_first_recv`       | recv log 中最大間隔後的首個封包 timestamp    | 各目的地恢復接收 UDP 的時刻                   |
| `hopN_total_rejoin_s`     | `T_first_recv − T2_unblock`                  | 端對端恢復延遲（含路由收斂與佇列延遲）        |
| `hopN_convergence_s`      | `T_first_recv − T_first_ogm_from_B`          | 路由傳播延遲（B 發出 OGM 到目的地恢復的時差）|
| `hopN_lost_pkts`          | recv log 中序號跳空的數量                    | 中斷期間遺失的 UDP 封包數                     |

> **注意**：hop2 的 `convergence_s` 最可靠（T_first_ogm 與 T_first_recv 都在 drone-150 時鐘上）。  
> hop3 / hop4 的 convergence_s 為跨節點時鐘估計值，存在偏差。

---

## 9. 異常/失敗條件

| 異常標籤                        | 觸發條件                                                          |
|---------------------------------|-------------------------------------------------------------------|
| `no_ogm_detected`               | pcap 中找不到 B 的 OGM（或最大間隔 < 2 × OGM 週期）             |
| `{flow}_stale_ogm({n}s)`        | `convergence_s` 絕對值 > 60s（OGM pcap 可能來自上一次測試）     |
| `{flow}_no_data`                | recv log 資料不足（< 10 筆）或找不到 > 1s 的斷線間隔           |
| `{flow}_timeout`                | hop4 在 15s 內未恢復                                              |
| `exception:{msg}`               | 任何 SSH 或解析例外                                               |

---

## 10. 輸出結果

| 輸出檔案                                   | 格式  | 內容                                 |
|--------------------------------------------|-------|--------------------------------------|
| `tc1_hopcount_{mode}_{timestamp}.csv`      | CSV   | 所有執行的完整指標記錄               |
| `tc1_hopcount_{mode}_pcaps_{timestamp}/`   | 目錄  | 每次執行的 OGM pcap + UDP recv log   |

### CSV 欄位（fieldnames）

```
mode, ogm_ms, run, timestamp, ogm_verified, bat_tr_before, probe_interval_ms,
T1_block, T2_unblock, T_first_ogm_from_B,
hop2_t_first_recv, hop2_total_rejoin_s, hop2_convergence_s, hop2_lost_pkts,
hop3_t_first_recv, hop3_total_rejoin_s, hop3_convergence_s, hop3_lost_pkts,
hop4_t_first_recv, hop4_total_rejoin_s, hop4_convergence_s, hop4_lost_pkts,
anomaly
```

---

## 11. 執行指令

```bash
# 完整測試（cold rejoin，OGM=1000/700/500/200，各10次）
./tc1_hop_count_157_156_150_154_153.py

# Warm rejoin 模式
./tc1_hop_count_157_156_150_154_153.py --no-clear

# 快速驗證（1次，OGM=1000）
./tc1_hop_count_157_156_150_154_153.py --quick

# 自訂 OGM 值與次數
./tc1_hop_count_157_156_150_154_153.py --ogm 500 200 --runs 5

# Warm rejoin + quick
./tc1_hop_count_157_156_150_154_153.py --no-clear --quick
```

---

## 12. 前置條件與環境要求

- [ ] 所有 5 個 drone 節點可透過管理網路（10.101.129.x）SSH 連線（user: `k200`）
- [ ] B.A.T.M.A.N. mesh（bat0）在所有節點上已啟動並穩定
- [ ] A(157) 可透過 bat0 ping 通 150、154、153
- [ ] drone-150 的 wlan0 接收到 B(156) 的 OGM（驗證：`tcpdump -i wlan0 ether proto 0x4305`）
- [ ] `batctl`、`iw`、`tcpdump`、`python3`、`scp` 在所有節點上可用
- [ ] Controller（執行腳本的機器）已安裝 `tcpdump`（用於解析 pcap）
- [ ] SSH 金鑰認證已設定（無密碼 sudo 或對應權限）

---

## 13. 驗收標準

| 指標                   | 預期結果                                                        |
|------------------------|-----------------------------------------------------------------|
| Convergence 趨勢       | `hop2_convergence_s` < `hop3_convergence_s` < `hop4_convergence_s`（每個 OGM 值均成立）|
| Total Rejoin 趨勢      | hop2 ≤ hop3 ≤ hop4（端對端恢復時間隨跳數增加）                |
| OGM 週期影響           | 較小 OGM 週期（如 200ms）應得到更短的 convergence_s            |
| Cold vs Warm           | Cold rejoin 的 total_rejoin_s 應高於 Warm rejoin（更保守的基準）|
| 異常率                 | 正常執行中 `anomaly` 欄位應為空；`TIMEOUT` 次數 < 5%           |

---

## 14. 測試矩陣

| 模式       | OGM (ms) | 執行次數 | 總執行次數 |
|------------|----------|----------|------------|
| clear      | 1000     | 10       | 10         |
| clear      | 700      | 10       | 10         |
| clear      | 500      | 10       | 10         |
| clear      | 200      | 10       | 10         |
| no-clear   | 1000     | 10       | 10         |
| no-clear   | 700      | 10       | 10         |
| no-clear   | 500      | 10       | 10         |
| no-clear   | 200      | 10       | 10         |
| **合計**   |          |          | **80**     |

每次執行耗時約：3 + 5 + 15 + 3 + 12 ≈ **38 秒**  
完整測試總時間估算：80 × 38s ≈ **~51 分鐘**（不含部署與穩定化額外開銷）

---

## 15. 後處理建議

完成後使用 CSV 結果進行分析：

```python
import pandas as pd
import matplotlib.pyplot as plt

df = pd.read_csv("tc1_hopcount_clear_<timestamp>.csv")

# 各 OGM 值下的平均 convergence_s（按 hop 數）
for ogm in [1000, 700, 500, 200]:
    subset = df[df["ogm_ms"] == ogm]
    print(f"OGM={ogm}ms  "
          f"hop2={subset['hop2_convergence_s'].apply(pd.to_numeric, errors='coerce').mean():.3f}s  "
          f"hop3={subset['hop3_convergence_s'].apply(pd.to_numeric, errors='coerce').mean():.3f}s  "
          f"hop4={subset['hop4_convergence_s'].apply(pd.to_numeric, errors='coerce').mean():.3f}s")
```
