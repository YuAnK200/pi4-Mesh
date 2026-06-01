# SDR Telemetry — API Reference

**Last Updated:** 2026-03-20
**Version:** 1.1 (added `set_role` API)

本文件定義系統中所有元件之間的介面規格。開發者在新增功能或修改 API 時，請同步更新本文件。

---

## 1. System Architecture & Interface Map

```
┌─────────────────────────────────────────────────────────────────────────┐
│ Frontend (Angular)                                                      │
│   CommandService / DroneStateService                                    │
│   ① WS /ws/cmd   ② WS /ws/state                                       │
└────────┬──────────────────┬─────────────────────────────────────────────┘
         │ ①                │ ②
         ▼                  ▼
┌─────────────────────────────────────────────────────────────────────────┐
│ Backend (Python)                                                        │
│   ws_server.py ←→ zmq_handler.py ←→ digital_twin.py                   │
│   ③ ZMQ PUSH :5555    ④ ZMQ SUB :5556                                  │
└────────┬──────────────────┬─────────────────────────────────────────────┘
         │ ③                │ ④
         ▼                  │
┌─────────────────────────────────────────────────────────────────────────┐
│ Gateway (sdr_server, C++)                                               │
│   ZMQ PULL :5555 ←→ KCP Server :12345/UDP ←→ ZMQ PUB :5556            │
│   ⑤ KCP (UDP :12345)                                                   │
└────────┬────────────────────────────────────────────────────────────────┘
         │ ⑤
         ▼
┌─────────────────────────────────────────────────────────────────────────┐
│ Client (sdr_client, C++)                                                │
│   KCPWrapper ←→ CommandExecutor / BatmanCollector / RoleManager        │
└─────────────────────────────────────────────────────────────────────────┘
```

| 介面 # | 方向 | 協定 | 端點 | 定義位置 | 本文件章節 |
|--------|------|------|------|---------|-----------|
| ① | Frontend → Backend | WebSocket | `/ws/cmd` | `ws_server.py:99` | §2 |
| ② | Backend → Frontend | WebSocket | `/ws/state` | `ws_server.py:86` | §3 |
| ③ | Backend → Gateway | ZMQ PUSH | `tcp://:5555` | `zmq_handler.py:97` | §4 |
| ④ | Gateway → Backend | ZMQ PUB | `tcp://:5556` | `zmq_handler.py:66`, `server/main.cpp:178` | §4 |
| ⑤ | Gateway ↔ Client | KCP (UDP) | `:12345` | `common/message.hpp` | §5 |

---

## 2. Interface ①: WebSocket `/ws/cmd` (Frontend → Backend)

**URL:** `ws://<backend_host>:8765/ws/cmd`
**Source file:** `deploy/backend/ws_server.py` → `_handle_cmd()`
**Frontend file:** `frontend/src/app/services/command.service.ts`

Frontend 透過此 endpoint 發送指令，Backend 轉換為 Gateway Message 後經 ZMQ PUSH 轉發。

### 2.1 Action: `cmd` (Remote Shell Execution)

**Request:**
```json
{
  "action": "cmd",
  "target": "10.0.0.101",
  "command": "batctl o",
  "timeout_ms": 30000
}
```

| Field | Type | Required | Default | Description |
|-------|------|----------|---------|-------------|
| `action` | string | ✅ | — | `"cmd"` |
| `target` | string | ✅ | — | Drone bat0 IP |
| `command` | string | ✅ | — | Shell command to execute |
| `timeout_ms` | int | ❌ | 30000 | Execution timeout (clamped to max 60000) |

### 2.2 Action: `set_role` (Mesh Role Assignment)

> ⚠️ **Status: NOT YET IMPLEMENTED** — Backend 目前會回 `"unknown action"`
> 實作計畫見 `docs/20260320_role_management_implementation_plan.md`

**Request:**
```json
{
  "action": "set_role",
  "target": "10.0.0.101",
  "role": "leader"
}
```

