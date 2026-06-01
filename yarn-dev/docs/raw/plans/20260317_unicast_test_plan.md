# Mesh Network Unicast 效能測試計畫

> 日期：2026-03-17
> 參考文件：20260317_unicast_multicast_plan.md

---

## 🚀 快速開始

### 1. 確認網路環境
```bash
# 確認所有 Drone 可連線
ssh 10.101.129.15 "hostname"
ssh 10.101.129.11 "hostname"
ssh 10.101.129.10 "hostname"
ssh 10.101.129.5 "hostname"
ssh 10.101.129.16 "hostname"

# 確認 batman-adv mesh 正常
ssh 10.101.129.15 "sudo batctl -m bat0 o"
```

### 2. 執行單 Link 診斷 (建議先做)
```bash
cd /home/k200/workspace/yarn/sdr-telemetry/scripts
./link_diagnostic_10x.sh
```
- 耗時：~80 分鐘
- 目的：確認每個 link 正常，找出瓶頸

### 3. 執行完整 Multi-hop 測試
```bash
cd /home/k200/workspace/yarn/sdr-telemetry/scripts
nohup ./unicast_iperf_test_v3.sh --category all --iterations 10 > results/nohup.log 2>&1 &
```
- 耗時：~3 小時

---

## 🎯 測試目標

針對線性多跳 Mesh 網路拓樸，系統性測試 **Unicast** 在不同 hop 數下的 TCP / UDP 效能表現。

---

## 📐 測試拓樸

```
Drone 15 → Drone 11 → Drone 16 → Drone 5 → Drone 10
```

| Hop 數 | Source | Destination | Batman IP (10.0.0.x) | 路徑                          |
|--------|--------|-------------|---------------------|-------------------------------|
| 1 hop  | 15     | 11          | 10.0.0.15 → 10.0.0.11 | 15 → 11                      |
| 2 hop  | 15     | 16          | 10.0.0.15 → 10.0.0.16 | 15 → 11 → 16                 |
| 3 hop  | 15     | 5           | 10.0.0.15 → 10.0.0.5  | 15 → 11 → 16 → 5             |
| 4 hop  | 15     | 10          | 10.0.0.15 → 10.0.0.10 | 15 → 11 → 16 → 5 → 10       |

> **IP 位址對照表**
> - Drone 15: Management=10.101.129.15, Batman=10.0.0.15
> - Drone 11: Management=10.101.129.11, Batman=10.0.0.11
> - Drone 16: Management=10.101.129.16, Batman=10.0.0.16
> - Drone 5:  Management=10.101.129.5,  Batman=10.0.0.5
> - Drone 10: Management=10.101.129.10, Batman=10.0.0.10
> 
> **注意**：每次測試重複 10 次並取平均值

---

## 🧪 單 Link 診斷測試

### 目的
診斷 4-hop 路徑中哪個 link 是瓶頸。

### 測試拓樸

| Link | Source | Destination | Batman IP |
|------|--------|-------------|-----------|
| 1    | 15     | 11          | 10.0.0.15 → 10.0.0.11 |
| 2    | 11     | 16          | 10.0.0.11 → 10.0.0.16 |
| 3    | 16     | 5           | 10.0.0.16 → 10.0.0.5 |
| 4    | 5      | 10          | 10.0.0.5 → 10.0.0.10 |

### 執行命令

```bash
# 單次測試 (快速驗證)
./scripts/link_diagnostic.sh

# 完整測試 (10 次重複)
./scripts/link_diagnostic_10x.sh

# 查看結果
./scripts/unicast_iperf_test_v3.sh --status
```

### 預估時間
- 單次：~5 分鐘
- 10 次：~80 分鐘

---

## 🛠 測試工具

- **iperf3**（TCP / UDP 吞吐量、jitter、loss）
- **ping**（RTT、packet loss）

---

## 🧪 測試項目

共分三大類，每類皆針對 **1 ~ 4 hop** 分別執行：

### (A) TCP 測試

| 測試編號 | Hop | 方法 | iperf3 指令（Client 端）                        | 目的             |
|----------|-----|------|------------------------------------------------|------------------|
| T-1-1    | 1   | TCP  | `iperf3 -c <dst_ip> -t 30`                    | 最大 TCP 吞吐量  |
| T-1-2    | 2   | TCP  | `iperf3 -c <dst_ip> -t 30`                    | 最大 TCP 吞吐量  |
| T-1-3    | 3   | TCP  | `iperf3 -c <dst_ip> -t 30`                    | 最大 TCP 吞吐量  |
| T-1-4    | 4   | TCP  | `iperf3 -c <dst_ip> -t 30`                    | 最大 TCP 吞吐量  |

