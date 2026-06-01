# Role Management (Leader/Follower) Implementation Plan

**Date:** 2026-03-20
**Status:** Draft
**Author:** Amp
**Scope:** End-to-end role assignment: Angular UI → Backend WS → Gateway → sdr_client → batctl

---

## 1. Background

SRS FR-ROLE-01/02/03 定義了 Mesh 網路中的 Leader/Follower 角色管理需求。Leader 節點作為 batman-adv gateway（`gw_mode server`），Follower 節點作為 client（`gw_mode client`）。

### 1.1 Current Status

| Layer | 檔案 | 狀態 | 說明 |
|-------|------|------|------|
| **Frontend UI** | `manage.component.html/ts` | ✅ Done | Role Configuration tab, Leader/Follower 按鈕 |
| **Frontend Service** | `command.service.ts` | ✅ Done | `setRole(target, role)` → `{action:"set_role"}` |
| **Frontend Model** | `drone.model.ts` | ⚠️ Partial | `CommandRequest.role?` 存在，`DroneState.role?` 缺失 |
| **Backend WS** | `ws_server.py` | ❌ Gap | 只處理 `action:"cmd"`，`set_role` 會回 "unknown action" |
| **Backend Digital Twin** | `digital_twin.py` | ❌ Gap | `DroneState` 無 `role` 欄位 |
| **Gateway (sdr_server)** | `src/server/main.cpp` | ✅ OK | 純透傳 `CMD_REQUEST`，不需修改 |
| **Client (sdr_client)** | `src/client/main.cpp` | ❌ Gap | `CMD_REQUEST` 只走 generic shell exec |
| **Config Persistence** | `types.hpp`, `config.cpp` | ❌ Gap | 無 `role` 欄位，無持久化機制 |
| **Telemetry Report** | `src/client/main.cpp` | ❌ Gap | Telemetry 不包含 role 資訊 |

### 1.2 Data Flow Overview

```
Angular UI (manage page)
    │ WebSocket /ws/cmd
    │ {"action":"set_role", "target":"10.0.0.101", "role":"leader"}
    ▼
ws_server.py ─── validate role ∈ {leader, follower}
    │ cmd_callback → zmq_handler.send_command()
    │ {type:2, id:uuid, target:"10.0.0.101", payload:{action:"set_role", role:"leader"}}
    ▼
zmq_handler.py (ZMQ PUSH)
    │
    ▼
sdr_server (Gateway)
    │ Route by target IP → KCP session
    ▼
sdr_client (Drone)
    │ CMD_REQUEST handler → dispatch by payload.action
    │ ├── "set_role" → RoleManager::applyRole()
    │ │   ├── batctl gw_mode server/client
    │ │   └── persist to config JSON
    │ └── (default) → CommandExecutor::execute() (existing shell exec)
    │
    │ CMD_RESPONSE {action:"set_role", role:"leader", status:"ok"}
    ▼
sdr_server (Gateway) → ZMQ PUB "cmd_resp"
    │
    ▼
zmq_handler.py (ZMQ SUB) → ws_server.py → Angular UI
```

---

## 2. Design Decisions

### 2.1 Message Type: 重用 CMD_REQUEST vs 新增 SET_ROLE

| 方案 | 優點 | 缺點 |
|------|------|------|
| **A: 重用 CMD_REQUEST (type=2)** | 不改 MessageType enum、Gateway 不需改、現有 routing 全通 | payload 需用 `action` 欄位 dispatch |
| **B: 新增 SET_ROLE (type=20)** | 語意明確 | 需改 message.hpp、Gateway routing、backend 建新 topic |

**決定: 方案 A** — 重用 `CMD_REQUEST`，在 `payload.action` 欄位區分。理由：
1. Gateway 純透傳，不需修改
2. ZMQ topic 可沿用 `cmd_resp`
3. 最小改動原則

### 2.2 Role Persistence 位置

| 方案 | 路徑 | 說明 |
|------|------|------|
| **A: 寫入現有 client config** | `configs/client.json` | 直接在 `"client"` 區塊加 `"role"` |
| **B: 獨立 mesh config 檔** | `/etc/mesh/config.json` | SDS 定義的路徑 |

**決定: 方案 A** — 寫入現有 client config JSON。理由：
1. 已有 `Config::loadClientConfig()` 基礎設施
2. 啟動時自動讀取，不需額外 module
3. 嵌入式部署時可用 `--config /etc/sdr-telemetry/client.json` 指定路徑

### 2.3 Role 值定義

```
"leader"   → batctl gw_mode server
"follower" → batctl gw_mode client
""         → (unset) 不執行 batctl gw_mode，保持系統預設
```

---

## 3. API Specification

### 3.1 WebSocket API: `set_role`

**Endpoint:** `ws://<host>:8765/ws/cmd`

