# FC Telemetry (GPS/Battery) UDP Integration Plan (V1 — JSON over UDP)

**Date:** 2026-05-06
**Status:** Implemented (2026-05-11) — see `docs/log.md`
**Scope:** sdr-client 接收飛控 (Flight Controller) telemetry — 第一階段為 GPS + Battery — 以 JSON over UDP 形式進來，合併進 TELEMETRY
**Followup:** V2 將重構為多 source 架構，預留 MAVLink UART / MAVLink UDP 直接解析

> **Naming note**: 雖然 plan 檔名是 `gps_udp_integration_plan.md`，但實際 JSON 範例已含 `battery`，未來還可能加 `attitude` / `mode` / `armed` 等欄位，因此 V1 collector 命名為 **`FcTelemetryCollector`**（Flight Controller telemetry collector），不再叫 `GpsCollector`。

---

## 1. Background

目前 sdr-client 的 TELEMETRY payload 只包含 batman / netstats / wifi_stats，沒有位置資訊與電池狀態。
為了在 dashboard 上顯示無人機位置、航向與電量，需要把飛控（Pixhawk 或自製 FC）的相關 telemetry 餵進 client。

> **Wire format 現況（與本 plan 相關）**: commit `2b0d4706 feat(message): zstd-compressed msgpack wire format for KCP telemetry (V2)` 已將 TELEMETRY 改為 `WireFormat::ZSTD_MSGPACK`（`src/client/main.cpp:344`），實測 12-orig + 8-neighbor + net_stats payload 從 2002 B → 334 B（5x 壓縮）。FC telemetry payload 通常 ~150–300 B，壓進去後增量 < 50 B，幾乎免費，**不需要重新評估 KCP MTU 或 recv buffer**。

### 1.1 來源端形式（外部負責）

由外部 bridge（MAVROS / 自寫 Python / mavlink-router + 轉換腳本）把 MAVLink
`GPS_RAW_INT` / `GLOBAL_POSITION_INT` / `BATTERY_STATUS` 等訊息轉成 JSON，UDP 發到
client 的 `127.0.0.1:20000`。

範例 packet：

```json
{
  "gps": {
    "latitude": 24.77653,
    "longitude": 121.042512,
    "altitude": 110.2812
  },
  "battery": {
    "voltage": 16.200001,
    "current": -1.0
  }
}
```

**欄位由 client 透傳（pass-through）給 server，client 不做語意檢查與正規化。**
Schema 由 bridge 與 server / dashboard 雙邊約定，client 只當搬運工。

### 1.2 為什麼 V1 用 JSON

- 開發快、不引入 MAVLink lib 依賴（V1 連 MAVLink header 都不 vendor）
- 任何語言寫的 bridge 都能餵（Python、Node、shell + `nc`）
- V2 重構後仍會保留這個 source（unit test、SITL、地面手動注入都用得到）
- TELEMETRY 走 zstd 壓縮，JSON 雖比 msgpack 稍大，壓縮後差距可忽略

---

## 2. V1 Scope（這次要做的）

✅ 必做
- [ ] 新增 `src/fc/fc_telemetry_collector.{hpp,cpp}`：UDP server thread + mutex 保護的 latest snapshot
- [ ] `ClientConfig` 加入 `fc_bind_ip`、`fc_udp_port`、`fc_stale_ms`
- [ ] `configs/client.json` 加上 `fc_telemetry` 區塊（預設 `0.0.0.0:20000`、`stale_ms=5000`）
- [ ] `src/client/main.cpp` 在送 TELEMETRY 時若 `isFresh()` 則 top-level merge snapshot 的所有 key（`gps`、`battery`、…）進 `msg.payload`
- [ ] `CMakeLists.txt` 新增 `sdr_fc` library 並 link 進 `sdr_client`
- [ ] 提供 `scripts/fake_fc_sender.py`（UDP loop 灌假 GPS+Battery JSON，方便驗證）
- [ ] `tests/unit/test_fc_telemetry_collector.cpp`：開 collector、socket 發包、檢查 `latest()` 收到 nested gps/battery

❌ 不做（留 V2）
- MAVLink UART / UDP 直接解析
- 多 source 抽象介面
- Source 仲裁邏輯
- 將 collector 拆成 `FcTelemetryCollector` + `FcTelemetrySource`
- Schema 驗證 / 正規化（V1 純 pass-through）

---

## 3. Implementation Detail

### 3.1 Data Flow

