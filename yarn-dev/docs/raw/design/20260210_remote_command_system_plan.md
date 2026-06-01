# 遠端指令執行系統 — 實作計畫書

**日期**: 2026-02-10
**狀態**: 📋 待實作
**前置完成**: Batman Telemetry Collector (commit `667bbcef`)
**專案路徑**: `sdr-telemetry/`

---

## 0. 目標摘要

在現有 KCP 遙測系統之上，建構完整的 **遠端指令執行機制**：

- **地面站 (Gateway)**: C++ daemon，透過 ZMQ 接收指令、廣播結果，橋接 KCP
- **CLI 工具**: Python，可互動式下達指令、觀看回報
- **Python Backend**: 也能透過 ZMQ PUSH 發送指令 (與 CLI 共用同一個 PULL endpoint)
- **無人機端 (Drone Client)**: 接收指令、執行、回傳結果

最終資料流：

```
┌──────────────────────────────────────────────────────────────────────────┐
│                           地面站 (Ground Station)                        │
│                                                                          │
│  ┌──────────────┐     ┌──────────────────────────┐     ┌──────────────┐ │
│  │ Python CLI   │     │   C++ Gateway (sdr_server)│     │  Telegraf    │ │
│  │              │     │                          │     │              │ │
│  │ PUSH ──────────────▶ PULL                     │     │  SUB ◀───────┤ │
│  │ SUB  ◀──────────────  PUB                     │     │     topic:   │ │
│  │ filter:      │     │                          │     │  "telemetry" │ │
│  │ "cmd_response"│     │     KCP ◀──────▶ UDP     │     │              │ │
│  └──────────────┘     └──────────┬───────────────┘     └──────────────┘ │
│                                  │                                       │
│  ┌──────────────┐                │                     ┌──────────────┐ │
│  │ Python       │                │                     │  InfluxDB    │ │
│  │ Backend      │                │                     │  (via        │ │
│  │              │                │                     │   Telegraf)  │ │
│  │ PUSH ──────────────▶ (同上 PULL)                    │              │ │
│  │ SUB  ◀──────────────  (同上 PUB)                    └──────────────┘ │
│  │ filter:      │                                                        │
│  │ "cmd_response"│                                                       │
│  │ "telemetry"  │                                                        │
│  └──────────────┘                                                        │
└──────────────────────────────────────────────────────────────────────────┘
                                   │ SDR Mesh (UDP/KCP)
                                   ▼
┌──────────────────────────────────────────────────────────────────────────┐
│                           無人機 (Drone)                                  │
│  ┌──────────────────────────────────────────────────────────────────┐   │
│  │ C++ Client (sdr_client)                                         │   │
│  │                                                                  │   │
│  │ ┌─────────────┐   ┌──────────────────┐   ┌──────────────────┐  │   │
│  │ │ KCP recv    │──▶│ CommandExecutor   │──▶│ KCP send         │  │   │
│  │ │(cmd_request)│   │ popen + timeout   │   │(cmd_response)    │  │   │
│  │ └─────────────┘   └──────────────────┘   └──────────────────┘  │   │
│  │                                                                  │   │
│  │ ┌─────────────────────────┐                                     │   │
│  │ │ BatmanCollector         │───▶ KCP send (telemetry)            │   │
│  │ │ (existing, 定期蒐集)    │                                     │   │
│  │ └─────────────────────────┘                                     │   │
│  └──────────────────────────────────────────────────────────────────┘   │
└──────────────────────────────────────────────────────────────────────────┘
```

---

## 1. ZMQ 架構設計

### 1.1 為什麼選 PULL + PUB (兩個 socket)

| 替代方案 | 問題 |
|----------|------|
| 單一 PUB/SUB | PUB/SUB 是單向的，CLI 無法反向發指令給 Gateway |
| ROUTER/DEALER | 過度複雜，且無法 broadcast (每個 subscriber 需 identity) |
| REQ/REP | 同步阻塞，不適合同時收 telemetry |
| **PULL + PUB** | **PULL 支援多 PUSH 來源 (CLI + Python Backend)，PUB 支援多 SUB 消費者 (Telegraf + CLI + Backend)** |

### 1.2 Socket 配置

| Socket | Type | Address | 方向 | 說明 |
|--------|------|---------|------|------|
| Gateway PULL | `ZMQ_PULL` | `ipc:///tmp/sdr_cmd.ipc` | CLI/Backend → Gateway | 接收指令 |
| Gateway PUB | `ZMQ_PUB` | `ipc:///tmp/sdr_pub.ipc` | Gateway → All Subscribers | 廣播 telemetry + cmd_response |

### 1.3 Topic 規範

PUB socket 使用 ZMQ multi-part message，第一個 frame 是 topic string：

| Topic | 內容 | 訂閱者 |
|-------|------|--------|
| `telemetry` | batman-adv 遙測資料 (從 drone 透過 KCP 傳來) | Telegraf, Python Backend |
| `cmd_response` | 指令執行結果 (從 drone 透過 KCP 回傳) | CLI, Python Backend |

SUB filter 範例：
- CLI 只需要 `cmd_response` → `zmq_setsockopt(sub, ZMQ_SUBSCRIBE, "cmd_response", 12)`
- Telegraf 只需要 `telemetry` → `zmq_setsockopt(sub, ZMQ_SUBSCRIBE, "telemetry", 9)`
- Python Backend 兩個都要 → subscribe 兩次

---

## 2. 訊息協議 (Message Protocol)

### 2.1 JSON Envelope

所有 KCP 訊息使用統一的 JSON envelope：

```json
{
  "type": "telemetry|cmd_request|cmd_response",
  "id": "unique-message-id",
  "ts": 1707400000000,
  "payload": { ... }
}
```