**Request:**
```json
{
  "action": "set_role",
  "target": "10.0.0.101",
  "role": "leader"
}
```

| Field | Type | Required | Description |
|-------|------|----------|-------------|
| `action` | string | ✅ | 固定值 `"set_role"` |
| `target` | string | ✅ | 目標 drone IP (bat0 IP) |
| `role` | string | ✅ | `"leader"` 或 `"follower"` |

**Acknowledgment Response (immediate):**
```json
{
  "status": "sent",
  "id": "a1b2c3d4-...",
  "target": "10.0.0.101"
}
```

**Completion Response (async, from drone):**
```json
{
  "status": "completed",
  "id": "a1b2c3d4-...",
  "exit_code": 0,
  "stdout": "server",
  "stderr": "",
  "timed_out": false,
  "duration_ms": 45
}
```

**Error Response:**
```json
{
  "error": "role must be 'leader' or 'follower'"
}
```

### 3.2 Gateway Message Format (ZMQ PUSH → KCP)

使用現有 `CMD_REQUEST` (type=2)，payload 新增 `action` 欄位：

```json
{
  "type": 2,
  "id": "a1b2c3d4-...",
  "target": "10.0.0.101",
  "source": "",
  "payload": {
    "action": "set_role",
    "role": "leader"
  }
}
```

### 3.3 Drone CMD_RESPONSE Format

```json
{
  "type": 3,
  "id": "a1b2c3d4-...",
  "target": "",
  "source": "",
  "payload": {
    "action": "set_role",
    "role": "leader",
    "exit_code": 0,
    "stdout": "server",
    "stderr": "",
    "timed_out": false,
    "duration_ms": 45
  }
}
```

### 3.4 Telemetry Payload 新增欄位

在現有 TELEMETRY (type=1) payload 中新增：

```json
{
  "drone_id": "drone-01",
  "mesh_iface": "bat0",
  "role": "leader",
  "originators": [...],
  "neighbors": [...],
  "net_stats": {...},
  "wifi_stats": [...]
}
```

| Field | Type | Description |
|-------|------|-------------|
| `role` | string | 當前角色 `"leader"` / `"follower"` / `""` (unset) |

---

## 4. Module Implementation Details

### 4.1 Module M1: Backend `ws_server.py` — set_role Action Handler

**檔案:** `deploy/backend/ws_server.py`
**改動位置:** `_handle_cmd()` method, line ~111

**變更說明:**

在現有 `if action != "cmd":` 分支之前，加入 `set_role` 處理邏輯。重構為 `action` dispatch：

```python
# In _handle_cmd():
action = cmd.get("action")

if action == "cmd":
    # ... existing logic (lines 116-146) ...

elif action == "set_role":
    target = cmd.get("target", "")
    role = cmd.get("role", "")

    if not target:
        await ws.send(json.dumps({"error": "target required"}))
        continue

    if role not in ("leader", "follower"):
        await ws.send(json.dumps({"error": "role must be 'leader' or 'follower'"}))
        continue

    msg_id = str(uuid.uuid4())
    gateway_msg = {
        "type": 2,  # CMD_REQUEST
        "id": msg_id,
        "target": target,
        "source": "",
        "payload": {
            "action": "set_role",
            "role": role,
        },
    }

    if self._cmd_callback:
        await self._cmd_callback(gateway_msg)
        self._pending_cmds[msg_id] = ws
        await ws.send(json.dumps({
            "status": "sent",
            "id": msg_id,
            "target": target,
        }))
        logger.info("Role set forwarded: %s → %s (id=%s)", role, target, msg_id)
    else:
        await ws.send(json.dumps({"error": "cmd routing not configured"}))

else:
    await ws.send(json.dumps({"error": f"unknown action: {action}"}))
    continue
```

**獨立測試方案:**

```bash
# 1. 啟動 backend (或 mock Gateway)
cd deploy && docker-compose up -d backend

# 2. 用 Python script 測試 WebSocket
python3 deploy/tests/test_set_role.py --ws ws://127.0.0.1:8765
```

新增測試檔案 `deploy/tests/test_set_role.py`（見 Section 5.1）。

---

### 4.2 Module M2: C++ `RoleManager` — Role Application Logic

**新檔案:**
- `src/command/role_manager.hpp`
- `src/command/role_manager.cpp`

**設計:** 封裝 role→batctl 指令映射、config 持久化，可獨立於 client main 測試。