| Field | Type | Required | Values | Description |
|-------|------|----------|--------|-------------|
| `action` | string | ✅ | `"set_role"` | — |
| `target` | string | ✅ | — | Drone bat0 IP |
| `role` | string | ✅ | `"leader"`, `"follower"` | Mesh role |

### 2.3 Acknowledgment Response (immediate, all actions)

Backend 收到有效請求後立即回傳：

```json
{
  "status": "sent",
  "id": "a1b2c3d4-e5f6-...",
  "target": "10.0.0.101"
}
```

| Field | Type | Description |
|-------|------|-------------|
| `status` | string | `"sent"` |
| `id` | string | UUID, 用於 correlation (與 drone response 配對) |
| `target` | string | 目標 drone IP |

### 2.4 Completion Response (async, from drone)

Drone 回傳結果後，Backend 透過同一 WebSocket 推送：

```json
{
  "status": "completed",
  "id": "a1b2c3d4-e5f6-...",
  "exit_code": 0,
  "stdout": "hello\n",
  "stderr": "",
  "timed_out": false,
  "duration_ms": 45
}
```

| Field | Type | Description |
|-------|------|-------------|
| `status` | string | `"completed"` |
| `id` | string | 與 ack 的 `id` 相同 |
| `exit_code` | int | 0=success, non-zero=failure |
| `stdout` | string | Command stdout (max 64KB) |
| `stderr` | string | Command stderr |
| `timed_out` | bool | 是否超時 |
| `duration_ms` | int | 執行耗時 (ms) |

### 2.5 Error Response

```json
{
  "error": "target and command required"
}
```

常見 error 字串：
- `"invalid JSON"`
- `"unknown action: xxx"`
- `"target and command required"`
- `"role must be 'leader' or 'follower'"` (set_role)
- `"cmd routing not configured"`

---

## 3. Interface ②: WebSocket `/ws/state` (Backend → Frontend)

**URL:** `ws://<backend_host>:8765/ws/state`
**Source file:** `deploy/backend/ws_server.py` → `_handle_state()`, `broadcast_state()`
**Data source:** `deploy/backend/digital_twin.py` → `DigitalTwin.get_state()`
**Frontend file:** `frontend/src/app/services/websocket.service.ts`
**Broadcast interval:** 100ms (configurable via `STATE_BROADCAST_INTERVAL_MS`)

Client 連線後為 read-only subscriber，Backend 週期性推送 fleet state。

### 3.1 FleetState Payload

```json
{
  "timestamp": 1711000000.123,
  "drone_count": 3,
  "drones": {
    "10.0.0.101": { ... DroneState ... },
    "10.0.0.102": { ... DroneState ... }
  }
}
```

### 3.2 DroneState Object

```json
{
  "drone_ip": "10.0.0.101",
  "drone_id": "drone-01",
  "last_seen": 1711000000.0,
  "mesh_iface": "bat0",
  "online": true,
  "role": "",
  "originators": [ ... ],
  "neighbors": [ ... ],
  "trans_global": [],
  "trans_local": [],
  "originators_ok": true,
  "neighbors_ok": true,
  "trans_global_ok": false,
  "trans_local_ok": false,
  "net_stats": { ... },
  "wifi_stats": [ ... ]
}
```

| Field | Type | Description |
|-------|------|-------------|
| `drone_ip` | string | bat0 IP |
| `drone_id` | string | Config 中設定的名稱 (e.g., `"drone-01"`) |
| `last_seen` | float | Epoch seconds (last telemetry received) |
| `mesh_iface` | string | Batman mesh interface name |
| `online` | bool | `true` if `now - last_seen < 30s` |
| `role` | string | ⚠️ **待實作** `"leader"` / `"follower"` / `""` |
| `originators` | array | Batman originator table (see §3.3) |
| `neighbors` | array | Batman neighbor table (see §3.4) |
| `net_stats` | object | Network interface statistics (see §3.5) |
| `wifi_stats` | array | WiFi RSSI per neighbor (see §3.6) |