| 欄位 | 型別 | 說明 |
|------|------|------|
| `type` | string | 訊息類型：`telemetry`, `cmd_request`, `cmd_response` |
| `id` | string | 唯一訊息 ID，用於追蹤 request/response 配對。格式：`"cmd_{seq}"` 或 `"tel_{seq}"` |
| `ts` | uint64 | 發送端的 UNIX timestamp (毫秒) |
| `payload` | object | 依 type 不同的內容 |

### 2.2 各 type 的 payload 定義

#### `cmd_request` (Gateway → Drone via KCP)

```json
{
  "type": "cmd_request",
  "id": "cmd_42",
  "ts": 1707400000000,
  "payload": {
    "cmd": "batctl meshif bat0 oj",
    "timeout_ms": 5000
  }
}
```

| payload 欄位 | 型別 | 說明 |
|--------------|------|------|
| `cmd` | string | 要在 drone 上執行的 shell 指令 |
| `timeout_ms` | uint32 | 指令執行超時 (毫秒)，預設 5000 |

#### `cmd_response` (Drone → Gateway via KCP)

```json
{
  "type": "cmd_response",
  "id": "cmd_42",
  "ts": 1707400001000,
  "payload": {
    "exit_code": 0,
    "stdout": "[{\"orig_address\":\"02:ba:00:00:01:01\",...}]",
    "stderr": "",
    "elapsed_ms": 123
  }
}
```

| payload 欄位 | 型別 | 說明 |
|--------------|------|------|
| `exit_code` | int | 程式返回碼 (0=成功) |
| `stdout` | string | 標準輸出 (可能很大，注意 KCP MTU 分片) |
| `stderr` | string | 標準錯誤 |
| `elapsed_ms` | uint32 | 實際執行時間 (毫秒) |

#### `telemetry` (Drone → Gateway via KCP)

Payload 就是現有的 `BatmanCollector::toJson()` 輸出，包在 envelope 裡：

```json
{
  "type": "telemetry",
  "id": "tel_99",
  "ts": 1707400000000,
  "payload": {
    "timestamp_ms": 1707400000000,
    "mesh_iface": "bat0",
    "originators": [...],
    "neighbors": [...],
    "trans_global": [...],
    "trans_local": [...],
    "originators_ok": true,
    "neighbors_ok": true,
    "trans_global_ok": true,
    "trans_local_ok": true
  }
}
```

### 2.3 ZMQ 訊息格式

ZMQ PUB 發送 multi-part message：

```
Frame 0: topic string (e.g., "telemetry" or "cmd_response")
Frame 1: JSON payload string (整個 envelope JSON)
```

ZMQ PULL 接收單一 frame：

```
Frame 0: JSON payload string (cmd_request envelope)
```

---

## 3. 實作任務 (Implementation Tasks)

### 任務 1: Message Protocol — `src/common/message.hpp` + `src/common/message.cpp`

**目的**: 統一訊息序列化/反序列化，server 和 client 共用。

**新增檔案**:
- `sdr-telemetry/src/common/message.hpp`
- `sdr-telemetry/src/common/message.cpp`

**API 設計**:

```cpp
// message.hpp
#pragma once

#include <string>
#include <cstdint>

namespace sdr {

enum class MessageType {
    TELEMETRY,
    CMD_REQUEST,
    CMD_RESPONSE,
    UNKNOWN
};

struct CmdRequest {
    std::string cmd;
    uint32_t timeout_ms = 5000;
};

struct CmdResponse {
    int exit_code = -1;
    std::string stdout_str;
    std::string stderr_str;
    uint32_t elapsed_ms = 0;
};

struct MessageEnvelope {
    MessageType type = MessageType::UNKNOWN;
    std::string id;
    uint64_t ts = 0;
    std::string payload_json;  // raw JSON of payload
};

class Message {
public:
    // 序列化
    static std::string serializeCmdRequest(const std::string& id, const CmdRequest& req);
    static std::string serializeCmdResponse(const std::string& id, const CmdResponse& resp);
    static std::string serializeTelemetry(const std::string& id, const std::string& payload_json);

    // 反序列化
    static MessageEnvelope deserialize(const std::string& json);

    // payload 解析
    static CmdRequest parseCmdRequest(const std::string& payload_json);
    static CmdResponse parseCmdResponse(const std::string& payload_json);

    // 工具
    static std::string generateId(const std::string& prefix);  // e.g., "cmd_1", "tel_42"
    static uint64_t currentTimestampMs();
    static std::string messageTypeToString(MessageType type);
    static MessageType stringToMessageType(const std::string& str);
};

}  // namespace sdr
```

**實作要點**:

- 沿用現有 codebase 的手寫 JSON 序列化風格 (參考 `batman_collector.cpp` 的 `escapeJson`, `extractString`, `extractUint32` 等)
- **不引入 nlohmann/json**，保持與現有 code 一致 (全專案都是手寫 JSON parser)
- `generateId()` 使用 static atomic counter：`static std::atomic<uint64_t> seq{0}; return prefix + "_" + std::to_string(seq++);`
- `currentTimestampMs()` 使用 `std::chrono::system_clock`

**修改 CMakeLists.txt**: 將 `src/common/message.cpp` 加入 `sdr_common` STATIC library：

```cmake
add_library(sdr_common STATIC
    src/common/config.cpp
    src/common/message.cpp    # 新增
)
```

**測試**: 新增 `tests/unit/message_test.cpp`

