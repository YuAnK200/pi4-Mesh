# Multi-Hop SDR Telemetry 效能測試計畫 - 2026-03-13

## 實驗目標

使用 iperf2 multicast 測試 Mesh 網路上所有節點的接收效能，模擬飛控廣播行為。

## 測試方法

### Multicast 原理

- 發送端發送 multicast 封包 (224.0.55.55)
- 網路上所有節點都能收到（類似飛控廣播）
- 每個節點記錄 jitter、loss、bandwidth

### 工具

**接收端 (每個 drone)**:
```bash
# 啟動 multicast server
iperf -s -u -B 224.0.55.55 -i 1 -y C > iperf_mcast.log 2>&1 &
```

**發送端 (local)**:
```bash
# 發送測試流量
iperf -c 224.0.55.55 -u -b <bandwidth> -l <packet_size> -t <duration>
```

## 測試參數

### 封包大小
- 500 bytes (最小遙測封包)
- 1 KB (標準遙測封包)  
- 2 KB (大封包)

### 發送速率
- 100 packets/sec (~400 kbps @ 500B)
- 250 packets/sec (~2 Mbps @ 1KB)
- 500 packets/sec (~8 Mbps @ 2KB)
- 1000 packets/sec (~16 Mbps @ 2KB)

### Hop 數 (路徑長度)
- 1 hop: drone-16 → local (vxlan)
- 2 hops: drone-16 → drone-5 → local
- 3 hops: drone-16 → drone-5 → drone-10 → local
- 4 hops: drone-16 → drone-5 → drone-10 → drone-11 → local

## 網路拓撲

```
                    ┌─────────────┐
                    │   local     │
                    │ 10.0.0.87   │
                    │ (sender)    │
                    └─────────────┘
                         ▲
                         │ vxlan
                         │
┌──────────┐        ┌──────────┐        ┌──────────┐        ┌──────────┐        ┌──────────┐
│ drone-16 │───────▶│ drone-5  │───────▶│ drone-10 │───────▶│ drone-11 │───────▶│ drone-15 │
│10.0.0.16│        │10.0.0.5  │        │10.0.0.10│        │10.0.0.11│        │10.0.0.15│
└──────────┘        └──────────┘        └──────────┘        └──────────┘        └──────────┘
 接收端              接收端              接收端              接收端              接收端
```

## 使用方式

### 1. 啟動所有接收端 (在每個 drone 上)

```bash
# 方式一：使用腳本
./start_iperf_receiver.sh

# 方式二：手動
ssh 10.101.129.5 "iperf -s -u -B 224.0.55.55 -D"
ssh 10.101.129.10 "iperf -s -u -B 224.0.55.55 -D"
ssh 10.101.129.11 "iperf -s -u -B 224.0.55.55 -D"
ssh 10.101.129.16 "iperf -s -u -B 224.0.55.55 -D"
```

### 2. 發送測試流量 (從 local)

```bash
# 測試 1: 500B @ 100 pps
iperf -c 224.0.55.55 -u -b 400k -l 500 -t 30

# 測試 2: 1KB @ 250 pps  
iperf -c 224.0.55.55 -u -b 2M -l 1000 -t 30

# 測試 3: 2KB @ 500 pps
iperf -c 224.0.55.55 -u -b 8M -l 2000 -t 30
```

### 3. 收集結果

```bash
# 從所有節點拉取結果
./fetch_iperf_results.sh
```

## 測試矩陣

| 測試編號 | Hop數 | 封包大小 | 速率 (pps) | 持續時間 |
|----------|-------|----------|------------|----------|
| M1 | 1 | 500B | 100 | 30s |
| M2 | 1 | 1KB | 250 | 30s |
| M3 | 1 | 2KB | 500 | 30s |
| M4 | 1 | 2KB | 1000 | 30s |
| M5 | 2 | 500B | 100 | 30s |
| ... | ... | ... | ... | ... |

## 數據收集

每個節點記錄：
- **Jitter**: 延遲變異 (ms)
- **Packet Loss**: 遺失率 (%)
- **Bandwidth**: 實際傳輸速率 (Mbps)

## 自動化腳本

```bash
# 完整測試流程
./run_multicast_test.sh
```

## 預期結果

| Hop數 | 預期延遲 | 預期遺失率 |
|-------|----------|------------|
| 1 | 1-5 ms | < 1% |
| 2 | 5-15 ms | < 2% |
| 3 | 10-25 ms | < 5% |
| 4 | 15-35 ms | < 10% |

## 總結

- 使用 multicast (224.0.55.55) 測試
- 所有節點同時接收，模擬飛控廣播
- 記錄每個節點的 jitter、loss、bandwidth
- 自動化腳本方便收集數據