### 3.3 Originator Object

```json
{
  "orig_address": "2c:cf:67:de:45:74",
  "neigh_address": "2c:cf:67:de:45:74",
  "hard_ifname": "wlan0",
  "last_seen_msecs": 120,
  "tq": 255,
  "throughput": 58500,
  "best": true
}
```

### 3.4 Neighbor Object

```json
{
  "neigh_address": "2c:cf:67:de:45:74",
  "hard_ifname": "wlan0",
  "last_seen_msecs": 80,
  "throughput": 58500
}
```

### 3.5 NetStats Object

```json
{
  "iface": "bat0",
  "tx_bytes": 123456,
  "rx_bytes": 654321,
  "tx_packets": 100,
  "rx_packets": 200,
  "tx_dropped": 0,
  "rx_dropped": 0,
  "tx_errors": 0,
  "rx_errors": 0
}
```

### 3.6 WifiStationInfo Object

```json
{
  "mac": "2c:cf:67:de:45:74",
  "signal_dbm": -67,
  "tx_bitrate": "78.0 MBit/s",
  "rx_packets": 163672,
  "tx_failed": 0
}
```

---

## 4. Interface ③④: ZMQ (Backend ↔ Gateway)

**PUSH endpoint (③):** `tcp://<gateway>:5555` — Backend → Gateway (commands)
**PUB endpoint (④):** `tcp://<gateway>:5556` — Gateway → Backend (telemetry + responses)
**Source files:**
- Backend: `deploy/backend/zmq_handler.py`
- Gateway: `src/server/main.cpp`

### 4.1 ZMQ PUSH (③): Command Forwarding

Backend 將 WebSocket 收到的指令轉換為 Gateway Message 後以 JSON string 推送。

```json
{
  "type": 2,
  "id": "a1b2c3d4-e5f6-...",
  "target": "10.0.0.101",
  "source": "",
  "payload": {
    "command": "batctl o",
    "timeout_ms": 30000
  }
}
```

Gateway 收到後依 `target` IP 查詢 `ipToConv` map，找到對應 KCP session，原封轉發。

> **重點**: Gateway 不檢查 `payload` 內容，純粹做 IP → KCP conv routing。
> 因此新增 `set_role` 等 action 時，Gateway 不需修改。

### 4.2 ZMQ PUB (④): Telemetry & Response Broadcast

Gateway 透過 ZMQ PUB 發布兩種 topic 的 multipart message：

**Multipart format:** `[topic_string, message_json_string]`

#### Topic: `telemetry`

```
Frame 1: "telemetry"
Frame 2: (Gateway Message JSON with source IP injected)
```

```json
{
  "type": 1,
  "id": "",
  "target": "",
  "source": "10.0.0.101",
  "payload": {
    "drone_id": "drone-01",
    "mesh_iface": "bat0",
    "originators": [...],
    "neighbors": [...],
    "net_stats": {...},
    "wifi_stats": [...]
  }
}
```

Backend 的 `zmq_handler.py` 收到後：
- 取 `msg["source"]` 作為 drone IP key
- 取 `msg["payload"]` 傳給 `digital_twin.update_telemetry(source_ip, payload)`

#### Topic: `cmd_resp`

```
Frame 1: "cmd_resp"
Frame 2: (Gateway Message JSON)
```

```json
{
  "type": 3,
  "id": "a1b2c3d4-e5f6-...",
  "target": "",
  "source": "10.0.0.101",
  "payload": {
    "exit_code": 0,
    "stdout": "...",
    "stderr": "",
    "timed_out": false,
    "truncated": false,
    "duration_ms": 45
  }
}
```

Backend 收到後透過 `ws_server.send_cmd_response(msg)` 以 `id` 配對原始 WS client 回傳。