```cpp
TEST(MessageTest, SerializeDeserializeCmdRequest) {
    sdr::CmdRequest req;
    req.cmd = "batctl meshif bat0 oj";
    req.timeout_ms = 3000;

    std::string json = sdr::Message::serializeCmdRequest("cmd_1", req);
    auto envelope = sdr::Message::deserialize(json);

    EXPECT_EQ(envelope.type, sdr::MessageType::CMD_REQUEST);
    EXPECT_EQ(envelope.id, "cmd_1");
    EXPECT_GT(envelope.ts, 0u);

    auto parsed = sdr::Message::parseCmdRequest(envelope.payload_json);
    EXPECT_EQ(parsed.cmd, "batctl meshif bat0 oj");
    EXPECT_EQ(parsed.timeout_ms, 3000u);
}

TEST(MessageTest, SerializeDeserializeCmdResponse) {
    sdr::CmdResponse resp;
    resp.exit_code = 0;
    resp.stdout_str = "[{\"key\":\"value\"}]";
    resp.stderr_str = "";
    resp.elapsed_ms = 150;

    std::string json = sdr::Message::serializeCmdResponse("cmd_1", resp);
    auto envelope = sdr::Message::deserialize(json);

    EXPECT_EQ(envelope.type, sdr::MessageType::CMD_RESPONSE);
    EXPECT_EQ(envelope.id, "cmd_1");

    auto parsed = sdr::Message::parseCmdResponse(envelope.payload_json);
    EXPECT_EQ(parsed.exit_code, 0);
    EXPECT_EQ(parsed.stdout_str, "[{\"key\":\"value\"}]");
    EXPECT_EQ(parsed.elapsed_ms, 150u);
}

TEST(MessageTest, SerializeDeserializeTelemetry) {
    std::string payload = "{\"mesh_iface\":\"bat0\",\"originators\":[]}";
    std::string json = sdr::Message::serializeTelemetry("tel_1", payload);

    auto envelope = sdr::Message::deserialize(json);
    EXPECT_EQ(envelope.type, sdr::MessageType::TELEMETRY);
    EXPECT_EQ(envelope.id, "tel_1");
}

TEST(MessageTest, EscapeSpecialCharacters) {
    sdr::CmdResponse resp;
    resp.exit_code = 0;
    resp.stdout_str = "line1\nline2\ttab \"quoted\"";
    resp.stderr_str = "";

    std::string json = sdr::Message::serializeCmdResponse("cmd_2", resp);
    auto envelope = sdr::Message::deserialize(json);
    auto parsed = sdr::Message::parseCmdResponse(envelope.payload_json);

    EXPECT_EQ(parsed.stdout_str, "line1\nline2\ttab \"quoted\"");
}

TEST(MessageTest, GenerateId) {
    auto id1 = sdr::Message::generateId("cmd");
    auto id2 = sdr::Message::generateId("cmd");
    EXPECT_NE(id1, id2);  // 每次遞增
    EXPECT_TRUE(id1.substr(0, 4) == "cmd_");
}
```

加入 `tests/CMakeLists.txt`：

```cmake
add_executable(unit_tests
    unit/kcp_wrapper_test.cpp
    unit/message_test.cpp      # 新增
)
```

---

### 任務 2: Command Executor — `src/command/command_executor.hpp` + `src/command/command_executor.cpp`

**目的**: 在 drone 端安全地執行 shell 指令，帶超時控制，收集 stdout/stderr。

**新增檔案**:
- `sdr-telemetry/src/command/command_executor.hpp`
- `sdr-telemetry/src/command/command_executor.cpp`

**API 設計**:

```cpp
// command_executor.hpp
#pragma once

#include "../common/message.hpp"
#include <string>
#include <cstdint>

namespace sdr {

struct ExecutorConfig {
    uint32_t default_timeout_ms = 5000;       // 預設超時
    uint32_t max_timeout_ms = 30000;          // 最大允許超時
    size_t max_output_bytes = 65536;          // stdout/stderr 最大擷取量 (64KB)
};

class CommandExecutor {
public:
    explicit CommandExecutor(const ExecutorConfig& config = ExecutorConfig{});
    ~CommandExecutor() = default;

    /**
     * 執行指令並回傳結果
     * @param request 指令請求
     * @return 執行結果 (exit_code, stdout, stderr, elapsed_ms)
     */
    CmdResponse execute(const CmdRequest& request);

    const ExecutorConfig& getConfig() const { return config_; }

private:
    ExecutorConfig config_;
};

}  // namespace sdr
```

**實作要點**:

- 使用 `fork()` + `exec()` + `pipe()` 取代 `popen()`，原因：
  - `popen()` 只能讀 stdout，無法分開讀 stderr
  - `popen()` 無法實現真正的超時 kill
- 流程：
  1. 建立兩組 pipe (stdout_pipe, stderr_pipe)
  2. `fork()` 子程序
  3. 子程序：`dup2()` 重導向 stdout/stderr → pipe write end，`execl("/bin/sh", "sh", "-c", cmd, NULL)`
  4. 父程序：`select()`/`poll()` 非阻塞讀取兩個 pipe，帶超時
  5. 超時處理：先 `kill(pid, SIGTERM)`，等 100ms，若仍在則 `kill(pid, SIGKILL)`
  6. `waitpid()` 取得 exit code
- `max_output_bytes` 限制：超過就截斷並在 stderr 附加 `"[output truncated]"`
- elapsed_ms: `std::chrono::steady_clock` 測量

**CMakeLists.txt**: 新增 `sdr_command` static library：

```cmake
# ---------------------------------------------------------
# Command Executor Library
# ---------------------------------------------------------
add_library(sdr_command STATIC
    src/command/command_executor.cpp
)
target_include_directories(sdr_command PUBLIC
    ${CMAKE_SOURCE_DIR}/src
)
target_link_libraries(sdr_command PUBLIC sdr_common)
```

**測試**: 新增 `tests/unit/command_executor_test.cpp`

