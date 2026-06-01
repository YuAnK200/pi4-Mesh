# Issue #26 實作計畫：Fix Incorrect Traffic Rates — C++ 端預計算速率

**日期**: 2026-05-14
**Issue**: [#26 — Incorrect Traffic Rates in DroneStateService When Updating net_stats](https://github.com/birdming22/yarn/issues/26)
**分支**: `fix/issue-26-net-stats-rates`
**SDR 對應**: FR-PERF-02 — The system shall collect throughput statistics (Tx/Rx bytes, packets, dropped).

---

## 1. 問題摘要

前端 `Performance` 頁面顯示的流量速率不正確，有速率驟降問題。

**根因**: 後端每 100ms 廣播 FleetState 一次，但 drone 每 2 秒才發一筆新 telemetry。前端 `updateTrafficRates()` 每次收到廣播都觸發計算，同一組累計計數器被重複計算約 20 次，分子 (counter 差值) ≈ 0 而分母 (Date.now() 差值) 持續增長，造成速率趨近於 0 直到下一筆 telemetry 到來才跳回正常值。

**Issue 要求**: 不在前端計算速率，由服務端直接提供已計算好的速率 (precomputed rates)。

---

## 2. 解決方案：三層分工

```
[Drone C++ sdr_client]              [Backend Python]               [Angular Frontend]
    ├─ net_stats (累計值, 不變)       pass through                   直接讀 net_rates.tx_bps
    ├─ net_rates (預計算速率) ──►    pass through ─────────────────► 移除滑動窗口 & 速率計算
    └─ timestamp_ms (新增)          取代 time.time() 設 last_seen   X 軸用 drone 時間戳
```

### 設計原則

1. **C++ 端是唯一算速率的地方** — 用 `steady_clock` (monotonic)，不受 NTP 影響、不受 WS 廣播頻率影響
2. **原始累計值保留** — `net_stats` 欄位不變，bridge → QuestDB 正常寫入，Grafana 仍可用 `rate()`
3. **後端保持透傳** — digital_twin 不做計算，只新加 `net_rates` 欄位 pass through
4. **前端簡化** — 移除 `updateTrafficRates()` 和 `netStatsHistory`，直接消費 `drone.net_rates`

---

## 3. 修改清單

### 3.1 C++: `src/netstats/net_stats_collector.hpp` [MODIFY]

新增 `NetStatsRates` 結構與 `collectRates()` 方法：

```cpp
struct NetStatsRates {
    double tx_bps = 0;
    double rx_bps = 0;
    double tx_pps = 0;
    double rx_pps = 0;
    double tx_drop_rate = 0;
    double rx_drop_rate = 0;
    double tx_error_rate = 0;
    double rx_error_rate = 0;
};

class NetStatsCollector {
    // ... 既有方法不變 ...
    NetStatsRates collectRates();    // NEW: 計算速率
    static nlohmann::json ratesToJson(const NetStatsRates& rates);  // NEW

private:
    NetStats prev_snapshot_;          // NEW: 前一次累計值
    std::chrono::steady_clock::time_point prev_time_; // NEW: 前一次時間
    bool first_collection_ = true;    // NEW
};
```

### 3.2 C++: `src/netstats/net_stats_collector.cpp` [MODIFY]

實作 `collectRates()`：

```
每次呼叫：
  1. 讀取當前 sysfs 累計值 (同 collect())
  2. 如果是第一次呼叫，存快照 → 回傳全 0
  3. dt = steady_clock 差值
  4. 若 counter 回滾 (介面重置)，重設 prev_snapshot_ → 回傳 0
  5. 計算：rate = (current - prev) / dt
  6. 更新 prev_snapshot_ & prev_time_
  7. 回傳 NetStatsRates
```

新增 `ratesToJson()` 輸出：
```json
{
  "tx_bps": 12345.6,
  "rx_bps": 6789.0,
  "tx_pps": 100.0,
  "rx_pps": 50.0,
  "tx_drop_rate": 0.5,
  "rx_drop_rate": 0.2,
  "tx_error_rate": 0.0,
  "rx_error_rate": 0.1
}
```

### 3.3 C++: `src/client/main.cpp` [MODIFY]

在 telemetry 組合處新增 `net_rates` 和 timestamp：

```cpp
// 既有：累計值 (bridge → QuestDB 用)
msg.payload["net_stats"] = sdr::NetStatsCollector::toJson(netStats.collect());

// 新增：預計算速率 (前端用)
msg.payload["net_rates"] = sdr::NetStatsCollector::ratesToJson(netStats.collectRates());

// 確保 timestamp_ms 存在 (batmanCollector 已有)
msg.payload["timestamp_ms"] = currentTimeMs();
```

> 注意：`currentTimeMs()` 已在 `batman_collector.cpp` 定義（匿名 namespace），需提取到共用 header 或在此處重複定義。

### 3.4 前端: `frontend/src/app/models/drone.model.ts` [MODIFY]

新增 `NetStatsRates` 介面：

```typescript
export interface NetStatsRates {
  tx_bps: number;
  rx_bps: number;
  tx_pps: number;
  rx_pps: number;
  tx_drop_rate: number;
  rx_drop_rate: number;
  tx_error_rate: number;
  rx_error_rate: number;
}
```

`DroneState` 新增 `net_rates` 欄位：

```typescript
export interface DroneState {
  // ... 既有 ...
  net_stats: NetStats;
  net_rates: NetStatsRates;    // NEW
  // ...
}
```

### 3.5 前端: `frontend/src/app/services/drone-state.service.ts` [MODIFY]

**移除**：
- `TrafficRate` 介面
- `netStatsHistory` (Map + 滑動窗口邏輯)
- `RATE_WINDOW_S` 常數
- `updateTrafficRates()` 整個方法
- `trafficRates` BehaviorSubject

**新增**：
- 直接從 `drone.net_rates` 取值
- 移除 `trafficRates$` observable

### 3.6 前端: `frontend/src/app/pages/performance/performance.component.ts` [MODIFY]

- `onRates()` 方法的 `Map<string, TrafficRate>` 改為直接讀 `drone.net_rates`
- `updateTable()` 的 `r?.tx_bps` 改讀 `d.net_rates?.tx_bps`
- 圖表歷史 `TrafficSample` 保持不變（只是消費端）

### 3.7 後端: `deploy/backend/digital_twin.py` [MODIFY]

在 `DroneState` dataclass 新增：

```python
net_rates: dict = field(default_factory=dict)
```

在 `update_telemetry()` 新增：

```python
d.net_rates = payload.get("net_rates", d.net_rates)
```

在 `to_dict()` 新增：

```python
"net_rates": self.net_rates,
```

> **bridge.py 和 QuestDB 不需改動** — `net_stats` 累計值格式完全沒變。

---

## 4. 驗證

### 4.1 編譯驗證

```bash
cd /home/k200/.openclaw/workspace/yarn-work/yarn/sdr-telemetry
cd build && cmake .. && make -j$(nproc) sdr_client
ctest --output-on-failure -R net_stats
```

### 4.2 前端驗證 (本機)

```bash
cd frontend && npm run build
# 確認無 TypeScript 編譯錯誤
```

### 4.3 整合測試 (需部署)

1. 部署到 drone，啟動 sdr_client
2. 確認 `net_stats` (累計值) 正常寫入 QuestDB
3. 確認 `net_rates` 出現在 FleetState JSON 中
4. 開啟前端 Performance 頁面，觀察：
   - 速率不再驟降
   - 圖表平滑
   - 累計值 (total_tx/total_rx) 仍正確

---

## 5. 檔案變更摘要

| 檔案 | 變更類型 | 說明 |
|---|---|---|
| `src/netstats/net_stats_collector.hpp` | MODIFY | 新增 `NetStatsRates`、`collectRates()`、內部狀態 |
| `src/netstats/net_stats_collector.cpp` | MODIFY | 實作速率計算 + `ratesToJson()` |
| `src/client/main.cpp` | MODIFY | 組裝 `net_rates` + `timestamp_ms` |
| `frontend/.../drone.model.ts` | MODIFY | 新增 `NetStatsRates` 介面 |
| `frontend/.../drone-state.service.ts` | MODIFY | 移除前端計算邏輯 |
| `frontend/.../performance.component.ts` | MODIFY | 改用 `net_rates` 取值 |
| `deploy/backend/digital_twin.py` | MODIFY | 新增 `net_rates` 欄位 |
