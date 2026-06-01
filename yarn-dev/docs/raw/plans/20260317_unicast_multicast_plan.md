# Mesh Network 效能測試規格

## 🎯 任務描述
本測試針對 Mesh 網路進行效能評估，測試拓樸如下：
- Drone 15 → Drone 11 → Drone 10 → Drone 5 → Drone 16

此為線性多跳拓樸，最多 4 hops。

---

## 📌 測試目標

測試分為兩大類：

1. **Unicast 測試**
2. **Multicast 測試（模擬飛控）**

---

# 🧪 1️⃣ Unicast 測試

## 🔹 測試路徑（依 hop 數）

| Hop 數 | 路徑 |
|--------|------|
| 1 hop  | 15 → 11 |
| 2 hop  | 15 → 10 |
| 3 hop  | 15 → 5 |
| 4 hop  | 15 → 16 |

---

## 🔹 測試工具

- iperf / iperf3
- ping

---

## 🔹 測試項目

### (A) TCP 測試

每個 hop 測試以下頻寬：

- 2 Mbps（720p）
- 10 Mbps（1080p）
- 25 Mbps（4K）
- 最大吞吐量（不限速）

---

### (B) UDP 測試

每個 hop 測試：

- 2 Mbps
- 10 Mbps
- 25 Mbps
- 最大速率（觀察 loss）

---

### (C) Ping 測試

每條路徑需測量：

- RTT（min / avg / max）
- Packet Loss

---

## 🔹 輸出格式（Unicast）

| Hop | Src | Dst | Type | Bandwidth | Throughput | Loss (%) | Jitter | Latency |
|-----|-----|-----|------|-----------|------------|----------|--------|---------|

---

## 🔹 分析重點

- Hop 增加對 throughput 影響
- Hop 增加對 latency 影響
- 是否出現 bottleneck

---

# 📡 2️⃣ Multicast 測試

## 🔹 測試情境

Drone 15 同時發送至多個節點：
- Drone 15 → (11, 10, 5, 16)

---

## 🔹 測試工具

- iperf UDP（模擬 multicast）
- 或自訂 UDP traffic（Python / socket）

---

## 🔹 測試參數

### (A) PPS

- 100 pps
- 250 pps
- 500 pps

---

### (B) Packet Size

- 500 Bytes
- 1000 Bytes

---

## 🔹 測試組合

| PPS | Packet Size |
|-----|------------|
| 100 | 500B |
| 100 | 1000B |
| 250 | 500B |
| 250 | 1000B |
| 500 | 500B |
| 500 | 1000B |

---

## 🔹 輸出格式（Multicast）

| Target Drone | PPS | Packet Size | Rx PPS | Loss (%) | Latency | Jitter |
|--------------|-----|------------|--------|----------|---------|--------|

---

## 🔹 分析重點

- 多接收端是否造成頻寬競爭
- 遠端節點（Drone 16）是否 loss 較高
- PPS 對 network 穩定性的影響
- 是否出現 congestion 或 broadcast storm

---

# 📊 輸出要求

## 1️⃣ 表格

- Unicast 測試結果
- Multicast 測試結果

---

## 2️⃣ 圖表（建議）

- Throughput vs Hop
- Latency vs Hop
- Packet Loss vs PPS

---

## 3️⃣ 分析結論

- Mesh hop 對效能影響
- TCP vs UDP 差異
- Multicast scalability
- 是否適合飛控應用