```diagram
╭──────────────╮  UDP:20000   ╭───────────────────────╮  latest()  ╭───────────────╮  KCP+zstd  ╭────────╮
│ MAVLink → JSON│─────────────▶│ FcTelemetryCollector │───────────▶│ client main   │──────────▶│ server │
│ bridge        │              │ (recv thr + mutex)   │            │ TELEMETRY 合併│            │        │
│ {gps,battery} │              │                      │            │ (top-level)   │            │        │
╰──────────────╯              ╰───────────────────────╯            ╰───────────────╯            ╰────────╯
```

### 3.2 FcTelemetryCollector 介面（V1 簡化版）

```cpp
namespace sdr {

struct FcTelemetryConfig {
    std::string bind_ip = "0.0.0.0";
    int  port           = 20000;
    int  stale_ms       = 5000;
};

class FcTelemetryCollector {
public:
    explicit FcTelemetryCollector(const FcTelemetryConfig& cfg);
    ~FcTelemetryCollector();                       // stop() + join

    bool start();                                  // 開 socket + spawn thread
    void stop();
    bool isAvailable() const { return started_; }

    // V1 直接回傳整包 nlohmann::json snapshot（pass-through）
    // 內含 bridge 送來的所有 top-level keys，例如 {"gps":{...}, "battery":{...}}
    std::optional<nlohmann::json> latest() const;
    bool isFresh(std::chrono::milliseconds max_age) const;

private:
    void run();                                    // recv loop

    FcTelemetryConfig cfg_;
    int sock_fd_ = -1;
    std::thread thr_;
    std::atomic<bool> running_{false};
    std::atomic<bool> started_{false};

    mutable std::mutex mu_;
    std::optional<nlohmann::json> latest_;
    std::chrono::steady_clock::time_point last_update_{};
};

} // namespace sdr
```

**重點：**
- recv thread 用 `poll()` + non-blocking socket（timeout 200ms），方便 `stop()` 快速喚醒
- `recvfrom` buffer 給 `2048`（單包 FC JSON 通常 < 512 bytes，留 4x 餘裕給未來欄位擴張）
- `nlohmann::json::parse(..., nullptr, false)` → 解析失敗就 `spdlog::warn` 並丟掉
- 只接受 top-level 是 object 的 packet，避免 bridge 寫錯送 array / scalar
- 不做 schema 驗證；上層該收什麼欄位自己決定

### 3.3 main.cpp 改動點

啟動區（line ~120 附近，`wifiStats` 之後）：

```cpp
sdr::FcTelemetryConfig fcCfg;
fcCfg.bind_ip  = config.fc_bind_ip;
fcCfg.port     = config.fc_udp_port;
fcCfg.stale_ms = config.fc_stale_ms;
sdr::FcTelemetryCollector fc(fcCfg);
if (fc.start()) {
    spdlog::info("[Client] FC telemetry UDP listening on {}:{}", fcCfg.bind_ip, fcCfg.port);
} else {
    spdlog::warn("[Client] FC telemetry UDP source unavailable — telemetry will omit gps/battery");
}
```

送 TELEMETRY 區（line ~318 附近，`wifi_stats` 之後）：

```cpp
// FC telemetry pass-through: top-level merge so {"gps":{...},"battery":{...}}
// becomes payload.gps / payload.battery (sibling of net_stats / wifi_stats).
if (fc.isAvailable() &&
    fc.isFresh(std::chrono::milliseconds(config.fc_stale_ms))) {
    if (auto snap = fc.latest(); snap && snap->is_object()) {
        for (auto it = snap->begin(); it != snap->end(); ++it) {
            // 不允許覆蓋 client 自己負責的 key，避免 bridge 誤送
            // {"drone_id":"…"} 之類覆蓋掉真實值
            static const std::set<std::string> reserved =
                {"drone_id", "role", "net_stats", "wifi_stats",
                 "originators", "neighbors", "trans_global", "trans_local"};
            if (reserved.count(it.key())) continue;
            msg.payload[it.key()] = it.value();
        }
    }
}
```

### 3.4 Config 變更

`src/common/types.hpp` 在 `ClientConfig` 加：

```cpp
std::string fc_bind_ip = "0.0.0.0";
int fc_udp_port        = 20000;
int fc_stale_ms        = 5000;
```

`configs/client.json`：

```json
"fc_telemetry": {
  "bind_ip": "0.0.0.0",
  "port": 20000,
  "stale_ms": 5000
}
```

`src/common/config.cpp::loadClientConfig` 加上對應解析（若缺欄位用預設值，向後相容）。

### 3.5 Telemetry size 影響（with zstd）