```cpp
// src/command/role_manager.hpp
#pragma once

#include "command_executor.hpp"
#include <nlohmann/json.hpp>
#include <string>

namespace sdr {

struct RoleResult {
    bool success = false;
    std::string role;           // applied role
    std::string batctl_output;  // stdout from batctl
    std::string error;          // error message if failed
    uint32_t duration_ms = 0;
};

class RoleManager {
public:
    /// @param batctl_path  Path to batctl binary (e.g., "/usr/sbin/batctl")
    /// @param mesh_iface   Batman mesh interface (e.g., "bat0")
    /// @param config_path  Path to client config JSON for persistence
    explicit RoleManager(const std::string& batctl_path = "/usr/sbin/batctl",
                         const std::string& mesh_iface = "bat0",
                         const std::string& config_path = "");

    /// Apply role: run batctl gw_mode and persist to config
    /// @param role "leader" or "follower"
    /// @return RoleResult with success/failure details
    RoleResult applyRole(const std::string& role);

    /// Get current role from config (empty if unset)
    std::string currentRole() const { return current_role_; }

    /// Load persisted role from config file (call on startup)
    /// @return loaded role string, empty if not set
    std::string loadPersistedRole();

    /// Map role name to batctl gw_mode argument
    /// "leader" → "server", "follower" → "client"
    static std::string roleToBatctlMode(const std::string& role);

    /// Validate role value
    static bool isValidRole(const std::string& role);

private:
    std::string batctl_path_;
    std::string mesh_iface_;
    std::string config_path_;
    std::string current_role_;
    CommandExecutor executor_;

    /// Persist role to config JSON file
    bool persistRole(const std::string& role);
};

}  // namespace sdr
```

```cpp
// src/command/role_manager.cpp
#include "role_manager.hpp"
#include <spdlog/spdlog.h>
#include <fstream>

namespace sdr {

RoleManager::RoleManager(const std::string& batctl_path,
                         const std::string& mesh_iface,
                         const std::string& config_path)
    : batctl_path_(batctl_path)
    , mesh_iface_(mesh_iface)
    , config_path_(config_path)
{}

bool RoleManager::isValidRole(const std::string& role) {
    return role == "leader" || role == "follower";
}

std::string RoleManager::roleToBatctlMode(const std::string& role) {
    if (role == "leader") return "server";
    if (role == "follower") return "client";
    return "";
}

RoleResult RoleManager::applyRole(const std::string& role) {
    RoleResult result;
    result.role = role;

    if (!isValidRole(role)) {
        result.error = "invalid role: " + role;
        return result;
    }

    // Execute: batctl meshif <iface> gw_mode <server|client>
    std::string mode = roleToBatctlMode(role);
    std::string cmd = batctl_path_ + " meshif " + mesh_iface_ + " gw_mode " + mode;
    spdlog::info("[RoleManager] Executing: {}", cmd);

    auto exec_result = executor_.execute(cmd, 10000);
    result.duration_ms = exec_result.duration_ms;
    result.batctl_output = exec_result.stdout_data;

    if (exec_result.exit_code != 0) {
        result.error = "batctl failed (exit=" + std::to_string(exec_result.exit_code)
                     + "): " + exec_result.stderr_data;
        spdlog::error("[RoleManager] {}", result.error);
        return result;
    }

    // Persist to config file
    if (!config_path_.empty()) {
        if (!persistRole(role)) {
            result.error = "batctl OK but config persistence failed";
            spdlog::warn("[RoleManager] {}", result.error);
            // Still consider success — batctl applied
        }
    }

    current_role_ = role;
    result.success = true;
    spdlog::info("[RoleManager] Role set to '{}' (gw_mode {})", role, mode);
    return result;
}

std::string RoleManager::loadPersistedRole() {
    if (config_path_.empty()) return "";

    std::ifstream file(config_path_);
    if (!file.is_open()) return "";

    auto j = nlohmann::json::parse(file, nullptr, false);
    if (j.is_discarded()) return "";

    if (j.contains("client") && j["client"].contains("role")) {
        current_role_ = j["client"]["role"].get<std::string>();
        return current_role_;
    }
    return "";
}

bool RoleManager::persistRole(const std::string& role) {
    // Read existing config
    nlohmann::json j;
    {
        std::ifstream file(config_path_);
        if (file.is_open()) {
            j = nlohmann::json::parse(file, nullptr, false);
            if (j.is_discarded()) j = nlohmann::json::object();
        }
    }

    // Update role field
    if (!j.contains("client")) {
        j["client"] = nlohmann::json::object();
    }
    j["client"]["role"] = role;

    // Write back
    std::ofstream out(config_path_);
    if (!out.is_open()) {
        spdlog::error("[RoleManager] Cannot write config: {}", config_path_);
        return false;
    }
    out << j.dump(2) << std::endl;
    return true;
}

}  // namespace sdr
```

**Build 整合 (`CMakeLists.txt`):**

將 `role_manager.cpp` 加入現有 `sdr_command` library：

```cmake
add_library(sdr_command STATIC
    src/command/command_executor.cpp
    src/command/role_manager.cpp        # 新增
)
target_link_libraries(sdr_command PUBLIC nlohmann_json spdlog::spdlog)  # 新增依賴
```