> **說明**：TCP 不需指定頻寬，由 TCP congestion control 自動決定最大吞吐量。

---

### (B) UDP 最大速率測試（`-b 0`）

| 測試編號 | Hop | 方法     | iperf3 指令（Client 端）                          | 目的                   |
|----------|-----|----------|--------------------------------------------------|------------------------|
| U-0-1    | 1   | UDP -b 0 | `iperf3 -c <dst_ip> -u -b 0 -t 30`              | UDP 最大速率 + loss 觀察 |
| U-0-2    | 2   | UDP -b 0 | `iperf3 -c <dst_ip> -u -b 0 -t 30`              | UDP 最大速率 + loss 觀察 |
| U-0-3    | 3   | UDP -b 0 | `iperf3 -c <dst_ip> -u -b 0 -t 30`              | UDP 最大速率 + loss 觀察 |
| U-0-4    | 4   | UDP -b 0 | `iperf3 -c <dst_ip> -u -b 0 -t 30`              | UDP 最大速率 + loss 觀察 |

> **說明**：`-b 0` 代表不限速，用以觀察 Mesh 網路的 UDP 最大承載能力與丟包率。

---

### (C) UDP 定速測試（2 / 5 / 10 / 25 Mbps）

| 測試編號 | Hop | Bandwidth | iperf3 指令（Client 端）                              |
|----------|-----|-----------|------------------------------------------------------|
| U-2-1    | 1   | 2 Mbps    | `iperf3 -c <dst_ip> -u -b 2M -t 30`                |
| U-2-2    | 2   | 2 Mbps    | `iperf3 -c <dst_ip> -u -b 2M -t 30`                |
| U-2-3    | 3   | 2 Mbps    | `iperf3 -c <dst_ip> -u -b 2M -t 30`                |
| U-2-4    | 4   | 2 Mbps    | `iperf3 -c <dst_ip> -u -b 2M -t 30`                |
| U-5-1    | 1   | 5 Mbps    | `iperf3 -c <dst_ip> -u -b 5M -t 30`                |
| U-5-2    | 2   | 5 Mbps    | `iperf3 -c <dst_ip> -u -b 5M -t 30`                |
| U-5-3    | 3   | 5 Mbps    | `iperf3 -c <dst_ip> -u -b 5M -t 30`                |
| U-5-4    | 4   | 5 Mbps    | `iperf3 -c <dst_ip> -u -b 5M -t 30`                |
| U-10-1   | 1   | 10 Mbps   | `iperf3 -c <dst_ip> -u -b 10M -t 30`               |
| U-10-2   | 2   | 10 Mbps   | `iperf3 -c <dst_ip> -u -b 10M -t 30`               |
| U-10-3   | 3   | 10 Mbps   | `iperf3 -c <dst_ip> -u -b 10M -t 30`               |
| U-10-4   | 4   | 10 Mbps   | `iperf3 -c <dst_ip> -u -b 10M -t 30`               |
| U-25-1   | 1   | 25 Mbps   | `iperf3 -c <dst_ip> -u -b 25M -t 30`               |
| U-25-2   | 2   | 25 Mbps   | `iperf3 -c <dst_ip> -u -b 25M -t 30`               |
| U-25-3   | 3   | 25 Mbps   | `iperf3 -c <dst_ip> -u -b 25M -t 30`               |
| U-25-4   | 4   | 25 Mbps   | `iperf3 -c <dst_ip> -u -b 25M -t 30`               |

---

### (D) Ping 測試

| 測試編號 | Hop | 指令                                    | 目的                    |
|----------|-----|-----------------------------------------|-------------------------|
| P-1      | 1   | `ping -c 100 <dst_ip>`                 | RTT + Packet Loss       |
| P-2      | 2   | `ping -c 100 <dst_ip>`                 | RTT + Packet Loss       |
| P-3      | 3   | `ping -c 100 <dst_ip>`                 | RTT + Packet Loss       |
| P-4      | 4   | `ping -c 100 <dst_ip>`                 | RTT + Packet Loss       |

---

