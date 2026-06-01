# RSSI Collection Integration Plan

**Date:** 2026-03-12
**Status:** Draft

---

## 1. Background

SRS FR-PERF-01 要求收集 RSSI (Received Signal Strength Indicator)。目前系統只有 batman-adv TQ 值，沒有真正的 RSSI (dBm)。

### 1.1 實驗驗證結果

在 drone-10/11/16 上驗證，IBSS 模式下：
- `iw dev wlan0 station dump` → **空白**（IBSS 已知問題）
- `iw dev wlan0 station get <MAC>` → **✅ 可以取得 RSSI**

```
Station 2c:cf:67:de:45:74 (on wlan0)
        rx packets:     163672
        tx packets:     528
        tx failed:      0
        signal:         -73 dBm          ← RSSI
        tx bitrate:     78.0 MBit/s      ← 有用資訊
```

**收集方法**: 先從 `batctl meshif bat0 n` 取鄰居 MAC，再逐一呼叫 `iw dev <iface> station get <MAC>` 解析 `signal` 和 `tx bitrate`。

### 1.2 各節點實測 RSSI

| Node | Peers | RSSI Range | TX Bitrate |
|------|-------|------------|------------|
| drone-10 | 3 | -73 dBm | 78 Mbps |
| drone-11 | 3 | -67 ~ -68 dBm | 65 Mbps |
| drone-16 | 3 | -62 ~ -65 dBm | 43 Mbps |

---

## 2. Telemetry Size Analysis ⚠️

### 2.1 Current Size Problem

| Scenario | Message Size | Recv Buffer | Status |
|----------|-------------|-------------|--------|
| 目前 (9 orig + 3 neigh, no TT) | ~2545 B | client: 2048 B | ⚠️ 已超過 client recv buf |
| 加上 wifi_stats (3 entries) | ~2909 B | client: 2048 B | ❌ 超過 |
| KCP server recv buf | - | 8192 B | ✅ OK |

### 2.2 KCP MTU vs Recv Buffer

- **KCP MTU = 1200**: 這是 UDP packet 大小上限，KCP 內部會自動 fragment/reassemble，**不是** application message 大小限制
- **真正的瓶頸**: `DEFAULT_BUFFER_SIZE = 2048`（client 端 `ikcp_recv` buffer）和 server 端 `DEFAULT_BUFFER_SIZE * 4 = 8192`
- 過去「超過 1200 bytes 導致傳輸失敗」的問題，推測是 recv buffer 太小導致 `ikcp_recv` truncation

### 2.3 解決方案

**方案 A — 加大 recv buffer**（推薦）
- 將 `DEFAULT_BUFFER_SIZE` 從 2048 改為 8192
- Client recv 和 Server recv 都用 8192
- 簡單直接，KCP 本身支援大 message fragment

**方案 B — 精簡 JSON key names**
- 縮短 key 名稱（`orig_address` → `oa`）
- 破壞可讀性，且只是延後問題（節點增加後還是會超）

**方案 C — 分拆 telemetry 為多個 message**
- Batman telemetry 和 wifi stats 分開發送
- 增加複雜度，server 端需要 merge

**建議**: 先採用方案 A，同時在 wifi_stats 的 JSON 設計上保持精簡。

---

## 3. Implementation Plan

### 3.1 Data Flow

```
[Drone Client]
  BatmanCollector::collectNeighbors()
         │ neighbor MACs
         ▼
  WifiStatsCollector::collect(neighbors)
         │ iw dev <iface> station get <MAC> × N
         ▼
  vector<WifiStationInfo>
         │ toJson()
         ▼
  msg.payload["wifi_stats"] = [...]
         │ KCP send
         ▼
[Gateway sdr_server]  ── 透傳，不需改 ──→  ZMQ PUB
         │
    ┌────┴────┐
    ▼         ▼
zmq-bridge  backend
  → QuestDB   → digital_twin → WebSocket → Angular UI
```

### 3.2 New: `src/wifi/wifi_stats_collector.hpp/.cpp`

```cpp
struct WifiStationInfo {
    std::string mac_address;     // neighbor MAC
    int32_t signal_dbm = 0;     // RSSI in dBm (e.g., -73)
    std::string tx_bitrate;      // e.g., "78.0 MBit/s"
    uint64_t rx_packets = 0;
    uint64_t tx_failed = 0;
};

struct WifiStatsConfig {
    std::string iw_path = "/sbin/iw";
    std::string wifi_iface = "wlan0";
    uint32_t timeout_ms = 3000;
};

class WifiStatsCollector {
    // collect(neighbors) → vector<WifiStationInfo>
    // toJson() serialization
    // getStationInfo(mac) → execute iw & parse
};
```

**JSON output** (~110 bytes/entry, 3 neighbors ≈ +350 bytes):
```json
{"mac":"2c:cf:67:de:45:74","signal_dbm":-73,"tx_bitrate":"78.0 MBit/s","rx_packets":163672,"tx_failed":0}
```

### 3.3 Buffer Size Fix

`src/common/types.hpp`: `DEFAULT_BUFFER_SIZE` 2048 → 8192
`src/kcp/kcp_server.cpp`: 同步更新 local `DEFAULT_BUFFER_SIZE`

### 3.4 Client Integration

`src/client/main.cpp`: 在 telemetry loop 中整合 WifiStatsCollector。

### 3.5 Backend Pipeline

- `deploy/zmq-bridge/bridge.py`: 新增 `wifi_station_stats` table 寫入 QuestDB
- `deploy/backend/digital_twin.py`: DroneState 加 `wifi_stats`
- `frontend/src/app/models/drone.model.ts`: 新增 interface（UI 顯示可後續再做）

---

## 4. Files Changed Summary

| File | Action | Description |
|------|--------|-------------|
| `src/wifi/wifi_stats_collector.hpp` | **New** | WifiStatsCollector class |
| `src/wifi/wifi_stats_collector.cpp` | **New** | iw command execution & parsing |
| `src/wifi/CMakeLists.txt` | **New** | Build target sdr_wifi |
| `src/common/types.hpp` | Modify | DEFAULT_BUFFER_SIZE 2048 → 8192 |
| `src/kcp/kcp_server.cpp` | Modify | 同步 DEFAULT_BUFFER_SIZE |
| `src/client/main.cpp` | Modify | 整合 WifiStatsCollector |
| `CMakeLists.txt` | Modify | add_subdirectory(src/wifi) & link |
| `deploy/zmq-bridge/bridge.py` | Modify | 新增 wifi_station_stats |
| `deploy/backend/digital_twin.py` | Modify | DroneState 加 wifi_stats |
| `frontend/src/app/models/drone.model.ts` | Modify | 新增 WifiStationInfo interface |

**不需修改**: `sdr_server`（純透傳 JSON）

---

## 5. Risks

| Risk | Impact | Mitigation |
|------|--------|------------|
| `iw station get` 某些 driver 不支援 | 無 RSSI 資料 | optional 設計，失敗不影響原有 telemetry |
| fork/exec N 次 `iw` 增加延遲 | telemetry 週期抖動 | N ≤ 5，每次 < 50ms |
| buffer 改大增加記憶體 | 每 session 多 ~6KB | 嵌入式環境可接受 |
| `iw` binary 路徑不同 | 命令執行失敗 | Config 可設 iw_path |