**獨立測試方案:**

新增 `tests/unit/role_manager_test.cpp`（見 Section 5.2）。

---

### 4.3 Module M3: C++ `types.hpp` + `config.cpp` — Role Field in ClientConfig

**檔案:** `src/common/types.hpp`

**變更:** `ClientConfig` struct 新增 `role` 欄位：

```cpp
struct ClientConfig {
    // ... existing fields ...
    std::string role = "";  // "leader", "follower", or "" (unset)
};
```

**檔案:** `src/common/config.cpp`

**變更:** `loadClientConfig()` 新增 role 讀取：

```cpp
// In loadClientConfig(), after existing client fields:
if (c.contains("role")) config.role = c["role"].get<std::string>();
```

**獨立測試方案:**

在現有 `tests/unit/` 新增 config 測試，或加入 `message_test.cpp`。可驗證 JSON round-trip 含 role 欄位。

---

### 4.4 Module M4: Client `main.cpp` — set_role Dispatch + Startup Apply

**檔案:** `src/client/main.cpp`

**變更 1: CMD_REQUEST handler 增加 set_role dispatch (line ~192)**

```cpp
case sdr::MessageType::CMD_REQUEST: {
    std::string action = msg->payload.value("action", "");

    if (action == "set_role") {
        // ----- set_role handler -----
        std::string role = msg->payload.value("role", "");
        spdlog::info("[Client] set_role request: {}", role);

        auto role_result = role_manager.applyRole(role);

        sdr::Message resp;
        resp.type = sdr::MessageType::CMD_RESPONSE;
        resp.id = msg->id;
        resp.payload = {
            {"action", "set_role"},
            {"role", role_result.role},
            {"exit_code", role_result.success ? 0 : 1},
            {"stdout", role_result.batctl_output},
            {"stderr", role_result.error},
            {"timed_out", false},
            {"duration_ms", role_result.duration_ms}
        };
        client.send(resp.serialize());
    } else {
        // ----- existing generic shell exec path -----
        std::string cmd = msg->payload.value("command", "");
        uint32_t cmd_timeout = msg->payload.value("timeout_ms", 30000);
        spdlog::info("[Client] Executing command: {}", cmd);
        auto result = executor.execute(cmd, cmd_timeout);
        // ... existing response code ...
    }
    break;
}
```

**變更 2: 啟動時載入 persisted role 並 apply**

在 main loop 開始前：

```cpp
// Create role manager
sdr::RoleManager role_manager(
    config.batctl_path,
    config.mesh_interface,   // "bat0" or "mesh0"
    config_file_path         // path to client.json
);

// Apply persisted role on startup
std::string persisted_role = role_manager.loadPersistedRole();
if (!persisted_role.empty()) {
    spdlog::info("[Client] Applying persisted role: {}", persisted_role);
    auto result = role_manager.applyRole(persisted_role);
    if (!result.success) {
        spdlog::warn("[Client] Failed to apply persisted role: {}", result.error);
    }
}
```

**變更 3: Telemetry 包含 role (line ~234)**

```cpp
msg.payload["role"] = role_manager.currentRole();
```

**獨立測試方案:**

此模組依賴系統環境（KCP、batctl），需以 integration test 驗證。見 Section 5.4。

---

### 4.5 Module M5: Digital Twin — Track Role State

**檔案:** `deploy/backend/digital_twin.py`

**變更:** `DroneState` 新增 `role` 欄位：

```python
@dataclass
class DroneState:
    # ... existing fields ...
    role: str = ""  # "leader", "follower", or "" (unset)

    def to_dict(self) -> dict[str, Any]:
        return {
            # ... existing fields ...
            "role": self.role,
            "online": (time.time() - self.last_seen) < 30,
        }
```

`update_telemetry()` 新增：

```python
d.role = payload.get("role", d.role)
```

**獨立測試方案:**

新增 `deploy/tests/test_digital_twin_role.py`（見 Section 5.3）。

---

### 4.6 Module M6: Frontend Model — DroneState.role

**檔案:** `frontend/src/app/models/drone.model.ts`

**變更:** `DroneState` interface 新增：

```typescript
export interface DroneState {
  // ... existing fields ...
  role?: string;       // "leader", "follower", or undefined
}
```

**檔案:** `frontend/src/app/pages/manage/manage.component.html`

**變更:** Role tab 增加目前角色顯示：

```html
<div class="role-row">
  <div class="role-info">
    <span class="drone-icon" [class.online]="drone.online">●</span>
    <span class="drone-ip">{{ drone.drone_ip }}</span>
    <span class="role-badge" *ngIf="drone.role">{{ drone.role }}</span>
  </div>
  <!-- ... existing buttons ... -->
</div>
```

**獨立測試方案:**