```cpp
TEST(CommandExecutorTest, SimpleCommand) {
    sdr::CommandExecutor executor;
    sdr::CmdRequest req;
    req.cmd = "echo hello";
    req.timeout_ms = 5000;

    auto resp = executor.execute(req);
    EXPECT_EQ(resp.exit_code, 0);
    EXPECT_EQ(resp.stdout_str, "hello\n");
    EXPECT_TRUE(resp.stderr_str.empty());
    EXPECT_GT(resp.elapsed_ms, 0u);
}

TEST(CommandExecutorTest, StderrCapture) {
    sdr::CommandExecutor executor;
    sdr::CmdRequest req;
    req.cmd = "echo error >&2";
    req.timeout_ms = 5000;

    auto resp = executor.execute(req);
    EXPECT_EQ(resp.exit_code, 0);
    EXPECT_TRUE(resp.stdout_str.empty());
    EXPECT_EQ(resp.stderr_str, "error\n");
}

TEST(CommandExecutorTest, NonZeroExitCode) {
    sdr::CommandExecutor executor;
    sdr::CmdRequest req;
    req.cmd = "exit 42";
    req.timeout_ms = 5000;

    auto resp = executor.execute(req);
    EXPECT_EQ(resp.exit_code, 42);
}

TEST(CommandExecutorTest, Timeout) {
    sdr::CommandExecutor executor;
    sdr::CmdRequest req;
    req.cmd = "sleep 10";
    req.timeout_ms = 500;  // 0.5 秒就超時

    auto resp = executor.execute(req);
    EXPECT_NE(resp.exit_code, 0);  // 被 kill 的程序不會回 0
    EXPECT_LT(resp.elapsed_ms, 2000u);  // 不應等到 10 秒
}

TEST(CommandExecutorTest, MultiLineOutput) {
    sdr::CommandExecutor executor;
    sdr::CmdRequest req;
    req.cmd = "echo line1; echo line2; echo line3";
    req.timeout_ms = 5000;

    auto resp = executor.execute(req);
    EXPECT_EQ(resp.exit_code, 0);
    EXPECT_EQ(resp.stdout_str, "line1\nline2\nline3\n");
}

TEST(CommandExecutorTest, MaxTimeoutClamping) {
    sdr::ExecutorConfig config;
    config.max_timeout_ms = 10000;
    sdr::CommandExecutor executor(config);

    sdr::CmdRequest req;
    req.cmd = "echo test";
    req.timeout_ms = 999999;  // 超過 max，應被 clamp

    auto resp = executor.execute(req);
    EXPECT_EQ(resp.exit_code, 0);
    // timeout 被 clamp 到 10000ms，但指令很快結束
}
```

加入 `tests/CMakeLists.txt`：

```cmake
add_executable(unit_tests
    unit/kcp_wrapper_test.cpp
    unit/message_test.cpp
    unit/command_executor_test.cpp    # 新增
)
target_link_libraries(unit_tests PRIVATE
    sdr_kcp
    sdr_common
    sdr_command        # 新增
    GTest::gtest_main
)
```

---

### 任務 3: Gateway 改寫 — `src/server/main.cpp`

**目的**: 將現有的 echo server 改為 ZMQ-KCP bridge gateway daemon。

**修改檔案**: `sdr-telemetry/src/server/main.cpp` (完全改寫)

**系統依賴**:

需安裝 ZMQ 開發套件：
```bash
# Ubuntu/Debian
sudo apt install libzmq3-dev

# 驗證
pkg-config --libs libzmq   # 應輸出 -lzmq
```

cppzmq 是 header-only，放到 third_party：
```bash
# 下載 cppzmq header
mkdir -p sdr-telemetry/third_party/cppzmq
wget -O sdr-telemetry/third_party/cppzmq/zmq.hpp \
  https://raw.githubusercontent.com/zeromq/cppzmq/v4.10.0/zmq.hpp
wget -O sdr-telemetry/third_party/cppzmq/zmq_addon.hpp \
  https://raw.githubusercontent.com/zeromq/cppzmq/v4.10.0/zmq_addon.hpp
```

**新的 server/main.cpp 邏輯**:

```
main():
  1. parseServerArgs(argc, argv)  — 沿用現有，新增 ZMQ 相關參數
  2. 建立 KCPWrapper (server mode, bind_port)
  3. 建立 ZMQ context
  4. 建立 ZMQ PULL socket, bind("ipc:///tmp/sdr_cmd.ipc")
  5. 建立 ZMQ PUB socket, bind("ipc:///tmp/sdr_pub.ipc")
  6. 設定 PULL socket 為 non-blocking (ZMQ_RCVTIMEO = 0)

  main loop (while g_running):
    // --- KCP 側 ---
    a. kcp.update()
    b. while kcp.recv(msg) > 0:
       - deserialize envelope
       - if type == "telemetry":
           zmq_pub.send("telemetry", msg)   // multi-part: topic + json
           log "[Gateway] Telemetry forwarded"
       - if type == "cmd_response":
           zmq_pub.send("cmd_response", msg) // multi-part: topic + json
           log "[Gateway] CmdResponse id={id} exit={exit_code}"

    // --- ZMQ 側 ---
    c. while zmq_pull.recv(cmd_json, ZMQ_DONTWAIT):
       - validate JSON (至少有 type, id, payload.cmd)
       - kcp.send(cmd_json)   // 直接轉發給 drone
       - log "[Gateway] CmdRequest id={id} cmd={cmd}"

    d. sleep 10ms
```

**ServerConfig 擴充** (`src/common/types.hpp`):

```cpp
struct ServerConfig {
    std::string bind_ip = "0.0.0.0";
    int bind_port = 12345;
    KCPConfig kcp;

    // 新增 ZMQ 配置
    std::string zmq_pull_addr = "ipc:///tmp/sdr_cmd.ipc";
    std::string zmq_pub_addr = "ipc:///tmp/sdr_pub.ipc";
};
```

**CLI 參數** (新增):