- 一筆 FC JSON payload 約 150–300 bytes（gps + battery + 未來可能的 attitude）
- 加進 TELEMETRY 後 raw JSON 增量約 200 B；經 `WireFormat::ZSTD_MSGPACK` 壓縮後實際增量預期 < 50 B
- 參考 `2b0d4706` 實測：12-orig + 8-neighbor + net_stats 從 2002 B → 334 B；加 FC 後預估 < 400 B，仍遠低於 KCP MTU 1200 B（單片不分片）
- **完全不需要動 KCP MTU、recv buffer、或 fragment 處理**

### 3.6 CMakeLists.txt

```cmake
add_library(sdr_fc src/fc/fc_telemetry_collector.cpp)
target_link_libraries(sdr_fc PUBLIC nlohmann_json::nlohmann_json spdlog::spdlog)

target_link_libraries(sdr_client PRIVATE sdr_fc)
```

---

## 4. V2 重構方向（不在本次 scope）

V2 會把 `FcTelemetryCollector` 拆成：

- `FcTelemetrySource` interface（純虛 callback，回傳 `nlohmann::json` 或 typed struct）
- `JsonUdpFcSource`（V1 邏輯搬過去）
- `MavlinkUartFcSource`（`/dev/ttyXXX` + termios + `mavlink_parse_char`，解析 `GPS_RAW_INT` / `GLOBAL_POSITION_INT` / `BATTERY_STATUS` / `ATTITUDE` / `HEARTBEAT`）
- `MavlinkUdpFcSource`（UDP MAVLink，給 MAVROS / SITL）
- `FcTelemetryCollector` 變聚合器，跑 source 仲裁：
  - GPS：依 `fix_type`、`sats`、新鮮度
  - Battery：較高更新頻率優先
  - Attitude / mode：直接 last-write-wins

V1 → V2 的相容性保證：
- TELEMETRY payload 中 `gps` / `battery` 等 top-level 欄位的 JSON schema 不變（仍由 bridge / V2 source 對齊）
- `configs/client.json` 改用 `fc_telemetry.sources[]` 陣列；V1 的 flat 欄位視為 `[{type:"json_udp", ...}]` 自動 migrate
- `src/client/main.cpp` 對 collector 的呼叫只剩 `addSource() / start() / latest() / isFresh()`，相容 V1
- 新增 MAVLink lib 依賴包在 `option(ENABLE_MAVLINK)` 後面，不影響現有 build

V2 預期再開一份 `2026MMDD_fc_mavlink_native_plan.md` 處理。

---

## 5. Verification

### 5.1 單元測試

`tests/unit/test_fc_telemetry_collector.cpp`：

1. 起 `FcTelemetryCollector`，bind 到隨機 port（避免衝突）
2. 用 `socket() + sendto()` 送一筆合法 JSON `{"gps":{...},"battery":{...}}`
3. sleep 100ms，呼叫 `latest()` 確認 `gps.latitude` / `battery.voltage` 等 nested 欄位都在
4. 送一筆壞 JSON（亂 byte），確認 `latest()` 仍是上一筆好的
5. 送一筆 top-level 為 array 的 JSON，確認 collector 拒收（`latest()` 不更新）
6. 等 `stale_ms + 100ms`，`isFresh()` 應為 false
7. dtor 應在 < 500ms 內結束（驗證 `stop()` 不會 hang）

### 5.2 端對端測試

```bash
# Terminal 1: 起 server + client
./build/bin/sdr_server --config configs/server.json &
./build/bin/sdr_client --config configs/client.json &

# Terminal 2: 用 fake sender 灌 FC telemetry
python3 scripts/fake_fc_sender.py --target 127.0.0.1:20000 --rate 5

# Terminal 3: 確認 server / questdb 收到 gps + battery 欄位
tail -f /tmp/sdr-server.log | grep -E "gps|battery"
# 或從 backend WS 訂閱看 payload.gps / payload.battery
```

### 5.3 飛行端整合測試（開發後期）

- 在 drone-10 跑 mavlink-router：`UART /dev/ttyTHS0 921600 → UDP 127.0.0.1:14550`
- 中間用 Python bridge 把 MAVLink (`GPS_RAW_INT` + `BATTERY_STATUS`) → JSON → `127.0.0.1:20000`
- 起飛 30 秒，confirm dashboard 上 drone-10 的點會動、電量會跳

---

## 6. Risks & Mitigations