Frontend build check (`npm run build`)。視覺驗證可透過 `npm start` 手動確認。

---

## 5. Test Plan

### 5.1 Test T1: Backend WebSocket `set_role` (Python)

**檔案:** `deploy/tests/test_set_role.py`

```python
#!/usr/bin/env python3
"""
Test set_role WebSocket action.

Prerequisites:
  - Backend running: cd deploy && docker-compose up -d backend
  - OR: cd deploy/backend && python3 backend.py

Usage:
  python3 test_set_role.py --ws ws://127.0.0.1:8765
"""

import argparse
import asyncio
import json
import sys
import websockets


async def test_set_role_valid(ws_url: str) -> bool:
    """Test valid set_role request → expect 'sent' ack."""
    print("\n[T1.1] Valid set_role request")
    try:
        async with websockets.connect(f"{ws_url}/ws/cmd") as ws:
            req = {"action": "set_role", "target": "10.0.0.101", "role": "leader"}
            await ws.send(json.dumps(req))
            raw = await asyncio.wait_for(ws.recv(), timeout=5.0)
            resp = json.loads(raw)
            if resp.get("status") == "sent" and resp.get("id"):
                print(f"  ✅ Acknowledged: id={resp['id']}")
                return True
            print(f"  ❌ Unexpected: {resp}")
            return False
    except Exception as e:
        print(f"  ❌ Error: {e}")
        return False


async def test_set_role_invalid_role(ws_url: str) -> bool:
    """Test invalid role value → expect error."""
    print("\n[T1.2] Invalid role value")
    try:
        async with websockets.connect(f"{ws_url}/ws/cmd") as ws:
            req = {"action": "set_role", "target": "10.0.0.101", "role": "boss"}
            await ws.send(json.dumps(req))
            raw = await asyncio.wait_for(ws.recv(), timeout=5.0)
            resp = json.loads(raw)
            if "error" in resp:
                print(f"  ✅ Got expected error: {resp['error']}")
                return True
            print(f"  ❌ Expected error, got: {resp}")
            return False
    except Exception as e:
        print(f"  ❌ Error: {e}")
        return False


async def test_set_role_missing_target(ws_url: str) -> bool:
    """Test missing target → expect error."""
    print("\n[T1.3] Missing target")
    try:
        async with websockets.connect(f"{ws_url}/ws/cmd") as ws:
            req = {"action": "set_role", "role": "leader"}
            await ws.send(json.dumps(req))
            raw = await asyncio.wait_for(ws.recv(), timeout=5.0)
            resp = json.loads(raw)
            if "error" in resp:
                print(f"  ✅ Got expected error: {resp['error']}")
                return True
            print(f"  ❌ Expected error, got: {resp}")
            return False
    except Exception as e:
        print(f"  ❌ Error: {e}")
        return False


async def test_set_role_missing_role(ws_url: str) -> bool:
    """Test missing role field → expect error."""
    print("\n[T1.4] Missing role field")
    try:
        async with websockets.connect(f"{ws_url}/ws/cmd") as ws:
            req = {"action": "set_role", "target": "10.0.0.101"}
            await ws.send(json.dumps(req))
            raw = await asyncio.wait_for(ws.recv(), timeout=5.0)
            resp = json.loads(raw)
            if "error" in resp:
                print(f"  ✅ Got expected error: {resp['error']}")
                return True
            print(f"  ❌ Expected error, got: {resp}")
            return False
    except Exception as e:
        print(f"  ❌ Error: {e}")
        return False


async def run_tests(ws_url: str):
    print("=" * 50)
    print("  set_role WebSocket API Test")
    print("=" * 50)

    results = {}
    results["valid_set_role"] = await test_set_role_valid(ws_url)
    results["invalid_role"] = await test_set_role_invalid_role(ws_url)
    results["missing_target"] = await test_set_role_missing_target(ws_url)
    results["missing_role"] = await test_set_role_missing_role(ws_url)

    print("\n" + "=" * 50)
    all_pass = all(results.values())
    for name, passed in results.items():
        print(f"  {'✅' if passed else '❌'} {name}")
    print("=" * 50)
    print(f"  {'All passed! 🎉' if all_pass else 'Some tests failed.'}")
    return all_pass


def main():
    parser = argparse.ArgumentParser(description="Test set_role WebSocket API")
    parser.add_argument("--ws", default="ws://127.0.0.1:8765")
    args = parser.parse_args()
    ok = asyncio.run(run_tests(args.ws))
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
```

**執行方式:**
```bash
# Terminal 1: 啟動 backend
cd deploy/backend && ZMQ_ENDPOINT=tcp://127.0.0.1:5556 ZMQ_CMD_ENDPOINT=tcp://127.0.0.1:5555 python3 backend.py

# Terminal 2: 執行測試
cd deploy/tests && python3 test_set_role.py --ws ws://127.0.0.1:8765
```