```
--zmq-pull ADDR    ZMQ PULL 地址 (預設: ipc:///tmp/sdr_cmd.ipc)
--zmq-pub ADDR     ZMQ PUB 地址 (預設: ipc:///tmp/sdr_pub.ipc)
```

**重點注意**:
- Gateway **不需要 stdin** (daemon 模式)
- ZMQ PULL 使用 `ZMQ_DONTWAIT` 非阻塞接收
- PUB 發送使用 multi-part message (`zmq::send_multipart`)
- ZMQ context 在 main scope，RAII 自動清理
- Gateway 收到的 telemetry/cmd_response 原封不動轉發 (不解析 payload 細節)
- 只做格式驗證：確認 JSON 有 `"type"` 欄位

---

### 任務 4: Client 改寫 — `src/client/main.cpp`

**目的**: 在現有 telemetry 發送之外，加入 cmd_request 接收與執行機制。

**修改檔案**: `sdr-telemetry/src/client/main.cpp`

**新的 main loop 邏輯**:

```
main():
  1. parseClientArgs(argc, argv)
  2. 建立 KCPWrapper (client mode)
  3. 建立 BatmanCollector (existing)
  4. 建立 CommandExecutor (新增)

  main loop (while g_running):
    a. kcp.update()

    // --- 定期發送 telemetry (existing) ---
    b. if (now - lastSendTime >= sendInterval):
       - batman.collect()
       - 用 Message::serializeTelemetry() 包成 envelope
       - kcp.send(envelope_json)

    // --- 檢查 incoming messages (改寫) ---
    c. while kcp.recv(msg) > 0:
       - envelope = Message::deserialize(msg)
       - if type == CMD_REQUEST:
           - req = Message::parseCmdRequest(envelope.payload_json)
           - log "[Client] Executing: {req.cmd}"
           - resp = executor.execute(req)
           - resp_json = Message::serializeCmdResponse(envelope.id, resp)
           - kcp.send(resp_json)
           - log "[Client] Done: exit={resp.exit_code} elapsed={resp.elapsed_ms}ms"
       - else:
           - log "[Client] Unknown message type: {type}"

    d. sleep 10ms
```

**關鍵改變**:

1. **移除** "Echo" 相關 log（不再是 echo client）
2. **telemetry 使用 envelope**: 現有的 `BatmanCollector::toJson()` 結果要包在 `Message::serializeTelemetry()` 裡面
3. **新增 cmd_request 處理**: 收到指令 → 執行 → 回傳結果
4. **指令執行是同步的**: 在 main loop 中直接呼叫 `executor.execute()`，這會阻塞直到指令完成或超時。因為 drone 端一次只執行一個指令是合理的。

**注意**:
- 現有 `batman.collect()` 本身就是同步的 (popen batctl)，加入 cmd_request handler 不會改變架構
- 如果 cmd 執行時間較長 (例如 5 秒)，telemetry 發送會延遲——這是可接受的，因為指令執行頻率低
- `executor.execute()` 有超時保護，不會永遠阻塞

---

### 任務 5: Python CLI — `scripts/sdr_cli.py`

**目的**: 獨立的 CLI 工具，操作者可以互動式地對 drone 下指令。

**新增檔案**: `sdr-telemetry/scripts/sdr_cli.py`

**Python 依賴**: `pyzmq`

```bash
pip install pyzmq
```

**功能**:

```
用法: python3 sdr_cli.py [選項] <command>
      python3 sdr_cli.py --interactive

選項:
  --push-addr ADDR    ZMQ PUSH 地址 (預設: ipc:///tmp/sdr_cmd.ipc)
  --sub-addr ADDR     ZMQ SUB 地址 (預設: ipc:///tmp/sdr_pub.ipc)
  --timeout SEC       等待回應超時秒數 (預設: 10)
  --interactive, -i   互動模式 (持續接受輸入)
  --subscribe TOPIC   額外訂閱 topic (可多次指定，預設只訂閱 cmd_response)
  --monitor           監控模式：只訂閱並印出所有訊息 (不發送)
```

**範例用法**:

```bash
# 單次指令
python3 sdr_cli.py "batctl meshif bat0 oj"
# 輸出:
# [CMD] Sent cmd_request id=cmd_1 cmd="batctl meshif bat0 oj"
# [RSP] id=cmd_1 exit=0 elapsed=120ms
# [STDOUT]
# [{...originator data...}]

# 互動模式
python3 sdr_cli.py -i
# > batctl meshif bat0 oj
# [CMD] Sent cmd_request id=cmd_1 ...
# [RSP] ...
# > uptime
# [CMD] Sent cmd_request id=cmd_2 ...
# [RSP] ...
# > quit

# 監控所有 telemetry
python3 sdr_cli.py --monitor --subscribe telemetry --subscribe cmd_response
```

**實作要點**:

