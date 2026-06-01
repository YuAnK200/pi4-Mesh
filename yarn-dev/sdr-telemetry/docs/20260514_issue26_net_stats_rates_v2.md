# Issue #26 實作計畫 v2：Fix Incorrect Traffic Rates — C++ 端預計算速率

**日期**: 2026-05-14
**Issue**: [#26 — Incorrect Traffic Rates in DroneStateService When Updating net_stats](https://github.com/birdming22/yarn/issues/26)
**分支**: `fix/issue-26-net-stats-rates`
**SDR 對應**: FR-PERF-02 — The system shall collect throughput statistics (Tx/Rx bytes, packets, dropped).
**前提**: 不考慮向後相容（drone firmware 與 server 同步部署，前端必出現 `net_rates`）

---

## 1. 問題摘要

前端 `Performance` 頁面流量速率不正確，週期性驟降。

**根因**: 後端每 100 ms 廣播 FleetState，但 drone 每 2 s 才送一筆 telemetry。前端 `updateTrafficRates()` 每次廣播都觸發計算，同一組累計值被重複帶入分子（≈ 0），分母 (Date.now() 差值) 持續增長 → 速率趨近於 0，直到下一筆 telemetry 才跳回正常。

**Issue 要求**: 速率改由產生資料的一方（drone）預先計算後送出。

---

## 2. 解決方案：三層分工

```diagram
╭──────────────────────╮          ╭───────────────────╮         ╭────────────────────╮
│ Drone C++ sdr_client │          │  Backend Python   │         │  Angular Frontend  │
├──────────────────────┤          ├───────────────────┤         ├────────────────────┤
│ net_stats (累計值)   │─────────▶│ pass through      │────────▶│ 顯示 total_tx/rx   │
│ net_rates (預算速率) │─────────▶│ pass through      │────────▶│ 直接讀 net_rates   │
╰──────────────────────╯          ╰───────────────────╯         ╰────────────────────╯
       ▲ steady_clock dt                 不做計算                  不做計算
```

### 設計原則

1. **C++ 為唯一速率計算點** — 用 `steady_clock`（monotonic），不受 NTP / 廣播頻率影響
2. **原始累計值保留** — `net_stats` 欄位不變，bridge → QuestDB / Grafana `rate()` 不受影響
3. **後端純透傳** — `digital_twin.py` 只新增欄位 pass through
4. **前端簡化** — 刪除滑動窗、刪除 `trafficRates$` Subject、直接消費 `drone.net_rates`
5. **不做向後相容** — 不寫 fallback、不容忍 `undefined`，欄位必出現

---

## 3. 修改清單

### 3.1 C++: `src/netstats/net_stats_collector.hpp` [MODIFY]

新增 `NetStatsRates` 結構與「同時回傳累計值與速率」的 API。

```cpp
struct NetStatsRates {
    double tx_bps = 0;
    double rx_bps = 0;
    double tx_pps = 0;
    double rx_pps = 0;
    double tx_drop_rate = 0;   // drops/sec
    double rx_drop_rate = 0;
};

struct NetStatsSample {
    NetStats      stats;
    NetStatsRates rates;
};

class NetStatsCollector {
public:
    explicit NetStatsCollector(const std::string& iface = "bat0");

    // 取代既有 collect()：一次 sysfs 讀取 → 同時回傳累計值 + 速率
    NetStatsSample sample();

    static nlohmann::json toJson(const NetStats& stats);
    static nlohmann::json toJson(const NetStatsRates& rates);

private:
    std::string iface_;
    NetStats prev_;
    std::chrono::steady_clock::time_point prev_time_{};
    bool   has_prev_ = false;
    uint64_t readStat(const std::string& stat_name);
};
```

> **不保留舊的 `collect()`**：呼叫端只剩 main.cpp 一處，沒有相容性負擔。

### 3.2 C++: `src/netstats/net_stats_collector.cpp` [MODIFY]

```
sample():
  1. 一次 sysfs 讀取，組成當前 NetStats current
  2. now = steady_clock::now()
  3. 若 !has_prev_：prev_ = current, prev_time_ = now, has_prev_ = true → 回傳 {current, 0}
  4. dt_s = (now - prev_time_).count() / 1e9
  5. 若 dt_s <= 0：回傳 {current, 0}（不更新 prev_，避免 dt 變更小）
  6. 若任一計數器 current.X < prev_.X（介面 reset / 溢位 unlikely）：
       重設 prev_ = current, prev_time_ = now → 回傳 {current, 0}
  7. 計算 rates = (current - prev) / dt_s
  8. prev_ = current, prev_time_ = now
  9. return {current, rates}
```

`toJson(NetStatsRates)` 輸出：
```json
{
  "tx_bps": 12345.6,
  "rx_bps": 6789.0,
  "tx_pps": 100.0,
  "rx_pps": 50.0,
  "tx_drop_rate": 0.5,
  "rx_drop_rate": 0.2
}
```

### 3.3 C++: `src/client/main.cpp` [MODIFY]

[main.cpp#L235](file:///home/k200/workspace/yarn/sdr-telemetry/src/client/main.cpp#L235) 一處改寫：

```cpp
auto netSample = netStats.sample();                              // 一次 sysfs
msg.payload["net_stats"]  = sdr::NetStatsCollector::toJson(netSample.stats);
msg.payload["net_rates"]  = sdr::NetStatsCollector::toJson(netSample.rates);
```

> `timestamp_ms` 已存在於 batman telemetry 子物件 ([batman_collector.cpp#L210](file:///home/k200/workspace/yarn/sdr-telemetry/src/batman/batman_collector.cpp#L210))，**不另外加在 payload 頂層**，避免兩處時間戳衝突。前端不依賴 drone-side timestamp 畫圖，X 軸沿用 `Date.now()`。

### 3.4 C++: `tests/unit/net_stats_collector_test.cpp` [NEW or EXTEND]

```
- FirstSampleReturnsZeroRates
- SecondSampleComputesRates  (可注入假 readStat / 假 clock，或最小化測 ratesToJson 對應)
- CounterResetReturnsZeroAndRebases
```

如既有測試結構不易注入時鐘，至少加上 `ratesToJson` 與 `NetStatsSample` 結構測試。

### 3.5 前端: `frontend/src/app/models/drone.model.ts` [MODIFY]

```typescript
export interface NetStatsRates {
  tx_bps: number;
  rx_bps: number;
  tx_pps: number;
  rx_pps: number;
  tx_drop_rate: number;
  rx_drop_rate: number;
}

export interface DroneState {
  // ... 既有 ...
  net_stats: NetStats;
  net_rates: NetStatsRates;   // 必填，不為 optional
  // ...
}
```

### 3.6 前端: `frontend/src/app/services/drone-state.service.ts` [MODIFY]

**整段刪除** ([drone-state.service.ts#L7-L15](file:///home/k200/workspace/yarn/sdr-telemetry/frontend/src/app/services/drone-state.service.ts#L7-L15)、[#L26-L28](file:///home/k200/workspace/yarn/sdr-telemetry/frontend/src/app/services/drone-state.service.ts#L26-L28)、[#L36](file:///home/k200/workspace/yarn/sdr-telemetry/frontend/src/app/services/drone-state.service.ts#L36)、[#L42](file:///home/k200/workspace/yarn/sdr-telemetry/frontend/src/app/services/drone-state.service.ts#L42)、[#L206-L245](file:///home/k200/workspace/yarn/sdr-telemetry/frontend/src/app/services/drone-state.service.ts#L206-L245))：

- `TrafficRate` interface
- `netStatsHistory` Map
- `RATE_WINDOW_S` 常數
- `trafficRates` BehaviorSubject、`trafficRates$` observable
- `updateTrafficRates()` 整個方法
- `constructor` 內 `this.updateTrafficRates(state)` 呼叫
- `import` 中不再需要的 `auditTime`、`NetStats`

service 結束後只剩 `fleet$` / `drones$` / `droneCount$` / `alarms$` / `getDrone` / `getTopology` / `acknowledgeAlarm` / `checkAlarms`。

### 3.7 前端: `frontend/src/app/pages/performance/performance.component.ts` [MODIFY]

**改為只訂閱 `fleet$`**，在同一 callback 內計算 totals、更新 table、append history：

```typescript
ngOnInit(): void {
  this.subs.push(
    this.droneState.fleet$.subscribe((f) => {
      this.droneCount = f.drone_count;
      this.aggregate(f);
    })
  );
  this.subs.push(interval(2000).subscribe(() => this.drawChart()));
}

private aggregate(fleet: FleetState): void {
  let tx = 0, rx = 0, txPps = 0, rxPps = 0, drops = 0;

  this.tableRows = Object.values(fleet.drones)
    .sort((a, b) => a.drone_ip.localeCompare(b.drone_ip))
    .map((d) => {
      const r = d.net_rates;
      tx    += r.tx_bps;
      rx    += r.rx_bps;
      txPps += r.tx_pps;
      rxPps += r.rx_pps;
      drops += r.tx_drop_rate + r.rx_drop_rate;
      return {
        ip: d.drone_ip,
        online: d.online,
        tx_bps: r.tx_bps,
        rx_bps: r.rx_bps,
        tx_pps: r.tx_pps,
        rx_pps: r.rx_pps,
        tx_drop: r.tx_drop_rate,
        rx_drop: r.rx_drop_rate,
        total_tx: d.net_stats.tx_bytes,
        total_rx: d.net_stats.rx_bytes,
      };
    });

  this.totalTx = tx;
  this.totalRx = rx;
  this.totalTxPps = txPps;
  this.totalRxPps = rxPps;
  this.totalDrops = drops;

  this.history.push({ time: new Date(), tx_bps: tx, rx_bps: rx });
  if (this.history.length > this.maxHistory) this.history.shift();
}
```

順帶清除：
- `import { TrafficRate } from '../../services/drone-state.service'` — 已不存在
- `onRates()` / `updateTable()` 兩個舊方法
- `this.droneState['trafficRates']` 私有欄位存取（[#L93](file:///home/k200/workspace/yarn/sdr-telemetry/frontend/src/app/pages/performance/performance.component.ts#L93)）

### 3.8 後端: `deploy/backend/digital_twin.py` [MODIFY]

```python
@dataclass
class DroneState:
    # ... 既有 ...
    net_stats: dict = field(default_factory=dict)
    net_rates: dict = field(default_factory=dict)   # NEW
    wifi_stats: list[dict] = field(default_factory=list)

    def to_dict(self) -> dict[str, Any]:
        return {
            # ... 既有 ...
            "net_stats": self.net_stats,
            "net_rates": self.net_rates,            # NEW
            "wifi_stats": self.wifi_stats,
            "online": (time.time() - self.last_seen) < 30,
        }

def update_telemetry(self, source_ip: str, payload: dict) -> None:
    # ... 既有 ...
    d.net_stats  = payload.get("net_stats",  d.net_stats)
    d.net_rates  = payload.get("net_rates",  d.net_rates)   # NEW
    d.wifi_stats = payload.get("wifi_stats", d.wifi_stats)
```

> bridge.py 與 QuestDB schema 不動。

---

## 4. 驗證

### 4.1 編譯與單元測試

```bash
cd /home/k200/workspace/yarn/sdr-telemetry
mkdir -p build && cd build
cmake -DCMAKE_BUILD_TYPE=Release ..
make -j$(nproc)
ctest --output-on-failure -R net_stats
```

### 4.2 前端編譯

```bash
cd /home/k200/workspace/yarn/sdr-telemetry/frontend
npm run build      # 必須 0 TypeScript error
```

### 4.3 整合（部署後）

1. `./scripts/deploy_all.sh deploy && ./scripts/deploy_all.sh start`
2. QuestDB web console (`:9000`) 確認 `net_stats` 累計值仍正常寫入
3. WebSocket inspect：FleetState `drones[*].net_rates` 出現且非全 0
4. Performance 頁面：
   - 速率不再週期性驟降
   - tx/rx 折線平滑（2 s 解析度）
   - `Total TX / Total RX` 與 `Drops` 數值穩定

### 4.4 Sanity check

- 拔掉一台 drone 的 mesh 介面再插回 → 表格速率短暫歸 0 後恢復（counter reset 路徑）
- 重啟 sdr_client → 第一筆速率為 0，第二筆起正常

---

## 5. 檔案變更摘要

| 檔案 | 類型 | 說明 |
|---|---|---|
| `src/netstats/net_stats_collector.hpp` | MODIFY | 新增 `NetStatsRates`、`NetStatsSample`；以 `sample()` 取代 `collect()` |
| `src/netstats/net_stats_collector.cpp` | MODIFY | 實作 `sample()`（單次 sysfs + steady_clock dt + reset 處理） |
| `src/client/main.cpp` | MODIFY | 用 `sample()` 一次取得，輸出 `net_stats` + `net_rates` |
| `tests/unit/net_stats_collector_test.cpp` | NEW/EXT | 第一次回 0、第二次計算、reset 三個 case |
| `frontend/src/app/models/drone.model.ts` | MODIFY | 新增 `NetStatsRates` 介面、`DroneState.net_rates` |
| `frontend/src/app/services/drone-state.service.ts` | MODIFY | 移除滑動窗、`TrafficRate`、`trafficRates$`、`updateTrafficRates()` |
| `frontend/src/app/pages/performance/performance.component.ts` | MODIFY | 改訂閱 `fleet$`，直接讀 `drone.net_rates` |
| `deploy/backend/digital_twin.py` | MODIFY | `DroneState.net_rates` 欄位 + `to_dict()` + `update_telemetry()` |

---

## 6. 範圍外（明確不做）

- 不新增 `tx_error_rate` / `rx_error_rate`（issue 未要求；既有 `TrafficRate` 也沒有）
- 不在 C++ 端做 EMA / 平滑（2 s tick 已足夠穩定，需要平滑時再開新 issue）
- 不改 bridge.py / QuestDB schema
- 不在 payload 頂層加 `timestamp_ms`（避免與 batman 內部欄位重複）
- 不寫向後相容（無 `?:` 與 `?? 0` fallback，欄位缺失視為 server bug）