---

### 5.2 Test T2: RoleManager Unit Test (C++ GTest)

**檔案:** `tests/unit/role_manager_test.cpp`

```cpp
#include <gtest/gtest.h>
#include "command/role_manager.hpp"
#include <fstream>
#include <filesystem>

using namespace sdr;

namespace {

TEST(RoleManagerTest, IsValidRole) {
    EXPECT_TRUE(RoleManager::isValidRole("leader"));
    EXPECT_TRUE(RoleManager::isValidRole("follower"));
    EXPECT_FALSE(RoleManager::isValidRole(""));
    EXPECT_FALSE(RoleManager::isValidRole("boss"));
    EXPECT_FALSE(RoleManager::isValidRole("Leader"));  // case sensitive
}

TEST(RoleManagerTest, RoleToBatctlMode) {
    EXPECT_EQ(RoleManager::roleToBatctlMode("leader"), "server");
    EXPECT_EQ(RoleManager::roleToBatctlMode("follower"), "client");
    EXPECT_EQ(RoleManager::roleToBatctlMode(""), "");
    EXPECT_EQ(RoleManager::roleToBatctlMode("invalid"), "");
}

TEST(RoleManagerTest, ApplyInvalidRoleReturnsError) {
    RoleManager mgr;
    auto result = mgr.applyRole("boss");
    EXPECT_FALSE(result.success);
    EXPECT_FALSE(result.error.empty());
}

TEST(RoleManagerTest, PersistAndLoadRole) {
    // Use temp file
    auto tmp = std::filesystem::temp_directory_path() / "test_role_config.json";
    std::string tmp_path = tmp.string();

    // Write initial config
    {
        std::ofstream f(tmp_path);
        f << R"({"client":{"drone_id":"test-01"}})";
    }

    RoleManager mgr("/usr/sbin/batctl", "bat0", tmp_path);

    // Load — no role yet
    EXPECT_EQ(mgr.loadPersistedRole(), "");

    // We can't test applyRole without batctl, but we can test persistence
    // by directly writing and reading
    {
        std::ifstream f(tmp_path);
        auto j = nlohmann::json::parse(f);
        j["client"]["role"] = "leader";
        std::ofstream out(tmp_path);
        out << j.dump(2);
    }

    EXPECT_EQ(mgr.loadPersistedRole(), "leader");
    EXPECT_EQ(mgr.currentRole(), "leader");

    // Cleanup
    std::filesystem::remove(tmp);
}

TEST(RoleManagerTest, LoadFromEmptyConfigReturnsEmpty) {
    auto tmp = std::filesystem::temp_directory_path() / "test_role_empty.json";
    {
        std::ofstream f(tmp.string());
        f << "{}";
    }

    RoleManager mgr("/usr/sbin/batctl", "bat0", tmp.string());
    EXPECT_EQ(mgr.loadPersistedRole(), "");

    std::filesystem::remove(tmp);
}

TEST(RoleManagerTest, LoadFromMissingFileReturnsEmpty) {
    RoleManager mgr("/usr/sbin/batctl", "bat0", "/nonexistent/path.json");
    EXPECT_EQ(mgr.loadPersistedRole(), "");
}

}  // namespace
```

**Build 整合 (`tests/CMakeLists.txt`):**

```cmake
add_executable(unit_tests
    # ... existing ...
    unit/role_manager_test.cpp      # 新增
)
```

**執行方式:**
```bash
cd build
cmake .. -DBUILD_TESTING=ON && make -j$(nproc)
./bin/unit_tests --gtest_filter=RoleManagerTest.*
```

---

### 5.3 Test T3: Digital Twin Role Test (Python)

**檔案:** `deploy/tests/test_digital_twin_role.py`