```python
#!/usr/bin/env python3
"""SDR Telemetry CLI — Remote Command Execution Tool"""

import zmq
import json
import sys
import time
import argparse
from typing import Optional

class SdrCli:
    def __init__(self, push_addr: str, sub_addr: str, timeout_sec: float = 10.0):
        self.ctx = zmq.Context()

        # PUSH socket: 發送指令給 Gateway
        self.push = self.ctx.socket(zmq.PUSH)
        self.push.connect(push_addr)

        # SUB socket: 接收 Gateway 廣播
        self.sub = self.ctx.socket(zmq.SUB)
        self.sub.connect(sub_addr)
        self.sub.subscribe(b"cmd_response")  # 預設只訂閱回應

        self.timeout_sec = timeout_sec
        self._seq = 0

    def send_command(self, cmd: str, timeout_ms: int = 5000) -> Optional[dict]:
        """發送指令並等待回應"""
        self._seq += 1
        msg_id = f"cmd_{self._seq}"

        envelope = {
            "type": "cmd_request",
            "id": msg_id,
            "ts": int(time.time() * 1000),
            "payload": {
                "cmd": cmd,
                "timeout_ms": timeout_ms
            }
        }

        self.push.send_string(json.dumps(envelope))
        print(f"[CMD] Sent {msg_id} cmd=\"{cmd}\"")

        # 等待對應 id 的回應
        deadline = time.time() + self.timeout_sec
        while time.time() < deadline:
            try:
                topic = self.sub.recv_string(flags=zmq.NOBLOCK)
                payload = self.sub.recv_string()
                resp = json.loads(payload)
                if resp.get("id") == msg_id:
                    return resp
            except zmq.Again:
                time.sleep(0.01)

        print(f"[TIMEOUT] No response for {msg_id}")
        return None

    def monitor(self, topics: list):
        """監控模式：持續印出訂閱的訊息"""
        for topic in topics:
            self.sub.subscribe(topic.encode())

        print(f"[MONITOR] Subscribing to: {topics}")
        while True:
            topic = self.sub.recv_string()
            payload = self.sub.recv_string()
            print(f"[{topic}] {payload}")

    def close(self):
        self.push.close()
        self.sub.close()
        self.ctx.term()
```

**注意事項**:
- ZMQ PUSH `connect()` 到 Gateway 的 PULL `bind()` 地址
- ZMQ SUB `connect()` 到 Gateway 的 PUB `bind()` 地址
- `send_command()` 發送後等待相同 `id` 的回應 (忽略其他 id 的回應)
- 互動模式使用 `input()` 讀取使用者輸入
- 監控模式使用 blocking recv

---

### 任務 6: CMakeLists.txt 整體修改

**修改檔案**: `sdr-telemetry/CMakeLists.txt`

**變更清單**:

```cmake
# 1. 尋找 ZMQ (在 Third-party 區段之後加入)
# ---------------------------------------------------------
# Third-party: ZeroMQ
# ---------------------------------------------------------
find_package(PkgConfig REQUIRED)
pkg_check_modules(ZMQ REQUIRED libzmq)

# cppzmq header-only (放在 third_party/cppzmq/)
# 如果系統有安裝 cppzmq-dev 也可以用 find_package(cppzmq)

# 2. 修改 sdr_common，加入 message.cpp
add_library(sdr_common STATIC
    src/common/config.cpp
    src/common/message.cpp    # 新增
)
target_include_directories(sdr_common PUBLIC
    ${CMAKE_SOURCE_DIR}/src
)

# 3. 新增 sdr_command library
add_library(sdr_command STATIC
    src/command/command_executor.cpp
)
target_include_directories(sdr_command PUBLIC
    ${CMAKE_SOURCE_DIR}/src
)
target_link_libraries(sdr_command PUBLIC sdr_common)

# 4. 修改 sdr_server，加入 ZMQ 連結
add_executable(sdr_server
    src/server/main.cpp
)
target_include_directories(sdr_server PRIVATE
    ${ZMQ_INCLUDE_DIRS}
    ${CMAKE_SOURCE_DIR}/third_party/cppzmq     # zmq.hpp
)
target_link_libraries(sdr_server PRIVATE
    sdr_kcp
    sdr_common
    ${ZMQ_LIBRARIES}    # -lzmq
)

# 5. 修改 sdr_client，加入 sdr_command
add_executable(sdr_client
    src/client/main.cpp
)
target_link_libraries(sdr_client PRIVATE
    sdr_kcp
    sdr_common
    sdr_batman
    sdr_command          # 新增
)

# 6. 修改 install，加入 Python CLI
install(TARGETS sdr_server sdr_client
    RUNTIME DESTINATION bin
)
install(PROGRAMS scripts/sdr_cli.py
    DESTINATION bin
    RENAME sdr_cli
)
```

**third_party 目錄結構** (新增):

```
sdr-telemetry/third_party/
├── kcp/
│   └── ikcp.c, ikcp.h     # 已存在
└── cppzmq/
    ├── zmq.hpp             # 新增 (下載)
    └── zmq_addon.hpp       # 新增 (下載)
```

---

### 任務 7: 建置、測試、驗收

#### 7.1 系統安裝前置

```bash
# libzmq 開發套件
sudo apt install libzmq3-dev

# 驗證
pkg-config --cflags --libs libzmq
# 預期輸出: -I/usr/include -lzmq

# Python ZMQ
pip install pyzmq
```

#### 7.2 下載 cppzmq header

```bash
cd sdr-telemetry
mkdir -p third_party/cppzmq
wget -q -O third_party/cppzmq/zmq.hpp \
  https://raw.githubusercontent.com/zeromq/cppzmq/v4.10.0/zmq.hpp
wget -q -O third_party/cppzmq/zmq_addon.hpp \
  https://raw.githubusercontent.com/zeromq/cppzmq/v4.10.0/zmq_addon.hpp
```

#### 7.3 編譯

```bash
cd sdr-telemetry
rm -rf build && mkdir build && cd build
cmake -DCMAKE_BUILD_TYPE=Release ..
make -j$(nproc)
```

**預期輸出**:
- `build/bin/sdr_server` — Gateway daemon
- `build/bin/sdr_client` — Drone client
- `build/bin/unit_tests` — 單元測試
- `build/bin/integration_tests` — 整合測試

#### 7.4 單元測試

```bash
cd build
./bin/unit_tests --gtest_filter="*Message*:*CommandExecutor*"
```

**預期**: 所有 Message 和 CommandExecutor 測試通過。

#### 7.5 整合測試 (本地環回)

**Terminal 1: 啟動 Gateway**
```bash
./build/bin/sdr_server --port 12345
```

