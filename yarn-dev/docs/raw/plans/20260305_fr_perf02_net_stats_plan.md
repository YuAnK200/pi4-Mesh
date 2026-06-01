# FR-PERF-02 實作計畫：網路介面流量統計 (Net Device Stats)

**日期**: 2026-03-05
**SRS 對應**: FR-PERF-02 — The system shall collect throughput statistics (Tx/Rx bytes, packets, dropped).
**SDS 對應**: `mesh_mac` Driver (`net_device_stats`) → Mgmt App

---

## 1. 目標

在 `sdr_client` 端新增 Linux 網路介面統計數據的採集，讓每次遙測回報 (telemetry) 包含以下指標：

| 指標 | 來源 | 說明 |
|---|---|---|
| `tx_bytes` | `/sys/class/net/<iface>/statistics/tx_bytes` | 發送位元組總數 |
| `rx_bytes` | `/sys/class/net/<iface>/statistics/rx_bytes` | 接收位元組總數 |
| `tx_packets` | `/sys/class/net/<iface>/statistics/tx_packets` | 發送封包總數 |
| `rx_packets` | `/sys/class/net/<iface>/statistics/rx_packets` | 接收封包總數 |
| `tx_dropped` | `/sys/class/net/<iface>/statistics/tx_dropped` | 發送丟棄封包數 |
| `rx_dropped` | `/sys/class/net/<iface>/statistics/rx_dropped` | 接收丟棄封包數 |
| `tx_errors` | `/sys/class/net/<iface>/statistics/tx_errors` | 發送錯誤封包數 |
| `rx_errors` | `/sys/class/net/<iface>/statistics/rx_errors` | 接收錯誤封包數 |

預設採集 `bat0`（batman-adv 虛擬介面）的統計。介面名稱沿用 `BatmanConfig::mesh_iface`，不額外新增設定欄位。

---

## 2. 資料流向

```
[Drone]                      [Gateway]           [Bridge]          [QuestDB]
sdr_client                   sdr_server           bridge.py
  │                            │                    │                 │
  ├─ NetStatsCollector         │                    │                 │
  │   read /sys/class/net/...  │                    │                 │
  │   → NetStats struct        │                    │                 │
  │                            │                    │                 │
  ├─ client/main.cpp 組裝      │                    │                 │
  │   payload["net_stats"]     │                    │                 │
  │                            │                    │                 │
  ├── KCP Send ──────────────► ├── ZMQ PUB ───────► ├── ILP write ──► │
  │                            │  (透傳,無修改)       │  新 table:       │
  │                            │                    │  net_stats       │
```

> **設計原則**：`NetStatsCollector` 為獨立模組，不嵌入 `BatmanCollector`。
> Net stats 是 Linux 通用網路介面統計，非 batman-adv 特有資料，
> 在 `client/main.cpp` 組裝 JSON 時合併（與現有 `drone_id` 做法一致）。

> **Gateway (`sdr_server`) 不需要改動** — 它只是 KCP↔ZMQ 的協議轉換器。

---

## 3. 修改清單

### 3.1 新增 `NetStatsCollector` (C++)

#### [NEW] `src/netstats/net_stats_collector.hpp`

```cpp
#pragma once

#include <string>
#include <cstdint>
#include <nlohmann/json.hpp>

namespace sdr {

struct NetStats {
    std::string iface;        // e.g. "bat0"
    uint64_t tx_bytes = 0;
    uint64_t rx_bytes = 0;
    uint64_t tx_packets = 0;
    uint64_t rx_packets = 0;
    uint64_t tx_dropped = 0;
    uint64_t rx_dropped = 0;
    uint64_t tx_errors = 0;
    uint64_t rx_errors = 0;
};

class NetStatsCollector {
public:
    explicit NetStatsCollector(const std::string& iface = "bat0");
    NetStats collect();
    static nlohmann::json toJson(const NetStats& stats);
private:
    std::string iface_;
    uint64_t readStat(const std::string& stat_name);
};

}  // namespace sdr
```

- 從 `/sys/class/net/<iface>/statistics/<stat_name>` 讀取每個計數器（單純的檔案讀取，無外部命令呼叫）。
- 這些計數器是 kernel 累計值 (monotonically increasing)，差值計算留給 Grafana 做 `rate()` 或 `derivative()` 查詢。

#### [NEW] `src/netstats/net_stats_collector.cpp`

實作 `readStat()` → 讀取 sysfs 檔案，`collect()` → 一次讀取所有指標。

---

### 3.2 修改 `client/main.cpp` 組裝 net_stats

#### [MODIFY] `src/client/main.cpp`

在 telemetry 發送段（約 line 178）新增 3 行，將 `NetStats` 獨立採集並塞入 payload：

