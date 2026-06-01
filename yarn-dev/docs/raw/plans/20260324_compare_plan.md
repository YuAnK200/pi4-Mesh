# 方法比較測試計畫

## 目的
用 tcpdump 證據證明 `batman_setup.sh` 和 `mesh_rejoin.sh` 的差異，找出 recovery 時間不同的根本原因。

## 測試方法

### 測試條件（兩者一致）

| 項目 | 設定 |
|------|------|
| 拓樸 | drone-15 → drone-11 → drone-16 |
| OGM interval | 200ms |
| hop_penalty | 30 |
| ping interval | 0.2s |
| baseline wait | 5s |
| stop wait | 5s |
| recovery wait | 12s |
| 每種方法 | 3 runs |

### 操作流程（每 run）

```
1. 啟動 tcpdump（drone-15 wlan0 + bat0）
2. 啟動 ping（drone-15 → drone-16）
3. 等 5s baseline
4. 執行 stop
5. 等 5s
6. 執行 start
7. 等 12s recovery
8. 停止 tcpdump
9. 收集 log + pcap
```

### 兩種方法的 stop/start 差異

**A. batman_setup.sh：**
```
stop: ip link del bat0 → iw ibss leave → ip link set wlan0 down
start: ip link set wlan0 up → iw ibss join → ip link add bat0 → batctl if add wlan0
```

**B. mesh_rejoin.sh：**
```
stop: ip link del bat0（wlan0 不動）
start: ip link add bat0 → batctl if add wlan0
```

### 收集的證據

| 證據 | 來源 | 用途 |
|------|------|------|
| wlan0 OGM pcap | drone-15 wlan0 | 確認 OGM 何時停止/恢復 |
| bat0 ICMP pcap | drone-15 bat0 | 確認 ICMP 何時中斷/恢復 |
| ping log | drone-15 | 計算 recovery time |

### 分析方法

對每個 pcap：

1. **OGM 分析**：找出 d11 OGM = 0 的時間段（stop → start）
2. **ICMP 分析**：找出 request 無 reply 的時間段
3. **對比**：兩種方法的 OGM 中斷時間和 ICMP 中斷時間是否一致

### 預期結果

| 方法 | OGM 中斷 | ICMP 中斷 | Recovery |
|------|---------|----------|----------|
| batman_setup.sh | ~6s | ~10s | ~10s |
| mesh_rejoin.sh | ~5s | ~5-7s | ~1.5s |

**關鍵差異**：batman_setup.sh 的 start 會重建 wlan0/IBSS，
在 OGM 恢復後還需要額外時間讓 IBSS beacon 同步，
而 mesh_rejoin.sh 的 wlan0 保持運作，OGM 恢復後立即可用。

### 輸出

1. 兩組 pcap 檔案
2. 原始 ping log
3. 文字報告（含 OGM 和 ICMP 時間軸對比）