預期輸出:
```
========================================
    SDR Telemetry Gateway (KCP+ZMQ)
========================================
  Bind Port:  12345
  ZMQ PULL:   ipc:///tmp/sdr_cmd.ipc
  ZMQ PUB:    ipc:///tmp/sdr_pub.ipc
========================================
[Gateway] Listening...
```

**Terminal 2: 啟動 Drone Client**
```bash
./build/bin/sdr_client --server-ip 127.0.0.1 --interval 2000
```

預期輸出:
```
========================================
    SDR Telemetry Client (KCP)
    + Batman-adv Mesh Telemetry
    + Remote Command Executor
========================================
[Client] Connected to 127.0.0.1:12345
[Client] Sending telemetry #1 (256 bytes) [o:0 n:0 tg:0 tl:0]
```

**Terminal 3: 用 CLI 發指令**
```bash
python3 scripts/sdr_cli.py "echo hello world"
```

預期輸出:
```
[CMD] Sent cmd_1 cmd="echo hello world"
[RSP] id=cmd_1 exit=0 elapsed=5ms
[STDOUT]
hello world
```

**Terminal 4: 監控 telemetry**
```bash
python3 scripts/sdr_cli.py --monitor --subscribe telemetry
```

預期輸出 (每 2 秒一筆):
```
[MONITOR] Subscribing to: ['telemetry']
[telemetry] {"type":"telemetry","id":"tel_1","ts":1707400000000,"payload":{...}}
[telemetry] {"type":"telemetry","id":"tel_2","ts":1707400002000,"payload":{...}}
```

#### 7.6 邊界測試

| 測試項目 | 方法 | 預期結果 |
|----------|------|----------|
| 超時指令 | `python3 sdr_cli.py "sleep 30"` (timeout 5s) | 回傳 exit_code != 0，elapsed < 6s |
| 大量輸出 | `python3 sdr_cli.py "cat /dev/urandom | head -c 100000 | base64"` | 輸出被截斷到 max_output_bytes |
| 不存在指令 | `python3 sdr_cli.py "nonexistent_command_xyz"` | exit_code = 127, stderr 有 "not found" |
| Gateway 重啟 | kill sdr_server → restart | IPC socket 被清理重建，CLI 自動重連 |
| 多 CLI 同時 | 兩個 CLI 各發一個指令 | 兩個都收到正確回應 (PULL 負載平衡) |

#### 7.7 CTest 執行

```bash
cd build
ctest --output-on-failure
```

**預期**: 所有測試通過 (原有 9 個 + 新增的 message + executor 測試)。

---

## 4. 檔案變更總覽

### 新增檔案

| 檔案 | 類型 | 說明 |
|------|------|------|
| `src/common/message.hpp` | C++ Header | 訊息協議 (envelope serialize/deserialize) |
| `src/common/message.cpp` | C++ Source | 訊息協議實作 |
| `src/command/command_executor.hpp` | C++ Header | 指令執行器 (fork+exec+pipe+timeout) |
| `src/command/command_executor.cpp` | C++ Source | 指令執行器實作 |
| `scripts/sdr_cli.py` | Python | CLI 工具 (ZMQ PUSH+SUB) |
| `third_party/cppzmq/zmq.hpp` | C++ Header | cppzmq header-only library |
| `third_party/cppzmq/zmq_addon.hpp` | C++ Header | cppzmq addon (multi-part message) |
| `tests/unit/message_test.cpp` | C++ Test | Message 單元測試 |
| `tests/unit/command_executor_test.cpp` | C++ Test | CommandExecutor 單元測試 |

### 修改檔案

| 檔案 | 變更 |
|------|------|
| `CMakeLists.txt` | 加入 ZMQ 依賴、sdr_command library、修改 sdr_server/sdr_client link |
| `src/common/types.hpp` | ServerConfig 加入 zmq_pull_addr, zmq_pub_addr |
| `src/common/config.cpp` | 解析新的 CLI 參數 (--zmq-pull, --zmq-pub) |
| `src/server/main.cpp` | 完全改寫：echo → ZMQ-KCP bridge gateway |
| `src/client/main.cpp` | 加入 cmd_request handler + telemetry envelope |
| `tests/CMakeLists.txt` | 加入新的測試檔案、link sdr_command |
| `configs/server.json` | 加入 zmq 配置區段 |

### 不修改的檔案 (確認)

| 檔案 | 原因 |
|------|------|
| `src/kcp/kcp_wrapper.hpp/cpp` | KCP 層不需要改動 |
| `src/batman/batman_collector.hpp/cpp` | Batman 收集器不需要改動 |
| `third_party/kcp/ikcp.c/h` | KCP 核心不需要改動 |
| `cmake/CompilerOptions.cmake` | 編譯選項不需要改動 |

---

## 5. 執行順序建議

```
任務 1 (message)
    ↓
任務 2 (executor)     ← 依賴 message 的 CmdRequest/CmdResponse struct
    ↓
任務 6 (CMake)        ← 先把 build system 改好，確保能編譯
    ↓
任務 3 (gateway)      ← 依賴 message + zmq
任務 4 (client)       ← 依賴 message + executor，可與 task 3 平行
    ↓
任務 5 (python cli)   ← 獨立，但需要 gateway 跑起來做驗收
    ↓
任務 7 (測試驗收)
```

建議合併為三個 commit：

1. `feat(sdr-protocol): Add message envelope and command executor`
   - 任務 1 + 任務 2 + 相關測試
2. `feat(sdr-gateway): Rewrite server as ZMQ-KCP bridge gateway`
   - 任務 3 + 任務 6 (CMake) + config 修改
3. `feat(sdr-command): Add remote command execution to client and CLI`
   - 任務 4 + 任務 5 + 整合測試

---

## 6. 背景知識補充

### 6.1 ZMQ Socket 類型對照