## 📊 測試矩陣總覽

| 測試方法      | Bandwidth 設定         | 每組 Hop 數 | 小計   |
|---------------|------------------------|-------------|--------|
| TCP           | 最大吞吐量（自動）      | 4           | 4 筆   |
| UDP `-b 0`   | 不限速                  | 4           | 4 筆   |
| UDP 2 Mbps   | 2M                     | 4           | 4 筆   |
| UDP 5 Mbps   | 5M                     | 4           | 4 筆   |
| UDP 10 Mbps  | 10M                    | 4           | 4 筆   |
| UDP 25 Mbps  | 25M                    | 4           | 4 筆   |
| Ping          | N/A                    | 4           | 4 筆   |
| **合計**      |                        |             | **28 筆** |

---

## 📝 輸出格式

### Unicast 測試結果表 (10 次平均)

新拓撲：**15 → 11 → 16 → 5 → 10**

| 測試編號 | Hop | Src | Dst | Type | Bandwidth | Throughput (Mbps) | Loss (%) | Jitter (ms) | RTT avg (ms) |
|----------|-----|-----|-----|------|-----------|-------------------|----------|-------------|--------------|
| P-1      | 1   | 15  | 11  | Ping | N/A       | N/A               | 0.00     | N/A         | 4.29         |
| P-2      | 2   | 15  | 16  | Ping | N/A       | N/A               | 0.00     | N/A         | 6.89         |
| P-3      | 3   | 15  | 5   | Ping | N/A       | N/A               | 0.00     | N/A         | 8.74         |
| P-4      | 4   | 15  | 10  | Ping | N/A       | N/A               | 0.00     | N/A         | 12.10        |
| T-1-1    | 1   | 15  | 11  | TCP  | max       | 44.36             | N/A      | N/A         | N/A          |
| T-1-2    | 2   | 15  | 16  | TCP  | max       | 30.04             | N/A      | N/A         | N/A          |
| T-1-3    | 3   | 15  | 5   | TCP  | max       | 19.14             | N/A      | N/A         | N/A          |
| T-1-4    | 4   | 15  | 10  | TCP  | max       | 13.31             | N/A      | N/A         | N/A          |
| U-0-1    | 1   | 15  | 11  | UDP  | -b 0      | 75.39             | 0.00     | 0.112       | N/A          |
| U-0-2    | 2   | 15  | 16  | UDP  | -b 0      | 30.12             | 3.63     | 0.169       | N/A          |
| U-0-3    | 3   | 15  | 5   | UDP  | -b 0      | 20.24             | 0.00     | 0.258       | N/A          |
| U-0-4    | 4   | 15  | 10  | UDP  | -b 0      | 19.08             | 0.00     | 0.218       | N/A          |
| U-2-1    | 1   | 15  | 11  | UDP  | 2M        | 2.00              | 0.00     | 0.028       | N/A          |
| U-2-2    | 2   | 15  | 16  | UDP  | 2M        | 2.00              | 0.00     | 0.067       | N/A          |
| U-2-3    | 3   | 15  | 5   | UDP  | 2M        | 2.00              | 0.00     | 0.057       | N/A          |
| U-2-4    | 4   | 15  | 10  | UDP  | 2M        | 2.00              | 0.00     | 0.082       | N/A          |
| U-5-1    | 1   | 15  | 11  | UDP  | 5M        | 5.00              | 0.00     | 0.013       | N/A          |
| U-5-2    | 2   | 15  | 16  | UDP  | 5M        | 5.00              | 0.00     | 0.031       | N/A          |
| U-5-3    | 3   | 15  | 5   | UDP  | 5M        | 5.00              | 0.00     | 0.051       | N/A          |
| U-5-4    | 4   | 15  | 10  | UDP  | 5M        | 5.00              | 0.00     | 0.341       | N/A          |
| U-10-1   | 1   | 15  | 11  | UDP  | 10M       | 10.00             | 0.00     | 0.008       | N/A          |
| U-10-2   | 2   | 15  | 16  | UDP  | 10M       | 10.00             | 0.00     | 0.416       | N/A          |
| U-10-3   | 3   | 15  | 5   | UDP  | 10M       | 10.00             | 0.00     | 0.991       | N/A          |
| U-10-4   | 4   | 15  | 10  | UDP  | 10M       | 10.00             | 0.00     | 1.290       | N/A          |
| U-25-1   | 1   | 15  | 11  | UDP  | 25M       | 25.00             | 0.00     | 0.362       | N/A          |
| U-25-2   | 2   | 15  | 16  | UDP  | 25M       | 25.00             | 0.00     | 0.597       | N/A          |
| U-25-3   | 3   | 15  | 5   | UDP  | 25M       | 20.58             | 0.00     | 0.231       | N/A          |
| U-25-4   | 4   | 15  | 10  | UDP  | 25M       | 18.52             | 0.00     | 0.397       | N/A          |