```python
#!/usr/bin/env python3
"""
Unit test for Digital Twin role tracking.

Usage:
  cd deploy/tests && python3 test_digital_twin_role.py
"""

import sys
import os

# Add backend to path
sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "backend"))

from digital_twin import DigitalTwin


def test_role_from_telemetry():
    """Test that role field is extracted from telemetry payload."""
    twin = DigitalTwin()

    # First telemetry — no role
    twin.update_telemetry("10.0.0.101", {
        "drone_id": "drone-01",
        "mesh_iface": "bat0",
    })
    state = twin.get_state()
    drone = state["drones"]["10.0.0.101"]
    assert drone["role"] == "", f"Expected empty role, got: {drone['role']}"
    print("  ✅ No role initially")

    # Second telemetry — with role
    twin.update_telemetry("10.0.0.101", {
        "drone_id": "drone-01",
        "role": "leader",
    })
    state = twin.get_state()
    drone = state["drones"]["10.0.0.101"]
    assert drone["role"] == "leader", f"Expected 'leader', got: {drone['role']}"
    print("  ✅ Role updated to 'leader'")

    # Third telemetry — role persists when not in payload
    twin.update_telemetry("10.0.0.101", {
        "drone_id": "drone-01",
    })
    state = twin.get_state()
    drone = state["drones"]["10.0.0.101"]
    assert drone["role"] == "leader", f"Expected 'leader' to persist, got: {drone['role']}"
    print("  ✅ Role persists across telemetry updates")

    # Change role to follower
    twin.update_telemetry("10.0.0.101", {
        "drone_id": "drone-01",
        "role": "follower",
    })
    state = twin.get_state()
    drone = state["drones"]["10.0.0.101"]
    assert drone["role"] == "follower", f"Expected 'follower', got: {drone['role']}"
    print("  ✅ Role changed to 'follower'")


def test_multiple_drones_different_roles():
    """Test multiple drones can have different roles."""
    twin = DigitalTwin()

    twin.update_telemetry("10.0.0.101", {"drone_id": "drone-01", "role": "leader"})
    twin.update_telemetry("10.0.0.102", {"drone_id": "drone-02", "role": "follower"})

    state = twin.get_state()
    assert state["drones"]["10.0.0.101"]["role"] == "leader"
    assert state["drones"]["10.0.0.102"]["role"] == "follower"
    print("  ✅ Multiple drones with different roles")


if __name__ == "__main__":
    print("=" * 50)
    print("  Digital Twin Role Tracking Test")
    print("=" * 50)

    try:
        test_role_from_telemetry()
        test_multiple_drones_different_roles()
        print("\n  All passed! 🎉")
    except AssertionError as e:
        print(f"\n  ❌ FAILED: {e}")
        sys.exit(1)
    except Exception as e:
        print(f"\n  ❌ ERROR: {e}")
        sys.exit(1)
```

**執行方式:**
```bash
cd deploy/tests && python3 test_digital_twin_role.py
```

---

### 5.4 Test T4: End-to-End Integration Test

**前置條件:** Gateway + at least 1 drone client running

**Manual Test Procedure:**

```
Step 1: 確認系統運作
  $ batctl meshif bat0 gw_mode
  → 預期輸出: "client" (預設)

Step 2: 透過 UI 設定 Leader
  → 打開 http://<gateway>:4200/manage
  → 切換到 Role Configuration tab
  → 對 10.0.0.101 按 "Leader"
  → 等待 response 顯示 exit_code=0

Step 3: 驗證 batctl 設定
  $ ssh drone-10 "batctl meshif bat0 gw_mode"
  → 預期輸出: "server"

Step 4: 驗證 config 持久化
  $ ssh drone-10 "cat /etc/sdr-telemetry/client.json | jq .client.role"
  → 預期輸出: "leader"

Step 5: 驗證 telemetry 帶 role
  → 觀察 UI Dashboard 或 Grafana
  → 或檢查 backend log: grep "role" /tmp/backend.log

Step 6: 重啟持久化驗證
  $ ssh drone-10 "systemctl restart sdr-client"
  # Wait 10s for re-register
  $ ssh drone-10 "batctl meshif bat0 gw_mode"
  → 預期輸出: "server" (role 從 config 重新 apply)

Step 7: 設回 Follower
  → UI 對 10.0.0.101 按 "Follower"
  $ ssh drone-10 "batctl meshif bat0 gw_mode"
  → 預期輸出: "client"
```

**Automated E2E Script (optional):**

可用 `sdr_cli.py` 配合 `batctl` 指令做自動驗證：

```bash
# Set role via CLI
python3 scripts/sdr_cli.py --target 10.0.0.101 --command '{"action":"set_role","role":"leader"}'

# Verify via remote command
python3 scripts/sdr_cli.py --target 10.0.0.101 --command "batctl meshif bat0 gw_mode"
```

---

## 6. Files Changed Summary

| # | File | Action | Module | Description |
|---|------|--------|--------|-------------|
| 1 | `deploy/backend/ws_server.py` | **Modify** | M1 | 新增 `set_role` action handler |
| 2 | `src/command/role_manager.hpp` | **New** | M2 | RoleManager class 宣告 |
| 3 | `src/command/role_manager.cpp` | **New** | M2 | RoleManager 實作 (batctl + persist) |
| 4 | `src/common/types.hpp` | **Modify** | M3 | ClientConfig 新增 `role` 欄位 |
| 5 | `src/common/config.cpp` | **Modify** | M3 | loadClientConfig 讀取 `role` |
| 6 | `src/client/main.cpp` | **Modify** | M4 | set_role dispatch + startup apply + telemetry role |
| 7 | `deploy/backend/digital_twin.py` | **Modify** | M5 | DroneState 新增 `role`、telemetry update |
| 8 | `frontend/src/app/models/drone.model.ts` | **Modify** | M6 | DroneState interface 新增 `role?` |
| 9 | `frontend/src/app/pages/manage/manage.component.html` | **Modify** | M6 | Role tab 顯示當前角色 badge |
| 10 | `CMakeLists.txt` | **Modify** | M2 | sdr_command 新增 role_manager.cpp + link deps |
| 11 | `tests/CMakeLists.txt` | **Modify** | T2 | 新增 role_manager_test.cpp |
| 12 | `tests/unit/role_manager_test.cpp` | **New** | T2 | RoleManager GTest |
| 13 | `deploy/tests/test_set_role.py` | **New** | T1 | WebSocket set_role API 測試 |
| 14 | `deploy/tests/test_digital_twin_role.py` | **New** | T3 | Digital Twin role 追蹤測試 |