---

## 5. Interface ⑤: KCP Message Protocol (Gateway ↔ Client)

**Transport:** UDP port 12345, KCP reliable layer
**Source files:**
- Protocol: `src/common/message.hpp` / `message.cpp`
- Gateway: `src/server/main.cpp`
- Client: `src/client/main.cpp`

### 5.1 Message Envelope

所有 KCP 訊息都使用統一的 JSON envelope：

```json
{
  "type": <uint8>,
  "id": "<correlation_id>",
  "target": "<ip>",
  "source": "<ip>",
  "payload": { ... }
}
```

| Field | Type | Description |
|-------|------|-------------|
| `type` | uint8 | MessageType enum (see §5.2) |
| `id` | string | Correlation ID (sender 產生, response 原封回傳) |
| `target` | string | 目標 IP (Gateway 用來 routing) |
| `source` | string | 來源 IP (Gateway 在 outbound 時注入) |
| `payload` | object | Type-specific payload |

### 5.2 MessageType Enum

定義於 `src/common/message.hpp:10-16`：

| Value | Name | Direction | Description |
|-------|------|-----------|-------------|
| 1 | `TELEMETRY` | Client → Gateway | 週期性遙測資料 |
| 2 | `CMD_REQUEST` | Gateway → Client | 執行指令 (shell 或 structured action) |
| 3 | `CMD_RESPONSE` | Client → Gateway | 指令執行結果 |
| 10 | `REGISTER` | Client → Gateway | 首次註冊 |
| 11 | `REGISTER_ACK` | Gateway → Client | 註冊確認 |

### 5.3 REGISTER (type=10)

Client 啟動後每 2 秒發送，直到收到 ACK。

```json
{
  "type": 10,
  "payload": {
    "drone_id": "drone-01",
    "ip": "10.0.0.101",
    "hostname": "sdr-node-1"
  }
}
```

### 5.4 REGISTER_ACK (type=11)

```json
{
  "type": 11,
  "payload": {
    "status": "ok"
  }
}
```

### 5.5 TELEMETRY (type=1)

Client 每 `send_interval_ms` (預設 1000ms) 發送一次。

```json
{
  "type": 1,
  "payload": {
    "drone_id": "drone-01",
    "mesh_iface": "bat0",
    "role": "",
    "originators": [ ... ],
    "neighbors": [ ... ],
    "originators_ok": true,
    "neighbors_ok": true,
    "trans_global": [],
    "trans_local": [],
    "trans_global_ok": false,
    "trans_local_ok": false,
    "net_stats": {
      "iface": "bat0",
      "tx_bytes": 123456,
      "rx_bytes": 654321,
      "tx_packets": 100,
      "rx_packets": 200,
      "tx_dropped": 0,
      "rx_dropped": 0,
      "tx_errors": 0,
      "rx_errors": 0
    },
    "wifi_stats": [
      {"mac": "2c:cf:67:de:45:74", "signal_dbm": -67, "tx_bitrate": "78.0 MBit/s", "rx_packets": 1000, "tx_failed": 0}
    ]
  }
}
```

> **Note:** `role` 欄位尚未實作，目前 telemetry 不包含此欄位。

### 5.6 CMD_REQUEST (type=2)

Gateway 將 ZMQ PULL 收到的指令轉發給目標 drone。

#### Action: Generic Shell Command (default)

```json
{
  "type": 2,
  "id": "a1b2c3d4-...",
  "target": "10.0.0.101",
  "payload": {
    "command": "batctl o",
    "timeout_ms": 30000
  }
}
```

Client 處理位置: `src/client/main.cpp:192-212`
- 取 `payload["command"]` 執行 shell command
- 回傳 CMD_RESPONSE

#### Action: set_role (⚠️ 待實作)

```json
{
  "type": 2,
  "id": "a1b2c3d4-...",
  "target": "10.0.0.101",
  "payload": {
    "action": "set_role",
    "role": "leader"
  }
}
```