> 測試時間：2026-03-18 21:05 ~ 2026-03-19 01:30
> 每次測試持續 30 秒，重複 10 次取平均值
> 原始數據：scripts/results/unicast_v3_20260318_210550/
> 每次測試重複 10 次並取平均值
> 原始數據：scripts/results/unicast_v3_20260317_220131/

---

## 🔍 分析重點

### 1. Hop 數 vs Throughput
- TCP 最大吞吐量：1-hop=44.36Mbps → 4-hop=13.31Mbps（衰減 70%）
- UDP -b 0 最大速率：1-hop=75.39Mbps → 4-hop=19.08Mbps（衰減 75%）
- UDP 定速（2/5/10/25M）在 4-hop 時維持穩定傳輸，無明顯丟包

### 2. Hop 數 vs Latency
- RTT 隨 hop 數線性增長：1-hop=4.29ms → 4-hop=12.10ms
- Jitter 在高 hop 數時略增：
  - 5Mbps: 1-hop=0.013ms → 4-hop=0.341ms
  - 10Mbps: 1-hop=0.008ms → 4-hop=1.290ms
  - 25Mbps: 1-hop=0.362ms → 4-hop=0.397ms

### 3. TCP vs UDP 比較
- 1-hop 時 UDP -b 0 吞吐量高於 TCP（約 70% 差異）
- 4-hop 時兩者接近（UDP: 19.08Mbps, TCP: 13.31Mbps）
- UDP 在所有 hop 數下皆無丟包（除了 UDP -b 0 在 2-hop 有 3.63%）

### 4. 新拓撲優勢
- 將 drone-10（TX 瓶頸）放在最後一 hop，只接收不發射
- 避免舊拓撲中 10→5 方向的 22Mbps 瓶頸
- 4-hop TCP 效能從舊 8.11Mbps 提升至 13.31Mbps（提升 64%）

### 5. 結論
- 即時影像傳輸建議使用 10Mbps 以下，可確保穩定傳輸
- 4-hop 網路可支援約 13-19 Mbps 吞吐量

---

## 📋 測試執行 Checklist

### 前置作業
- [x] 確認所有 Drone 節點（15, 11, 10, 5, 16）已開機並加入 Mesh 網路
- [x] 確認各節點 IP 位址（Batman: 10.0.0.x, Management: 10.101.129.x）
- [x] 確認 iperf3 已安裝於所有節點
- [x] 在各 Destination 節點啟動 iperf3 server：`iperf3 -s -D`

### 測試執行順序

#### Step 1：Ping 測試（P-1 ~ P-4）10 次平均
- [x] P-1：Drone 15 → Drone 11（1 hop）- RTT: 4.30ms, Loss: 0%
- [x] P-2：Drone 15 → Drone 10（2 hop）- RTT: 6.93ms, Loss: 0%
- [x] P-3：Drone 15 → Drone 5（3 hop）- RTT: 9.74ms, Loss: 0%
- [x] P-4：Drone 15 → Drone 16（4 hop）- RTT: 11.17ms, Loss: 0%

#### Step 2：TCP 測試（T-1-1 ~ T-1-4）10 次平均
- [x] T-1-1：1 hop TCP - 24.97 Mbps
- [x] T-1-2：2 hop TCP - 14.34 Mbps
- [x] T-1-3：3 hop TCP - 9.80 Mbps
- [x] T-1-4：4 hop TCP - 8.11 Mbps

#### Step 3：UDP `-b 0` 測試（U-0-1 ~ U-0-4）10 次平均
- [x] U-0-1：1 hop UDP -b 0 - 29.54 Mbps (0% loss)
- [x] U-0-2：2 hop UDP -b 0 - 14.31 Mbps (0% loss)
- [x] U-0-3：3 hop UDP -b 0 - 10.07 Mbps (0% loss)
- [x] U-0-4：4 hop UDP -b 0 - 8.38 Mbps (21.82% loss)