**不需修改:**
- `src/server/main.cpp` — Gateway 純透傳 CMD_REQUEST，不需知道 payload 內容
- `deploy/backend/zmq_handler.py` — 已有 cmd_resp handler，role response 走同一 topic
- `deploy/backend/backend.py` — 不需改，wiring 已完成

---

## 7. Implementation Order & Dependencies

```
Phase 1: 可獨立平行開發 (無跨模組依賴)
├── M1: ws_server.py set_role handler     → Test T1
├── M2: RoleManager (hpp/cpp)             → Test T2
├── M3: types.hpp + config.cpp role field
└── M5: digital_twin.py role field        → Test T3

Phase 2: 整合 (依賴 Phase 1)
├── M4: client/main.cpp (依賴 M2, M3)
│   ├── set_role dispatch
│   ├── startup apply
│   └── telemetry role report
└── M6: Frontend model + manage UI

Phase 3: 驗證
└── T4: End-to-End integration test
```

```
                    ┌─────┐ ┌─────┐ ┌─────┐ ┌─────┐
Phase 1 (parallel): │ M1  │ │ M2  │ │ M3  │ │ M5  │
                    └──┬──┘ └──┬──┘ └──┬──┘ └──┬──┘
                       │       │       │       │
                       ▼       ▼       ▼       ▼
Phase 2 (integrate):   │    ┌──┴───────┴──┐    │
                       │    │     M4      │    │
                       │    └──────┬──────┘    │
                       │           │           │
                       │        ┌──┴──┐        │
                       │        │ M6  │        │
                       │        └──┬──┘        │
                       ▼           ▼           ▼
Phase 3 (verify):   ┌──────────────────────────────┐
                    │     T4: End-to-End Test       │
                    └──────────────────────────────┘
```

---

## 8. Time Estimate

| Phase | Module | 預估時間 | 說明 |
|-------|--------|---------|------|
| 1 | M1: ws_server.py | 20 min | 單純 Python 分支邏輯 |
| 1 | M2: RoleManager | 40 min | 新 class + batctl exec + config persist |
| 1 | M3: types + config | 10 min | 加兩行 |
| 1 | M5: digital_twin | 10 min | 加兩行 |
| 1 | T1 + T2 + T3 | 30 min | 測試撰寫與驗證 |
| 2 | M4: client main | 30 min | dispatch + startup + telemetry |
| 2 | M6: frontend | 15 min | model + HTML badge |
| 3 | T4: E2E test | 30 min | Manual on real hardware |
| | **Total** | **~3 hours** | |

---

## 9. Risks & Mitigations

| Risk | Impact | Probability | Mitigation |
|------|--------|-------------|------------|
| `batctl meshif bat0 gw_mode server` 需要 root 權限 | set_role 失敗 | 高 | sdr_client 以 root 或有 CAP_NET_ADMIN 執行 (systemd unit 已設 root) |
| batctl 路徑因部署環境不同 | command not found | 中 | 使用 `ClientConfig.batctl_path` 可設定 |
| config JSON 寫入同時被讀取 | 損毀 | 低 | 單一 process 讀寫，且 write 為 atomic (write + rename) |
| 多個 UI client 同時設定同一 drone 角色 | race condition | 低 | Last-write-wins，telemetry 會反映最終狀態 |
| 設定 gw_mode 後 batman-adv 需要時間收斂 | 短暫路由中斷 | 中 | 預期行為，文件說明即可 |
| 重啟後 batctl 尚未就緒 | startup apply 失敗 | 中 | 加 retry 或 delay（systemd After=batman.service） |

---

## 10. Future Extensions (Out of Scope)

- Leader election 自動化 (基於 RSSI/TQ 選擇最佳 gateway)
- Multi-leader 支援 (batman-adv 支援多個 gw_mode server)
- Role-based 頻率/功率配置 (ConfigManager + Netlink `MESH_CMD_SET_CONFIG`)
- Role 歷史記錄與 QuestDB 持久化
