# Single Path Rejoin 測試計畫

## 1. 測試目的

比較兩種 rejoin 方法的 recovery time，用 tcpdump 證據找出根本原因：
- **方法 A**：`batman_setup.sh stop/start`（完整 IBSS 重建）
- **方法 B**：`mesh_rejoin.sh stop/start`（只動 bat0）

## 2. 測試環境

### 2.1 拓樸

```
┌────────┐         ┌────────┐         ┌────────┐
│drone-15│ ──────→ │drone-11│ ──────→ │drone-16│
│  (A)   │  1 hop  │  (B)   │  1 hop  │  (C)   │
│10.0.0.15│        │10.0.0.11│        │10.0.0.16│
└────────┘         └────────┘         └────────┘
     ↑                                     ↑
  ping source                          iperf server
```

### 2.2 強制 2-hop（TC Flower Filter）

已透過 `mesh_tc_filter.sh` 設定：
- drone-15：封鎖 drone-16 的 MAC → 只能透過 drone-11 轉送
- drone-16：封鎖 drone-15 的 MAC → 只能透過 drone-11 轉送

### 2.3 驗證方式

```bash
# 用 batctl traceroute 確認 2-hop
ssh 10.101.129.15 "sudo batctl tr 10.0.0.16"
# 預期輸出:
#  1: e4:5f:01:f4:a2:40 (drone-11)
#  2: 2c:cf:67:de:45:74 (drone-16)
```

## 3. 參數設定

| 參數 | 值 | 說明 |
|------|-----|------|
| OGM interval | 200ms | 所有節點一致 |
| hop_penalty | 30 | 預設值 |
| ping interval | 0.2s | 足夠偵測 ~1s 中斷 |
| baseline wait | 5s | 確認 mesh 穩定 |
| stop wait | 5s | 模擬節點下線 |
| recovery wait | 12s | 等待恢復 |
| 每種方法 | 3 runs | 取平均 |

## 4. 目錄結構

```
scripts/single_path_rejoin/
├── 01_setup_env.sh        # 建立測試環境（設定 OGM、hop_penalty、驗證 2-hop）
├── 02_verify_env.sh       # 驗證環境（ping + traceroute）
├── 03_stop.sh             # stop 方法（參數指定 A 或 B）
├── 04_start.sh            # start 方法（參數指定 A 或 B）
├── 05_run_test.sh         # 執行單次測試（tcpdump + ping + stop/start）
├── 06_analyze.sh          # 分析 pcap + 產生報告
└── run_all.sh             # 自動執行全部測試 + 分析
```

## 5. 實驗步驟

### Step 1：建立環境

```bash
./01_setup_env.sh
```

動作：
1. 在所有節點設定 `batctl it 200`
2. 在所有節點設定 `batctl hop_penalty 30`
3. 執行 `batctl tr 10.0.0.16` 確認 2-hop
4. 執行 `ping -c 3 10.0.0.16` 確認連通

### Step 2：驗證環境

```bash
./02_verify_env.sh
```

動作：
1. 檢查 TC filter 是否生效
2. 檢查 batman traceroute 是否 2-hop
3. 檢查 ping 是否 0% loss
4. 檢查 OGM interval 是否正確

### Step 3：執行測試

```bash
# 測試方法 A（batman_setup.sh）
./05_run_test.sh --method A --runs 3

# 測試方法 B（mesh_rejoin.sh）
./05_run_test.sh --method B --runs 3
```

每次測試動作：
1. 啟動 tcpdump（drone-15 wlan0 + bat0）
2. 啟動 ping（drone-15 → drone-16）
3. 等 5s baseline
4. 執行 stop
5. 等 5s
6. 執行 start
7. 等 12s recovery
8. 停止 tcpdump
9. 收集 pcap + ping log

### Step 4：分析

```bash
./06_analyze.sh
```

動作：
1. 解析 wlan0 pcap → OGM 時間軸
2. 解析 bat0 pcap → ICMP 時間軸
3. 解析 ping log → recovery time
4. 產生對比報告

### Step 5：或一次完成

```bash
./run_all.sh
```

自動執行 Step 1-4。

## 6. 證據收集

| 檔案 | 內容 | 用途 |
|------|------|------|
| `{method}_wlan0.pcap` | OGM + ARP 封包 | 證明 OGM 何時停止/恢復 |
| `{method}_bat0.pcap` | ICMP 封包 | 證明 ICMP 何時中斷/恢復 |
| `{method}_ping.log` | ping 成功/失敗記錄 | 計算 recovery time |

## 7. 預期結果

| 方法 | OGM 中斷 | ICMP 中斷 | Recovery |
|------|---------|----------|----------|
| A (batman_setup.sh) | ~5s | ~10s | ~10s |
| B (mesh_rejoin.sh) | ~5s | ~5-7s | ~1.5s |

差異原因：
- 方法 A 的 start 會重建 wlan0/IBSS，需要額外 ~4s 讓 IBSS beacon 同步
- 方法 B 的 wlan0 保持運作，OGM 恢復後立即可用

## 8. 用到的現有 script

| Script | 用途 |
|--------|------|
| `mesh_tc_filter.sh` | 建立 TC filter 強制 2-hop |
| `mesh_rejoin.sh` | 方法 B 的 stop/start |
| `batman_setup.sh` | 方法 A 的 stop/start + 初始環境建置 |