#### Step 4：UDP 定速測試（U-2/5/10/25-1 ~ U-2/5/10/25-4）10 次平均
- [x] UDP 2 Mbps：U-2-1 ~ U-2-4 - 2.00 Mbps (0% loss)
- [x] UDP 5 Mbps：U-5-1 ~ U-5-4 - 5.00 Mbps (0% loss)
- [x] UDP 10 Mbps：U-10-1 ~ U-10-4 - 8.40-10.00 Mbps (11.64% loss at hop 4)
- [x] UDP 25 Mbps：U-25-1 ~ U-25-4 - 7.64-24.34 Mbps (14.81% loss at hop 4)

### 結果收集
- [x] 將所有測試結果填入上方 Unicast 測試結果表
- [x] 每次測試重複 10 次並取平均值
- [x] 原始數據儲存於 scripts/results/unicast_v3_20260318_210550/

---

## 📊 新拓撲單 Link 診斷 (2026-03-18)

| Link | Path | Ping | TCP | UDP 5M |
|------|------|------|-----|--------|
| 1 | 15→11 | 3.58ms | 44.13 Mbps | 0% loss |
| 2 | 11→16 | - | 58.8 Mbps | - |
| 3 | 16→5 | - | 44.5 Mbps | - |
| 4 | 5→10 | - | 42.5 Mbps | - |

> 新拓撲將 drone-10 放在最後，避免 TX 瓶頸影響測試結果

---

## 📌 備註

### 測試腳本

| 腳本 | 用途 |
|------|------|
| `scripts/unicast_iperf_test_v3.sh` | 完整 Multi-hop 測試 |
| `scripts/link_diagnostic_10x.sh` | 單 Link 診斷測試 |
| `scripts/link_diagnostic.sh` | 單 Link 快速測試 |

### 執行選項

```bash
# Multi-hop 測試 (分開執行)
./unicast_iperf_test_v3.sh --category ping    # Ping
./unicast_iperf_test_v3.sh --category tcp     # TCP
./unicast_iperf_test_v3.sh --category udp_0   # UDP -b 0
./unicast_iperf_test_v3.sh --category udp_2   # UDP 2Mbps
./unicast_iperf_test_v3.sh --category udp_5   # UDP 5Mbps
./unicast_iperf_test_v3.sh --category udp_10  # UDP 10Mbps
./unicast_iperf_test_v3.sh --category udp_25  # UDP 25Mbps
./unicast_iperf_test_v3.sh --category all     # 全部執行

# 查看進度
./unicast_iperf_test_v3.sh --status
```

### 常見問題

**Q: 如何查看測試進度？**
```bash
tail -f scripts/results/unicast_v3_*/test.log
ls scripts/results/unicast_v3_*/
```

**Q:測試中斷怎麼辦？**
```bash
# 檢查是否還在運行
ps aux | grep unicast_iperf_test

# 重新執行
./unicast_iperf_test_v3.sh --category all
```

---

## 📊 歷史測試結果

### 2026-03-18 單 Link 診斷 (10 次平均)

| Link | Path | Ping RTT | TCP | UDP 5M | UDP 10M |
|------|------|----------|-----|--------|---------|
| 1 | 15→11 | 3.57 ms | 24.45 Mbps* | 5.00 Mbps (0%) | 10.00 Mbps (0%) |
| 2 | 11→10 | 3.44 ms | 41.35 Mbps | 5.00 Mbps (0%) | 10.00 Mbps (0%) |
| 3 | 10→5 | 3.64 ms | 37.96 Mbps | 5.00 Mbps (0%) | 10.00 Mbps (0%) |
| 4 | 5→16 | 2.53 ms | 47.64 Mbps | 5.00 Mbps (0%) | 10.00 Mbps (0%) |

> * Link 1 重新測試時僅 ~3 Mbps，懷疑有硬體或干擾問題，需進一步診斷

---

- 每次測試持續時間建議 **30 秒**（`-t 30`）
- 測試間建議間隔 **5~10 秒**，確保網路狀態穩定
- 如遇異常結果，重複執行該測試 **至少 3 次**取平均值
- 建議使用 `--json` 參數輸出 JSON 格式方便後續分析：`iperf3 -c <dst_ip> -u -b 10M -t 30 --json`