```
PUSH ──▶ PULL    單向、多對一、負載平衡 (round-robin)
PUB  ──▶ SUB     單向、一對多、topic filter、broadcast

我們的組合:
  CLI (PUSH) ──────────▶ Gateway (PULL)     多對一收指令
  Backend (PUSH) ──────▶ Gateway (PULL)     同上
  Gateway (PUB) ────────▶ CLI (SUB)         廣播結果
                ────────▶ Backend (SUB)     同上
                ────────▶ Telegraf (SUB)    同上
```

### 6.2 ZMQ IPC vs TCP

| 方面 | IPC (Unix Domain Socket) | TCP |
|------|--------------------------|-----|
| 效能 | 最快 (kernel bypass) | 較慢 (TCP stack) |
| 跨機器 | 不行 | 可以 |
| 權限 | 檔案系統權限 | 防火牆 |
| 我們用 | **IPC** (Gateway 和 CLI 在同一台地面站) | 未來擴充 |

如需跨機器，只需改地址：`ipc:///tmp/sdr_cmd.ipc` → `tcp://0.0.0.0:5555`

### 6.3 KCP 分片

KCP MTU = 1200 bytes。如果 cmd_response 的 stdout 很大 (例如 `batctl oj` 在大型 mesh 網路可能回傳 5KB+)，KCP 會自動分片傳送。接收端 `ikcp_recv()` 會自動重組。不需要在 application 層處理分片。

但要注意 KCP send window (`sndwnd=128`) 限制了 in-flight 封包數，超大回應可能導致暫時背壓。`max_output_bytes = 64KB` 是合理的上限。

### 6.4 cppzmq 基本用法

```cpp
#include <zmq.hpp>
#include <zmq_addon.hpp>  // for multipart

// Context (一個 process 一個)
zmq::context_t ctx(1);

// PUB socket
zmq::socket_t pub(ctx, zmq::socket_type::pub);
pub.bind("ipc:///tmp/sdr_pub.ipc");

// 發送 multi-part message
zmq::multipart_t msg;
msg.addstr("telemetry");     // topic (frame 0)
msg.addstr(json_string);      // payload (frame 1)
msg.send(pub);

// PULL socket (non-blocking)
zmq::socket_t pull(ctx, zmq::socket_type::pull);
pull.bind("ipc:///tmp/sdr_cmd.ipc");
pull.set(zmq::sockopt::rcvtimeo, 0);  // non-blocking

zmq::message_t recv_msg;
auto result = pull.recv(recv_msg, zmq::recv_flags::dontwait);
if (result.has_value()) {
    std::string cmd_json(static_cast<char*>(recv_msg.data()), recv_msg.size());
    // process cmd_json...
}
```

### 6.5 pyzmq 基本用法

```python
import zmq

ctx = zmq.Context()

# PUSH (connect 到 Gateway 的 PULL)
push = ctx.socket(zmq.PUSH)
push.connect("ipc:///tmp/sdr_cmd.ipc")
push.send_string(json.dumps(envelope))

# SUB (connect 到 Gateway 的 PUB)
sub = ctx.socket(zmq.SUB)
sub.connect("ipc:///tmp/sdr_pub.ipc")
sub.subscribe(b"cmd_response")  # topic filter

topic = sub.recv_string()      # "cmd_response"
payload = sub.recv_string()    # JSON string
```

### 6.6 fork/exec/pipe 指令執行流程

```
父程序                              子程序
───────                            ───────
pipe(stdout_fd)
pipe(stderr_fd)
fork() ────────────────────────▶  fork()
  │                                 │
  │ close write ends                │ close read ends
  │                                 │ dup2(stdout_fd[1], STDOUT)
  │                                 │ dup2(stderr_fd[1], STDERR)
  │                                 │ execl("/bin/sh", "-c", cmd)
  │                                 │
  │ poll(stdout_fd[0],              │ (執行指令...)
  │      stderr_fd[0],              │ (寫入 stdout/stderr)
  │      timeout)                   │
  │                                 │ exit(code)
  │ read stdout/stderr              │
  │ waitpid() → exit code           │
  ▼                                 ▼
```

---

## 7. configs/server.json 更新

```json
{
  "kcp": {
    "conv": 287454020,
    "mtu": 1200,
    "nodelay": 1,
    "interval_ms": 10,
    "resend": 2,
    "nc": 1,
    "sndwnd": 128,
    "rcvwnd": 128
  },
  "server": {
    "bind_port": 12345,
    "bind_ip": "0.0.0.0"
  },
  "zmq": {
    "pull_addr": "ipc:///tmp/sdr_cmd.ipc",
    "pub_addr": "ipc:///tmp/sdr_pub.ipc"
  }
}
```

---

## 8. 安全考量

| 風險 | 緩解 |
|------|------|
| 任意指令執行 | 目前 MVP 不限制。未來可加入白名單機制 (`allowed_commands`) |
| IPC socket 權限 | 確保 `/tmp/sdr_*.ipc` 的權限僅限 operator group |
| 大量輸出 DoS | `max_output_bytes` 截斷保護 |
| 指令超時 | `max_timeout_ms` 上限保護，SIGTERM → SIGKILL 雙重機制 |
| Fork bomb | 超時機制可 kill，但不防止瞬間 fork。未來可用 cgroup |

---

## 9. 參考文件

- [KCP 實作報告](./20260208_kcp_implementation_report.md)
- [Batman Telemetry 設計](./20260208_batman_telemetry_design.md)
- [Telemetry Server V2 (Telegraf Edition)](./20260208_telemetry_server_v2.md)
- [ZeroMQ Guide](https://zguide.zeromq.org/)
- [cppzmq GitHub](https://github.com/zeromq/cppzmq)
- [pyzmq Documentation](https://pyzmq.readthedocs.io/)