```cpp
#include "../netstats/net_stats_collector.hpp"  // 新增 include

// ... 在建立 BatmanCollector 後，建立 NetStatsCollector：
sdr::NetStatsCollector netStats(batConfig.mesh_iface);

// ... telemetry 發送段：
auto telemetry = batman.collect();
sdr::Message msg;
msg.type = sdr::MessageType::TELEMETRY;
msg.payload = nlohmann::json::parse(sdr::BatmanCollector::toJson(telemetry), nullptr, false);
msg.payload["drone_id"] = config.drone_id;
msg.payload["net_stats"] = sdr::NetStatsCollector::toJson(netStats.collect());  // 新增
```

> **`BatmanCollector` 不需要任何修改。**

---

### 3.3 修改 CMakeLists.txt

#### [MODIFY] `CMakeLists.txt`

新增 `sdr_netstats` 靜態函式庫 target，並在 `sdr_client` 的 `target_link_libraries` 中加入 `sdr_netstats`。

---

### 3.4 修改 `tests/CMakeLists.txt`

#### [MODIFY] `tests/CMakeLists.txt`

在 `unit_tests` target 中新增測試檔案和連結 `sdr_netstats`。

---

### 3.5 修改 ZMQ Bridge

#### [MODIFY] `deploy/zmq-bridge/bridge.py`

在 `process_telemetry()` 中新增：

1. `net_stats` table 的 ILP 寫入：

```python
# net_stats
ns = payload.get("net_stats", {})
if ns:
    sender.row(
        "net_stats",
        symbols={
            "source_ip": source_ip,
            "iface": ns.get("iface", ""),
        },
        columns={
            "tx_bytes": ns.get("tx_bytes", 0),
            "rx_bytes": ns.get("rx_bytes", 0),
            "tx_packets": ns.get("tx_packets", 0),
            "rx_packets": ns.get("rx_packets", 0),
            "tx_dropped": ns.get("tx_dropped", 0),
            "rx_dropped": ns.get("rx_dropped", 0),
            "tx_errors": ns.get("tx_errors", 0),
            "rx_errors": ns.get("rx_errors", 0),
        },
        at=ts_nanos,
    )
    points += 1
```

2. `drone_status` table 新增 `net_stats_ok` 欄位：

```python
"net_stats_ok": bool(payload.get("net_stats", {})),
```

---

### 3.6 不需修改的元件

| 元件 | 原因 |
|---|---|
| `BatmanCollector` | Net stats 為獨立模組，不嵌入 batman 資料結構 |
| `sdr_server` (Gateway) | 純 Protocol Converter，envelope 透傳 |
| `Grafana` | 新 table 自動出現在 QuestDB SQL，按需新增 Dashboard panel 即可 |

---

## 4. 驗證計畫

### 4.1 單元測試 (Automated)

新增 `tests/unit/net_stats_collector_test.cpp`：
- 測試 `readStat()` 能正確讀取模擬 sysfs 檔案
- 測試 `toJson()` 輸出格式正確
- 測試不存在的介面回傳 0 而非 crash

```bash
cd /home/k200/workspace/yarn/sdr-telemetry/build
cmake .. && make -j$(nproc)
ctest --output-on-failure -R net_stats
```

### 4.2 本機整合測試 (Manual)

1. 在開發機本機編譯 x86 版 `sdr_client`：
   ```bash
   cd /home/k200/workspace/yarn/sdr-telemetry/build
   cmake .. -DBUILD_CLIENT=ON && make -j$(nproc)
   ```
2. 用現有的 loopback 介面 (`lo`) 測試（`lo` 也有 sysfs stats）：
   修改 `client.json` 中 `mesh_interface` 為 `lo`，啟動 client，確認 telemetry JSON 中包含 `"net_stats":{"iface":"lo","tx_bytes":...}`。

### 4.3 端到端測試 (Manual — 需部署到 Drone)

1. 交叉編譯 ARM 版：
   ```bash
   ./scripts/build_arm.sh
   ```
2. 部署到任一台無人機，啟動 `sdr_client`。
3. 在 x86 Server 端觀察 ZMQ Bridge 日誌，確認 `net_stats` 資料被寫入。
4. 登入 QuestDB Web Console (`http://localhost:9000`)，執行：
   ```sql
   SELECT * FROM net_stats ORDER BY timestamp DESC LIMIT 10;
   ```
   確認有資料且欄位完整。

---

## 5. 時程估計

| 項目 | 預估時間 |
|---|---|
| `NetStatsCollector` (hpp + cpp) | 15 min |
| `client/main.cpp` 整合 (3 行) | 5 min |
| `CMakeLists.txt` 修改 | 5 min |
| `tests/CMakeLists.txt` 修改 | 5 min |
| Bridge 修改 | 5 min |
| 單元測試 | 15 min |
| 編譯驗證 | 10 min |
| **總計** | **~1 小時** |