| 風險 | 影響 | Mitigation |
|---|---|---|
| Bridge 沒人寫，沒包 JSON 進來 | client 不會送 `gps` / `battery` 欄位 | V1 提供 `scripts/fake_fc_sender.py` 與 `scripts/mavlink_to_json_bridge.py` 範例 |
| Stale GPS / battery 被當新資料送出 | dashboard 顯示假位置 / 假電量 | `isFresh()` 過濾，server 端再加 `received_at` 時間戳 |
| UDP 20000 已被佔用 | client 起不來 | `start()` 失敗只 warn 不 abort，TELEMETRY 照常送（無 fc 欄位） |
| 高頻率 (>50Hz) FC 灌爆 thread | CPU 上升 | recv loop 只存最新一筆，舊的丟掉；不做 queue |
| Bridge 誤送覆蓋核心欄位（如 `drone_id`）| 假身份 / 假 telemetry | merge 時黑名單過濾 reserved keys（見 §3.3 程式碼） |
| V2 重構時 main.cpp 大改 | 影響其他開發 | V1 介面刻意收斂為 `addSource/start/latest/isFresh`，V2 內部換實作即可 |
| FC payload 過大造成 zstd 壓不動 | TELEMETRY 變大、可能分片 | V1 只接受 nested object，限制單筆 < 2 KB；超過就丟 + warn |

---

## 7. Task Breakdown & Estimated Effort

| # | 工作項 | 檔案 | Est |
|---|---|---|---|
| T1 | 建 `src/fc/` 目錄、collector hpp/cpp 骨架 | `src/fc/fc_telemetry_collector.{hpp,cpp}` | 0.5h |
| T2 | recv loop + JSON parse + mutex snapshot | 同上 | 1h |
| T3 | `ClientConfig` 欄位 + JSON 解析 | `src/common/types.hpp`, `config.cpp` | 0.5h |
| T4 | `configs/client.json` 加 `fc_telemetry` 區塊 | `configs/client.json` | 0.1h |
| T5 | `main.cpp` 整合（啟動 + top-level merge + reserved-key 過濾） | `src/client/main.cpp` | 0.7h |
| T6 | CMakeLists.txt | `CMakeLists.txt` | 0.2h |
| T7 | `scripts/fake_fc_sender.py`（隨機微擾 lat/lon/voltage） | `scripts/` | 0.3h |
| T8 | unit test | `tests/unit/test_fc_telemetry_collector.cpp` | 1h |
| T9 | 本機 e2e 驗證 + log 截圖 | — | 0.5h |
| T10 | 文件更新（README / index.md / log.md） | `docs/` | 0.3h |

**總計：~5.1h**

---

## 8. Acceptance Criteria

- [x] `cmake --build build` 通過、`ctest` 全綠（59/59，含 6 個新 FC collector 測試）
- [x] `python3 scripts/fake_fc_sender.py` 灌資料後，ZMQ PUB 上看到 TELEMETRY top-level 同時含 `gps` 與 `battery` 欄位（與 `net_stats` 同層）— payload 從 383 B → 529 B
- [x] 停止 sender 7 秒後（> stale_ms=5000），sniff 6 秒共 7 筆 TELEMETRY 都沒有 `gps` / `battery`，wire size 回到 222 B
- [x] `fc_udp_port=20000` 被佔用時 client 仍正常啟動，log 一行 warn `bind 0.0.0.0:20000 failed: Address already in use`
- [x] Bridge 送 `{"drone_id":"hijack"}` 不會覆蓋 client 自己填的 `drone_id`（reserved-key 黑名單在 `src/client/main.cpp` 實作；e2e 觀察 drone_id 仍為 `drone-01`）
- [x] `docs/log.md` 補上 `## [2026-05-11] feat | sdr-client FC telemetry UDP source (V1, GPS+Battery)`
- [ ] `docs/wiki/entities/` 補一頁 `fc-telemetry-collector.md`（暫緩 — V2 重構時統一處理）

---

## 9. Decisions

1. **Top-level merge** ✅（2026-05-11 user 確認）—
   `payload.gps` / `payload.battery` 與 `payload.net_stats` 同層；merge 時用 reserved-key 黑名單防止 bridge 誤覆蓋 client 自填欄位。
2. **Bridge 放置位置**：`scripts/mavlink_to_json_bridge.py` 暫放本 repo 當 reference，正式部署 bridge 後續決定。
3. **`fc_stale_ms = 5000`**：5Hz GPS 失聯 1 秒就 25 個 sample 沒進，5 秒對 dashboard 算保守。Battery 通常 1Hz，5 秒一樣 OK。
4. **Reserved keys 黑名單放在 main.cpp**：V1 先放 main.cpp，貼近用法；若 V2 有第二個呼叫點再搬到 collector。

---

## 10. Related Plans

- `20260506_zmq_bridge_compression_plan.md` — sdr_server → bridge.py 之間的 ZMQ pipe 改用 zstd-msgpack（與本 plan 相同 wire format），把 FC + batman 的頻寬壓力延伸到跨機器部署的鏈路上。本 plan 只處理 client → server (KCP)，server → bridge (ZMQ) 的壓縮獨立處理。