Client 應依 `payload["action"]` dispatch:
- `"set_role"` → RoleManager
- (無 action 或其他) → 既有 shell exec 路徑

### 5.7 CMD_RESPONSE (type=3)

```json
{
  "type": 3,
  "id": "a1b2c3d4-...",
  "payload": {
    "exit_code": 0,
    "stdout": "...",
    "stderr": "",
    "timed_out": false,
    "truncated": false,
    "duration_ms": 45
  }
}
```

Gateway 收到後注入 `source` IP，以 ZMQ PUB topic `"cmd_resp"` 發布。

---

## 6. Client Config Format

**File:** `configs/client.json`
**Loader:** `src/common/config.cpp` → `Config::loadClientConfig()`
**Type:** `src/common/types.hpp` → `ClientConfig`

```json
{
  "kcp": {
    "mtu": 1200,
    "nodelay": 1,
    "interval_ms": 10,
    "resend": 2,
    "nc": 1,
    "sndwnd": 128,
    "rcvwnd": 128
  },
  "client": {
    "server_ip": "192.168.1.100",
    "server_port": 12345,
    "send_interval_ms": 1000,
    "mesh_interface": "bat0",
    "drone_id": "drone-01",
    "batctl_path": "/usr/sbin/batctl",
    "collect_trans_global": false,
    "collect_trans_local": false,
    "role": ""
  }
}
```

| Field | Type | Default | Description |
|-------|------|---------|-------------|
| `server_ip` | string | `"127.0.0.1"` | Gateway IP |
| `server_port` | int | 12345 | Gateway KCP port |
| `send_interval_ms` | int | 1000 | Telemetry interval |
| `mesh_interface` | string | `"mesh0"` | Batman mesh interface (for conv derivation) |
| `drone_id` | string | `""` | Unique drone name |
| `batctl_path` | string | `"/usr/sbin/batctl"` | Path to batctl binary |
| `collect_trans_global` | bool | false | Collect translation table (global) |
| `collect_trans_local` | bool | false | Collect translation table (local) |
| `role` | string | `""` | ⚠️ **待實作** Persisted role (`"leader"` / `"follower"` / `""`) |

---

## 7. Server Config Format

**File:** `configs/server.json`
**Loader:** `src/common/config.cpp` → `Config::loadServerConfig()`

```json
{
  "kcp": {
    "mtu": 1200,
    "nodelay": 1,
    "interval_ms": 10,
    "resend": 2,
    "nc": 1,
    "sndwnd": 128,
    "rcvwnd": 128
  },
  "server": {
    "bind_ip": "0.0.0.0",
    "bind_port": 12345
  },
  "zmq": {
    "pull_endpoint": "tcp://127.0.0.1:5555",
    "pub_endpoint": "tcp://0.0.0.0:5556"
  }
}
```

---

## 8. Port Summary

| Port | Protocol | Component | Direction | Description |
|------|----------|-----------|-----------|-------------|
| 12345 | UDP | sdr_server | bidirectional | KCP reliable transport |
| 5555 | TCP | sdr_server | inbound | ZMQ PULL (receive commands) |
| 5556 | TCP | sdr_server | outbound | ZMQ PUB (publish telemetry + responses) |
| 8765 | TCP | backend.py | bidirectional | WebSocket server |
| 4200 | TCP | Angular dev | outbound | Frontend dev server |

---

## Appendix: Change Log

| Date | Author | Change |
|------|--------|--------|
| 2026-02-11 | — | Initial protocol: TELEMETRY, CMD_REQUEST/RESPONSE, REGISTER |
| 2026-03-05 | — | Added `net_stats` to telemetry payload |
| 2026-03-12 | — | Added `wifi_stats` to telemetry payload |
| 2026-03-20 | Amp | Created API_REFERENCE.md; documented `set_role` API (pending impl) |
