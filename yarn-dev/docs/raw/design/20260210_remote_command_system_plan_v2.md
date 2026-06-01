# Remote Command Execution System — Implementation Plan v2

> **Date**: 2026-02-10
> **Status**: Approved for phased implementation
> **Scope**: Extend `sdr-telemetry` from 1:1 telemetry relay to multi-drone remote command execution over SDR mesh

---

## 1. Background

### 1.1 Current System

`sdr-telemetry` is a C++17 KCP-based telemetry system for drones over SDR (batman-adv) mesh networks.

**Current architecture**:
```
[Drone / Client]  ──KCP (1:1, fixed conv)──▶  [Server (echo)]
     │
     └── BatmanCollector → JSON telemetry → KCP send
```

**Limitations**:
- `KCPWrapper` supports exactly one `ikcpcb*` — one session, one drone
- `conv` is hardcoded in config (`0x11223344`)
- Server is a simple echo loop with `sleep(10ms)`
- JSON is hand-written: 3 separate parsers (`config.cpp`, `batman_collector.cpp`) with incomplete RFC 8259 escaping
- No command execution capability
- No drone registration or identification

### 1.2 Target Architecture

```
                                ┌──────────────────────────────────────────┐
                                │           Gateway (Server)               │
  ┌─────────┐                   │                                          │
  │ Python  │ ◄──ZMQ PULL/PUB───┤  zmq_poll event loop                    │
  │   CLI   │                   │    ├── ZMQ PULL: CLI → Gateway (max 10)  │
  │  (SUB)  │                   │    ├── ZMQ PUB:  Gateway → CLI/Backend   │
  │ --target│                   │    ├── UDP IN:   KCPServer.inputFromUDP  │
  │ 10.0.0.x│                   │    └── timeout:  ikcp_check() derived    │
  │ 10.0.0.x│                   │                                          │
  └─────────┘                   │  KCPServer (multi-session, demux by conv)│
                                │    ├── session[conv_A] → Drone A         │
                                │    ├── session[conv_B] → Drone B         │
                                │    └── session[conv_C] → Drone C         │
                                │                                          │
                                │  IP→Conv mapping table                   │
                                │    10.0.0.101 → conv_A                   │
                                │    10.0.0.102 → conv_B                   │
                                └──────────┬───────────────────────────────┘
                                           │ UDP (single socket, port 12345)
                          ┌────────────────┼────────────────┐
                          │                │                │
                     ┌────▼────┐      ┌────▼────┐     ┌────▼────┐
                     │ Drone A │      │ Drone B │     │ Drone C │
                     │ KCP     │      │ KCP     │     │ KCP     │
                     │ conv=   │      │ conv=   │     │ conv=   │
                     │ crc32(  │      │ crc32(  │     │ crc32(  │
                     │  MAC_A) │      │  MAC_B) │     │  MAC_C) │
                     │         │      │         │     │         │
                     │ POSIX   │      │ POSIX   │     │ POSIX   │
                     │ poll()  │      │ poll()  │     │ poll()  │
                     │ loop    │      │ loop    │     │ loop    │
                     └─────────┘      └─────────┘     └─────────┘
```

---

## 2. Design Decisions (All Approved)

| # | Decision | Choice | Rationale |
|---|----------|--------|-----------|
| D1 | Multi-drone KCP | New `KCPServer` class, demux by `conv` from KCP header bytes 0-3 | Existing `KCPWrapper` is 1:1, cannot be extended cleanly |
| D2 | conv generation | `conv = crc32(MAC_address)` of mesh interface, auto-derived at client startup | Unique per drone, no manual config needed |
| D3 | Session lifecycle | Dynamic: auto-create `KCPSession` on unknown conv → require `register` → normal forwarding | First-time registration pattern |
| D4 | Drone identification | By IP address (mesh IP from register payload), NOT by conv | User-facing addressing uses IP (human-readable) |
| D5 | JSON library | **nlohmann/json** v3.11.3 (header-only, `third_party/nlohmann/json.hpp`) | Built-in MsgPack support, eliminates 3 hand-written parsers |
| D6 | Event loop (Gateway) | `zmq_poll` with `ikcp_check()`-derived timeout, **no `sleep()`** | Optimal latency, no busy-waiting |
| D7 | Event loop (Client) | POSIX `poll()` on UDP fd with `ikcp_check()`-derived timeout, **no `sleep()`** | Same principle, no ZMQ dependency on client |
| D8 | KCPWrapper refactor | Split `update()` → expose `updateKCP()`, `inputFromUDP()`, `getSocketFd()`, `getNextUpdateMs()` | Enable external event loop integration |
| D9 | ZMQ PULL quota | Max 10 messages per loop iteration | Prevent ZMQ flood from starving KCP update |
| D10 | Process group kill | `setpgid(0,0)` in fork + `kill(-pid, SIGKILL)` | Kill child process trees properly on timeout |
| D11 | Future MsgPack | nlohmann/json natively supports `to_msgpack()` / `from_msgpack()` | No additional library needed when switching serialization |

---

## 3. Phased Implementation Plan

### Phase 0: JSON Infrastructure (nlohmann/json adoption)

**Goal**: Replace all hand-written JSON code with nlohmann/json. Zero functional change.

#### 3.0.1 Add nlohmann/json to third_party

```
third_party/
  nlohmann/
    json.hpp          ← single-header v3.11.3 from GitHub releases
```

Update `CMakeLists.txt`:
```cmake
# After kcp library section
# Third-party: nlohmann/json (header-only)
add_library(nlohmann_json INTERFACE)
target_include_directories(nlohmann_json INTERFACE
    ${CMAKE_SOURCE_DIR}/third_party
)
```

Add `nlohmann_json` to `sdr_common` and `sdr_batman` link targets.

#### 3.0.2 Refactor `config.cpp`

**Before** (hand-written, ~70 lines of parser):
```cpp
// anonymous namespace with extractJsonValue, extractJsonInt, extractJsonUint,
// readFile, brace-matching for nested objects
```

**After**:
```cpp
#include <nlohmann/json.hpp>
#include <fstream>

namespace sdr {

KCPConfig Config::loadKCPConfig(const nlohmann::json& j) {
    KCPConfig config;
    if (j.contains("conv"))         config.conv        = j["conv"].get<uint32_t>();
    if (j.contains("mtu"))          config.mtu         = j["mtu"].get<int>();
    if (j.contains("nodelay"))      config.nodelay     = j["nodelay"].get<int>();
    if (j.contains("interval_ms"))  config.interval_ms = j["interval_ms"].get<int>();
    if (j.contains("resend"))       config.resend      = j["resend"].get<int>();
    if (j.contains("nc"))           config.nc          = j["nc"].get<int>();
    if (j.contains("sndwnd"))       config.sndwnd      = j["sndwnd"].get<int>();
    if (j.contains("rcvwnd"))       config.rcvwnd      = j["rcvwnd"].get<int>();
    return config;
}

std::optional<ServerConfig> Config::loadServerConfig(const std::string& filepath) {
    std::ifstream file(filepath);
    if (!file.is_open()) return std::nullopt;
    auto j = nlohmann::json::parse(file, nullptr, false);
    if (j.is_discarded()) return std::nullopt;

    ServerConfig config;
    if (j.contains("kcp"))    config.kcp       = loadKCPConfig(j["kcp"]);
    if (j.contains("server")) {
        auto& s = j["server"];
        if (s.contains("bind_ip"))   config.bind_ip   = s["bind_ip"].get<std::string>();
        if (s.contains("bind_port")) config.bind_port  = s["bind_port"].get<int>();
    }
    return config;
}
// ... similar for loadClientConfig
```

**Signature change** in `config.hpp`:
```cpp
static KCPConfig loadKCPConfig(const nlohmann::json& j);
// was: static KCPConfig loadKCPConfig(const std::string& json_str, const std::string& key);
```

This is an **internal-only** API — no external consumers.

#### 3.0.3 Refactor `batman_collector.cpp`

**Before** (hand-written, ~85 lines of parser):
```cpp
// anonymous namespace: extractString, extractUint32, extractUint16, extractUint8,
// extractBool, splitJsonArray, escapeJson
// Plus ~70 lines of manual ostringstream JSON serialization in toJson()
```

**After**:
```cpp
#include <nlohmann/json.hpp>

// Parsing (replace all extract* + splitJsonArray):
std::vector<Originator> BatmanCollector::parseOriginators(const std::string& raw) {
    auto j = nlohmann::json::parse(raw, nullptr, false);
    if (!j.is_array()) return {};

    std::vector<Originator> result;
    for (const auto& item : j) {
        Originator o;
        o.orig_address   = item.value("orig_address", "");
        o.neigh_address  = item.value("neigh_address", "");
        o.hard_ifname    = item.value("hard_ifname", "");
        o.hard_ifindex   = item.value("hard_ifindex", 0u);
        o.last_seen_msecs = item.value("last_seen_msecs", 0u);
        o.tq             = item.value("tq", (uint8_t)0);
        o.throughput     = item.value("throughput", 0u);
        o.best           = item.value("best", false);
        if (!o.orig_address.empty()) result.push_back(std::move(o));
    }
    return result;
}

// Serialization (replace toJson ostringstream):
std::string BatmanCollector::toJson(const BatmanTelemetry& t) {
    nlohmann::json j;
    j["timestamp_ms"] = t.timestamp_ms;
    j["mesh_iface"]   = t.mesh_iface;
    // ... arrays built via nlohmann::json::array() push_back
    return j.dump();  // RFC 8259 compliant escaping, free
}
```

**Lines eliminated**: ~155 lines of hand-written JSON code across two files.

#### 3.0.4 Verification

- [ ] All existing unit tests pass (`unit_tests`)
- [ ] All existing integration tests pass (`integration_tests`)
- [ ] `sdr_client` and `sdr_server` build and run
- [ ] JSON output from `BatmanCollector::toJson()` is byte-for-byte compatible (verify with diff)

---

### Phase 1: KCPWrapper Refactor + KCPServer

**Goal**: Multi-drone KCP support. Single UDP socket, multiple sessions.

#### 3.1.1 KCPWrapper API Extensions

Add these public methods to `KCPWrapper` (non-breaking; existing `update()` still works):

```cpp
class KCPWrapper {
public:
    // ... existing API unchanged ...

    // New: split update() for external event loop integration
    void updateKCP();                    // ikcp_update only, no UDP I/O
    void inputFromUDP();                 // public: read UDP → ikcp_input (was private)
    int getSocketFd() const;             // expose sockfd_ for poll/select
    uint32_t getNextUpdateMs() const;    // ikcp_check() → ms until next needed update

private:
    // inputFromUDP() moves from private to public
};
```

**Implementation**:
```cpp
void KCPWrapper::updateKCP() {
    if (!isValid()) return;
    ikcp_update(kcp_, currentTimeMs());
}

// update() now calls both (backwards compatible):
void KCPWrapper::update() {
    updateKCP();
    inputFromUDP();
}

int KCPWrapper::getSocketFd() const { return sockfd_; }

uint32_t KCPWrapper::getNextUpdateMs() const {
    if (!kcp_) return 100;  // fallback
    uint32_t next = ikcp_check(kcp_, currentTimeMs());
    uint32_t now = currentTimeMs();
    return (next > now) ? (next - now) : 0;
}
```

#### 3.1.2 KCPServer (New Module)

**Files**: `src/kcp/kcp_server.hpp`, `src/kcp/kcp_server.cpp`

```cpp
namespace sdr {

struct KCPSession {
    ikcpcb* kcp = nullptr;
    struct sockaddr_in addr;       // drone's UDP address
    uint32_t conv;
    std::string drone_id;          // from register payload
    std::string drone_ip;          // from register payload
    bool registered = false;       // true after REGISTER_ACK sent
    uint64_t last_active_ms = 0;
};

class KCPServer {
public:
    explicit KCPServer(const KCPConfig& base_config, int bind_port);
    ~KCPServer();

    // Non-copyable, non-movable
    KCPServer(const KCPServer&) = delete;
    KCPServer& operator=(const KCPServer&) = delete;

    // Event loop integration
    int getSocketFd() const;
    void inputFromUDP();                      // recvfrom → demux by conv → ikcp_input
    void update();                            // ikcp_update all sessions
    uint32_t getNextUpdateMs() const;         // min(ikcp_check) across all sessions

    // Message I/O
    using MessageCallback = std::function<void(uint32_t conv, const std::string& data)>;
    void setMessageCallback(MessageCallback cb);  // called when ikcp_recv yields data
    void sendTo(uint32_t conv, const std::string& data);
    void sendTo(uint32_t conv, const void* data, size_t len);

    // Session management
    KCPSession* findSession(uint32_t conv);
    KCPSession* findSessionByIP(const std::string& ip);
    const std::unordered_map<uint32_t, KCPSession>& sessions() const;
    void cleanupInactiveSessions(uint64_t timeout_ms);  // remove sessions idle > timeout_ms

    // Statistics
    size_t sessionCount() const;

private:
    KCPSession& getOrCreateSession(uint32_t conv, const struct sockaddr_in& addr);
    static int outputCallback(const char* buf, int len, ikcpcb* kcp, void* user);

    KCPConfig base_config_;        // template for new sessions (conv field ignored)
    int sockfd_ = -1;
    std::unordered_map<uint32_t, KCPSession> sessions_;
    MessageCallback on_message_;
};

} // namespace sdr
```

**Key implementation: conv demux from KCP header**:
```cpp
void KCPServer::inputFromUDP() {
    char buffer[DEFAULT_BUFFER_SIZE];
    struct sockaddr_in src_addr;
    socklen_t addr_len = sizeof(src_addr);

    while (true) {
        ssize_t n = recvfrom(sockfd_, buffer, sizeof(buffer), 0,
                             reinterpret_cast<struct sockaddr*>(&src_addr), &addr_len);
        if (n < 0) break;
        if (n < 4) continue;  // too short for KCP header

        // Peek conv from first 4 bytes of KCP header (little-endian)
        uint32_t conv;
        ikcp_decode32u(reinterpret_cast<const char*>(buffer), &conv);

        auto& session = getOrCreateSession(conv, src_addr);
        session.last_active_ms = currentTimeMs();
        session.addr = src_addr;  // update (NAT may change port)

        ikcp_input(session.kcp, buffer, static_cast<long>(n));
    }
}
```

**Output callback**: Each `KCPSession.kcp->user` points to a struct containing both the `KCPServer*` and the `conv`, so the output callback can `sendto()` using the session's stored `sockaddr_in`.

#### 3.1.3 MAC → conv Utility

**File**: `src/common/net_utils.hpp` / `net_utils.cpp`

```cpp
namespace sdr {

// Get MAC address of a network interface as string (e.g., "aa:bb:cc:dd:ee:ff")
std::string getInterfaceMAC(const std::string& iface_name);

// CRC32 of raw bytes
uint32_t crc32(const void* data, size_t len);

// Derive conv from interface MAC
uint32_t deriveConv(const std::string& iface_name);
// Implementation: crc32(getInterfaceMAC(iface_name).c_str(), 17)
// 17 = length of "aa:bb:cc:dd:ee:ff"

} // namespace sdr
```

**Implementation**: Uses `ioctl(SIOCGIFHWADDR)` for MAC, and a standard CRC32 lookup table.

#### 3.1.4 CMake Changes

```cmake
# KCP Server Library (new)
add_library(sdr_kcp_server STATIC
    src/kcp/kcp_server.cpp
)
target_link_libraries(sdr_kcp_server PUBLIC kcp sdr_common)

# Net Utils Library (new)
add_library(sdr_net_utils STATIC
    src/common/net_utils.cpp
)
```

#### 3.1.5 Verification

- [ ] Existing `KCPWrapper` tests pass (API is backwards compatible)
- [ ] New unit test: `KCPServer` creates sessions on distinct conv values
- [ ] New unit test: `deriveConv("lo")` returns consistent CRC32
- [ ] `KCPServer` can hold 10+ concurrent sessions
- [ ] `getNextUpdateMs()` returns correct values (compare with manual `ikcp_check`)

---

### Phase 2: Message Protocol + Registration

**Goal**: Typed message envelope with JSON payload. Register flow for new drones.

#### 3.2.1 Message Types

**File**: `src/common/message.hpp` / `message.cpp`

```cpp
namespace sdr {

enum class MessageType : uint8_t {
    TELEMETRY     = 1,   // drone → gateway: batman telemetry data
    CMD_REQUEST   = 2,   // CLI → gateway → drone: execute command
    CMD_RESPONSE  = 3,   // drone → gateway → CLI: command result
    REGISTER      = 10,  // drone → gateway: first-time registration
    REGISTER_ACK  = 11,  // gateway → drone: registration confirmed
};

struct Message {
    MessageType type;
    std::string id;         // Correlation ID: generated by sender, echoed in response
    std::string target;     // IP-based addressing (e.g., "10.0.0.101")
    std::string source;     // injected by gateway on outbound to CLI
    nlohmann::json payload;

    // Serialize / deserialize
    std::string serialize() const;
    static std::optional<Message> deserialize(const std::string& data);
};

} // namespace sdr
```

**Wire format** (JSON, future: MsgPack via `nlohmann::json::to_msgpack()`):
```json
{
  "type": 10,
  "id": "reg_1",
  "target": "",
  "source": "",
  "payload": { ... }
}
```

| Field | Description |
|-------|-------------|
| `type` | MessageType enum value |
| `id` | Correlation ID. CLI generates (e.g., `cmd_{pid}_{ts}`), drone echoes back unchanged in response. Enables request-response pairing across PUB/SUB |
| `target` | Destination drone IP (set by CLI) |
| `source` | Source drone IP (injected by Gateway from conv→info mapping) |
| `payload` | Type-specific JSON object |

#### 3.2.2 Register Flow

```
Drone startup:
  1. conv = deriveConv("mesh0")
  2. KCPWrapper connects to gateway
  3. Send: {"type":10, "payload":{"drone_id":"drone-01", "ip":"10.0.0.101", "hostname":"sdr-node-1"}}
  4. Wait for: {"type":11, "payload":{"status":"ok"}}
  5. Begin normal telemetry + command handling

Gateway on REGISTER:
  1. Session already exists (auto-created by KCPServer on first UDP)
  2. Parse register payload → extract ip, drone_id
  3. Mark session.registered = true
  4. Store ipToConv_["10.0.0.101"] = conv
  5. Send REGISTER_ACK
  6. Log: "[Gateway] Drone drone-01 (10.0.0.101) registered, conv=0xABCD1234"
```

#### 3.2.3 Verification

- [ ] Unit test: `Message::serialize()` → `Message::deserialize()` round-trip for all types
- [ ] Unit test: deserialize returns `std::nullopt` on malformed input
- [ ] Unit test: register payload contains required fields

---

### Phase 3: Command Executor

**Goal**: Secure fork/exec with timeout, stdout/stderr capture, process group kill.

**File**: `src/command/command_executor.hpp` / `command_executor.cpp`

```cpp
namespace sdr {

struct CommandResult {
    int exit_code = -1;
    std::string stdout_data;
    std::string stderr_data;
    bool timed_out = false;
    bool truncated = false;       // true if output exceeded max_output_bytes
    uint32_t duration_ms = 0;
};

struct ExecutorConfig {
    uint32_t default_timeout_ms = 30000;
    uint32_t max_timeout_ms = 60000;
    size_t max_output_bytes = 65536;  // 64KB stdout/stderr cap
};

class CommandExecutor {
public:
    explicit CommandExecutor(const ExecutorConfig& config = ExecutorConfig{});

    // Execute command with timeout and output limits
    // Returns result with captured output
    CommandResult execute(const std::string& command, uint32_t timeout_ms = 0) const;
    // timeout_ms=0 → use default_timeout_ms; clamped to max_timeout_ms

    const ExecutorConfig& getConfig() const { return config_; }

private:
    ExecutorConfig config_;
    // Internal: fork, setpgid, execl, pipe, waitpid
};

} // namespace sdr
```

**Implementation highlights**:
```cpp
CommandResult CommandExecutor::execute(const std::string& command, uint32_t timeout_ms) {
    int stdout_pipe[2], stderr_pipe[2];
    pipe(stdout_pipe);
    pipe(stderr_pipe);

    pid_t pid = fork();
    if (pid == 0) {
        // Child
        setpgid(0, 0);  // New process group
        dup2(stdout_pipe[1], STDOUT_FILENO);
        dup2(stderr_pipe[1], STDERR_FILENO);
        close(stdout_pipe[0]); close(stderr_pipe[0]);
        close(stdout_pipe[1]); close(stderr_pipe[1]);
        execl("/bin/sh", "sh", "-c", command.c_str(), nullptr);
        _exit(127);
    }

    // Parent: poll stdout_pipe[0] + stderr_pipe[0] with timeout
    // On timeout: kill(-pid, SIGKILL) — kills entire process group
    // waitpid(pid, &status, 0)

    // Output truncation: track total bytes read from stdout + stderr
    // If total > config_.max_output_bytes:
    //   - Stop reading, append "\n[TRUNCATED: exceeded 64KB]" to output
    //   - kill(-pid, SIGKILL) to stop the producing process
    //   - result.truncated = true
}
```

**CMake**:
```cmake
add_library(sdr_command STATIC
    src/command/command_executor.cpp
)
```

**Verification**:
- [ ] Unit test: execute `echo hello` → exit_code=0, stdout="hello\n"
- [ ] Unit test: execute `sleep 100` with timeout_ms=100 → timed_out=true
- [ ] Unit test: process group kill (fork bomb doesn't leak)
- [ ] Unit test: stderr capture
- [ ] Unit test: output exceeding max_output_bytes → truncated=true, output ends with "[TRUNCATED...]"

---

### Phase 4: Gateway Rewrite

**Goal**: Replace server echo loop with ZMQ-KCP bridge gateway.

**File**: `src/server/main.cpp` (complete rewrite)

#### 3.4.1 Dependencies

```
third_party/
  cppzmq/
    zmq.hpp          ← cppzmq v4.10.0
    zmq_addon.hpp
```

System dependency: `libzmq` (via Buildroot `BR2_PACKAGE_ZEROMQ`).

**CMake**:
```cmake
find_package(PkgConfig REQUIRED)
pkg_check_modules(ZMQ REQUIRED libzmq)

target_link_libraries(sdr_server PRIVATE
    sdr_kcp_server sdr_common sdr_command sdr_net_utils
    ${ZMQ_LIBRARIES}
)
target_include_directories(sdr_server PRIVATE
    ${ZMQ_INCLUDE_DIRS}
    ${CMAKE_SOURCE_DIR}/third_party  # cppzmq headers
)
```

#### 3.4.2 Gateway Architecture

```cpp
int main() {
    // 1. Parse config (now includes zmq section)
    // 2. Create KCPServer(bind_port)
    // 3. Create ZMQ context + PULL + PUB sockets

    zmq::context_t ctx(1);
    zmq::socket_t pull(ctx, zmq::socket_type::pull);
    zmq::socket_t pub(ctx, zmq::socket_type::pub);
    pull.bind(config.zmq.pull_endpoint);    // "tcp://127.0.0.1:5555"
    pub.bind(config.zmq.pub_endpoint);      // "tcp://127.0.0.1:5556"

    // IP → conv mapping
    std::unordered_map<std::string, uint32_t> ipToConv;

    kcp_server.setMessageCallback([&](uint32_t conv, const std::string& data) {
        auto msg = Message::deserialize(data);
        if (!msg) return;

        switch (msg->type) {
            case MessageType::REGISTER: {
                auto* session = kcp_server.findSession(conv);
                session->drone_ip = msg->payload["ip"];
                session->drone_id = msg->payload["drone_id"];
                session->registered = true;
                ipToConv[session->drone_ip] = conv;

                Message ack;
                ack.type = MessageType::REGISTER_ACK;
                ack.payload = {{"status", "ok"}};
                kcp_server.sendTo(conv, ack.serialize());
                break;
            }
            case MessageType::CMD_RESPONSE:
            case MessageType::TELEMETRY: {
                // Inject source IP, forward to ZMQ PUB with topic
                msg->source = lookupIPByConv(conv);
                std::string topic = (msg->type == MessageType::TELEMETRY)
                    ? "telemetry" : "cmd_resp";
                zmq::multipart_t mp;
                mp.addstr(topic);
                mp.addstr(msg->serialize());
                mp.send(pub, zmq::send_flags::dontwait);
                break;
            }
        }
    });

    // 4. Main event loop
    zmq::pollitem_t items[] = {
        { static_cast<void*>(pull), 0, ZMQ_POLLIN, 0 },
        { nullptr, kcp_server.getSocketFd(), ZMQ_POLLIN, 0 }
    };

    while (g_running) {
        kcp_server.update();
        long timeout_ms = static_cast<long>(kcp_server.getNextUpdateMs());

        // Periodic session cleanup (every 10s, remove sessions idle > 5 min)
        static auto lastCleanup = std::chrono::steady_clock::now();
        auto now = std::chrono::steady_clock::now();
        if (now - lastCleanup > std::chrono::seconds(10)) {
            auto removed = kcp_server.cleanupInactiveSessions(300000);  // 5 min
            if (removed > 0) {
                // Also remove from ipToConv mapping
                // (cleanupInactiveSessions returns removed conv list for this)
            }
            lastCleanup = now;
        }

        zmq::poll(items, 2, std::chrono::milliseconds(timeout_ms));

        // ZMQ PULL ready (max 10 per iteration — quota)
        if (items[0].revents & ZMQ_POLLIN) {
            int quota = 10;
            while (quota-- > 0) {
                zmq::message_t zmq_msg;
                auto res = pull.recv(zmq_msg, zmq::recv_flags::dontwait);
                if (!res) break;

                auto msg = Message::deserialize(zmq_msg.to_string());
                if (!msg) continue;

                // Route by target IP
                auto it = ipToConv.find(msg->target);
                if (it != ipToConv.end()) {
                    kcp_server.sendTo(it->second, zmq_msg.to_string());
                }
            }
        }

        // UDP ready
        if (items[1].revents & ZMQ_POLLIN) {
            kcp_server.inputFromUDP();
        }
    }
}
```

#### 3.4.3 Config Changes

**`configs/server.json`** (v2):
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
    "bind_port": 12345,
    "bind_ip": "0.0.0.0"
  },
  "zmq": {
    "pull_endpoint": "tcp://127.0.0.1:5555",
    "pub_endpoint": "tcp://127.0.0.1:5556"
  }
}
```

Note: `conv` removed from kcp section — server no longer uses a fixed conv.

**`types.hpp`** additions:
```cpp
struct ZMQConfig {
    std::string pull_endpoint = "tcp://127.0.0.1:5555";
    std::string pub_endpoint = "tcp://127.0.0.1:5556";
};

struct ServerConfig {
    std::string bind_ip = "0.0.0.0";
    int bind_port = 12345;
    KCPConfig kcp;
    ZMQConfig zmq;  // new
};
```

#### 3.4.4 Verification

- [ ] Gateway starts, binds ZMQ + UDP
- [ ] Simulated drone register → ipToConv populated
- [ ] CLI→ZMQ→KCP→Drone message routing works
- [ ] Drone→KCP→ZMQ→CLI response routing works
- [ ] ZMQ quota: 11th message in same iteration is deferred
- [ ] No `sleep()` in event loop
- [ ] `ikcp_check`-based timeout yields correct poll duration

---

### Phase 5: Client Rewrite

**Goal**: Auto-register, command handling, poll-based event loop.

**File**: `src/client/main.cpp` (rewrite)

#### 3.5.1 Client Flow

```cpp
int main() {
    // 1. Parse config
    // 2. Derive conv: conv = deriveConv(config.mesh_interface)  // e.g., "mesh0"
    // 3. Create KCPWrapper with derived conv
    // 4. Send REGISTER message
    // 5. Enter poll loop

    KCPConfig kcp_config = config.kcp;
    kcp_config.conv = deriveConv(config.mesh_interface);

    KCPWrapper client(kcp_config, config.server_ip, config.server_port, 0);

    // Registration state machine (retry until ACK received)
    enum class RegState { UNREGISTERED, REGISTERING, READY };
    RegState reg_state = RegState::UNREGISTERED;
    auto last_reg_attempt = std::chrono::steady_clock::time_point{};
    constexpr auto REG_RETRY_INTERVAL = std::chrono::milliseconds(2000);

    // Main loop: POSIX poll
    struct pollfd fds[1];
    fds[0].fd = client.getSocketFd();
    fds[0].events = POLLIN;

    auto lastTelemetry = std::chrono::steady_clock::now();

    while (g_running) {
        client.updateKCP();
        auto now = std::chrono::steady_clock::now();

        // Registration retry logic
        if (reg_state != RegState::READY) {
            if (now - last_reg_attempt >= REG_RETRY_INTERVAL) {
                Message reg;
                reg.type = MessageType::REGISTER;
                reg.payload = {
                    {"drone_id", config.drone_id},
                    {"ip", getInterfaceIP(config.mesh_interface)},
                    {"hostname", getHostname()}
                };
                client.send(reg.serialize());
                reg_state = RegState::REGISTERING;
                last_reg_attempt = now;
                std::cout << "[Client] Sending REGISTER..." << std::endl;
            }
        }

        int timeout_ms = static_cast<int>(client.getNextUpdateMs());
        // Also cap by telemetry interval
        auto nextTelemetry = /* ms until next telemetry send */;
        timeout_ms = std::min(timeout_ms, nextTelemetry);

        int ret = poll(fds, 1, timeout_ms);

        if (ret > 0 && (fds[0].revents & POLLIN)) {
            client.inputFromUDP();
        }

        // Receive and handle messages
        std::string data;
        while (client.recv(data) > 0) {
            auto msg = Message::deserialize(data);
            if (!msg) continue;

            switch (msg->type) {
                case MessageType::REGISTER_ACK:
                    reg_state = RegState::READY;
                    std::cout << "[Client] Registered OK — ready to stream" << std::endl;
                    break;

                case MessageType::CMD_REQUEST: {
                    std::string cmd = msg->payload["command"];
                    uint32_t timeout = msg->payload.value("timeout_ms", 30000);
                    auto result = CommandExecutor::execute(cmd, timeout);

                    Message resp;
                    resp.type = MessageType::CMD_RESPONSE;
                    resp.id = msg->id;  // echo request id for correlation
                    resp.payload = {
                        {"exit_code", result.exit_code},
                        {"stdout", result.stdout_data},
                        {"stderr", result.stderr_data},
                        {"timed_out", result.timed_out},
                        {"duration_ms", result.duration_ms}
                    };
                    client.send(resp.serialize());
                    break;
                }
            }
        }

        // Periodic telemetry (only when registered)
        if (reg_state == RegState::READY &&
            now - lastTelemetry >= std::chrono::milliseconds(config.send_interval_ms)) {
            auto telemetry = batman.collect();
            Message msg;
            msg.type = MessageType::TELEMETRY;
            msg.payload = nlohmann::json::parse(BatmanCollector::toJson(telemetry));
            client.send(msg.serialize());
            lastTelemetry = now;
        }
    }
}
```

#### 3.5.2 Config Changes

**`configs/client.json`** (v2):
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
    "server_ip": "10.0.0.1",
    "server_port": 12345,
    "send_interval_ms": 1000,
    "mesh_interface": "mesh0",
    "drone_id": "drone-01"
  }
}
```

Note: `conv` removed — auto-derived from `mesh_interface` MAC.

**`types.hpp`** changes:
```cpp
struct ClientConfig {
    std::string server_ip = "127.0.0.1";
    int server_port = 12345;
    int send_interval_ms = 1000;
    KCPConfig kcp;
    std::string mesh_interface = "mesh0";  // new
    std::string drone_id = "";             // new
};
```

#### 3.5.3 Verification

- [ ] Client derives conv from MAC at startup
- [ ] Client sends REGISTER on connect
- [ ] Client handles CMD_REQUEST → execute → CMD_RESPONSE
- [ ] Client sends periodic telemetry
- [ ] No `sleep()` — poll-based loop
- [ ] Works with `mesh_interface = "lo"` for testing (loopback has MAC `00:00:00:00:00:00`)

---

### Phase 6: CMake Integration

**Goal**: Clean build for all new modules.

```cmake
# === New libraries ===

# nlohmann/json (header-only)
add_library(nlohmann_json INTERFACE)
target_include_directories(nlohmann_json INTERFACE ${CMAKE_SOURCE_DIR}/third_party)

# Net Utils
add_library(sdr_net_utils STATIC src/common/net_utils.cpp)
target_include_directories(sdr_net_utils PUBLIC ${CMAKE_SOURCE_DIR}/src)

# Message Protocol
add_library(sdr_message STATIC src/common/message.cpp)
target_link_libraries(sdr_message PUBLIC nlohmann_json)
target_include_directories(sdr_message PUBLIC ${CMAKE_SOURCE_DIR}/src)

# KCP Server
add_library(sdr_kcp_server STATIC src/kcp/kcp_server.cpp)
target_link_libraries(sdr_kcp_server PUBLIC kcp sdr_common)
target_include_directories(sdr_kcp_server PUBLIC ${CMAKE_SOURCE_DIR}/src ${CMAKE_SOURCE_DIR}/third_party/kcp)

# Command Executor
add_library(sdr_command STATIC src/command/command_executor.cpp)
target_include_directories(sdr_command PUBLIC ${CMAKE_SOURCE_DIR}/src)

# === Updated link targets ===

# sdr_common now uses nlohmann
target_link_libraries(sdr_common PUBLIC nlohmann_json)

# sdr_batman now uses nlohmann
target_link_libraries(sdr_batman PUBLIC nlohmann_json)

# Server (Gateway)
find_package(PkgConfig REQUIRED)
pkg_check_modules(ZMQ REQUIRED libzmq)
target_link_libraries(sdr_server PRIVATE
    sdr_kcp_server sdr_common sdr_command sdr_message sdr_net_utils
    ${ZMQ_LIBRARIES}
)
target_include_directories(sdr_server PRIVATE ${ZMQ_INCLUDE_DIRS} ${CMAKE_SOURCE_DIR}/third_party)

# Client
target_link_libraries(sdr_client PRIVATE
    sdr_kcp sdr_common sdr_batman sdr_command sdr_message sdr_net_utils
)
```

**Verification**:
- [ ] `cmake .. && make -j$(nproc)` succeeds
- [ ] All targets link cleanly (no undefined symbols)
- [ ] `ctest --output-on-failure` passes

---

### Phase 7: Python CLI

**Goal**: Command-line tool to send commands to drones via ZMQ.

**File**: `scripts/sdr_cli.py`

```python
#!/usr/bin/env python3
"""SDR Remote Command CLI — send commands to drones via ZMQ"""

import argparse, json, os, sys, time, zmq

def main():
    parser = argparse.ArgumentParser(description="SDR Remote Command CLI")
    parser.add_argument("--target", required=True, help="Drone IP (e.g., 10.0.0.101)")
    parser.add_argument("--command", required=True, help="Command to execute")
    parser.add_argument("--timeout", type=int, default=30000, help="Timeout ms (default: 30000)")
    parser.add_argument("--zmq-push", default="tcp://127.0.0.1:5555", help="Gateway ZMQ PULL endpoint")
    parser.add_argument("--zmq-sub", default="tcp://127.0.0.1:5556", help="Gateway ZMQ PUB endpoint")
    args = parser.parse_args()

    ctx = zmq.Context()

    # PUSH to gateway's PULL
    push = ctx.socket(zmq.PUSH)
    push.connect(args.zmq_push)

    # SUB from gateway's PUB (topic-filtered, all clients receive all matching messages)
    sub = ctx.socket(zmq.SUB)
    sub.connect(args.zmq_sub)
    sub.setsockopt_string(zmq.SUBSCRIBE, "cmd_resp")  # only command responses

    msg_id = f"cmd_{os.getpid()}_{int(time.time() * 1000)}"

    msg = {
        "type": 2,  # CMD_REQUEST
        "id": msg_id,
        "target": args.target,
        "source": "",
        "payload": {
            "command": args.command,
            "timeout_ms": args.timeout
        }
    }

    push.send_string(json.dumps(msg))
    print(f"[CLI] Sent command to {args.target}: {args.command} (id={msg_id})")

    # Wait for response matching our id
    poller = zmq.Poller()
    poller.register(sub, zmq.POLLIN)

    deadline = time.time() + (args.timeout + 5000) / 1000.0
    while time.time() < deadline:
        remaining_ms = int((deadline - time.time()) * 1000)
        if remaining_ms <= 0:
            break
        events = dict(poller.poll(remaining_ms))
        if sub in events:
            topic = sub.recv_string()       # "cmd_resp"
            payload_str = sub.recv_string()  # JSON envelope
            resp = json.loads(payload_str)
            if resp.get("id") != msg_id:
                continue  # not our response, skip
            payload = resp.get("payload", {})
            print(f"[CLI] Response from {resp.get('source', '?')}:")
            print(f"  Exit code: {payload.get('exit_code')}")
            print(f"  Duration:  {payload.get('duration_ms')}ms")
            if payload.get("timed_out"):
                print("  *** TIMED OUT ***")
            if payload.get("stdout"):
                print(f"  STDOUT:\n{payload['stdout']}")
            if payload.get("stderr"):
                print(f"  STDERR:\n{payload['stderr']}")
            sys.exit(0)

    print(f"[CLI] Timeout waiting for response (id={msg_id})", file=sys.stderr)
    sys.exit(1)

if __name__ == "__main__":
    main()
```

**Verification**:
- [ ] `python3 scripts/sdr_cli.py --target 10.0.0.101 --command "echo hello"` sends and receives
- [ ] Timeout handling works

---

### Phase 8: Testing & Acceptance

#### 3.8.1 New Unit Tests

| Test File | Covers |
|-----------|--------|
| `tests/unit/message_test.cpp` | Message serialize/deserialize round-trip, all MessageTypes |
| `tests/unit/command_executor_test.cpp` | execute, timeout, stderr capture, process group kill |
| `tests/unit/kcp_server_test.cpp` | Session creation, demux, multi-session update |
| `tests/unit/net_utils_test.cpp` | CRC32, MAC reading (loopback), deriveConv consistency |

#### 3.8.2 Updated `tests/CMakeLists.txt`

```cmake
add_executable(unit_tests
    unit/kcp_wrapper_test.cpp
    unit/message_test.cpp
    unit/command_executor_test.cpp
    unit/kcp_server_test.cpp
    unit/net_utils_test.cpp
)
target_link_libraries(unit_tests PRIVATE
    sdr_kcp sdr_kcp_server sdr_common sdr_message sdr_command sdr_net_utils
    GTest::gtest_main
)
```

#### 3.8.3 Integration Test

Full end-to-end on loopback:
1. Start Gateway
2. Start Client (mesh_interface="lo")
3. Client auto-registers
4. CLI sends `echo hello` to client's IP
5. Verify response: exit_code=0, stdout="hello\n"
6. Shutdown cleanly

#### 3.8.4 Acceptance Criteria

- [ ] `cmake .. && make -j$(nproc)` — clean build, zero warnings
- [ ] `ctest --output-on-failure` — all tests pass
- [ ] No `sleep()` in any event loop (grep verification)
- [ ] No hand-written JSON parsers remain (grep verification)
- [ ] `conv` not in any config file (grep verification)
- [ ] Multi-drone: 3 clients register and receive commands independently
- [ ] Timeout: `sleep 100` command → timed_out=true within configured timeout
- [ ] Process group kill: no orphaned child processes after timeout

---

## 4. File Inventory

### New Files

| File | Phase | Description |
|------|-------|-------------|
| `third_party/nlohmann/json.hpp` | 0 | nlohmann/json v3.11.3 single header |
| `src/kcp/kcp_server.hpp` | 1 | KCPServer class declaration |
| `src/kcp/kcp_server.cpp` | 1 | KCPServer implementation |
| `src/common/net_utils.hpp` | 1 | MAC reader, CRC32, deriveConv |
| `src/common/net_utils.cpp` | 1 | net_utils implementation |
| `src/common/message.hpp` | 2 | Message types and envelope |
| `src/common/message.cpp` | 2 | serialize/deserialize |
| `src/command/command_executor.hpp` | 3 | CommandExecutor declaration |
| `src/command/command_executor.cpp` | 3 | fork/exec/pipe implementation |
| `third_party/cppzmq/zmq.hpp` | 4 | cppzmq header |
| `third_party/cppzmq/zmq_addon.hpp` | 4 | cppzmq addon header |
| `scripts/sdr_cli.py` | 7 | Python CLI tool |
| `tests/unit/message_test.cpp` | 8 | Message unit tests |
| `tests/unit/command_executor_test.cpp` | 8 | CommandExecutor unit tests |
| `tests/unit/kcp_server_test.cpp` | 8 | KCPServer unit tests |
| `tests/unit/net_utils_test.cpp` | 8 | net_utils unit tests |

### Modified Files

| File | Phase | Changes |
|------|-------|---------|
| `CMakeLists.txt` | 0,1,4,6 | New libraries, ZMQ, link targets |
| `src/common/config.cpp` | 0 | nlohmann/json rewrite |
| `src/common/config.hpp` | 0 | loadKCPConfig signature change |
| `src/batman/batman_collector.cpp` | 0 | nlohmann/json rewrite |
| `src/common/types.hpp` | 4,5 | ZMQConfig, ClientConfig.mesh_interface/drone_id |
| `src/kcp/kcp_wrapper.hpp` | 1 | New public methods |
| `src/kcp/kcp_wrapper.cpp` | 1 | Split update, expose fd |
| `src/server/main.cpp` | 4 | Complete rewrite to ZMQ-KCP gateway |
| `src/client/main.cpp` | 5 | Rewrite: register, cmd handler, poll loop |
| `configs/server.json` | 4 | Add zmq section, remove conv |
| `configs/client.json` | 5 | Add mesh_interface/drone_id, remove conv |
| `tests/CMakeLists.txt` | 8 | New test sources and link targets |

---

## 5. Dependency Summary

| Dependency | Type | Source | Buildroot Package |
|------------|------|--------|-------------------|
| KCP | C source (existing) | `third_party/kcp/` | N/A (bundled) |
| nlohmann/json | Header-only (new) | `third_party/nlohmann/json.hpp` | `BR2_PACKAGE_NLOHMANN_JSON` |
| cppzmq | Header-only (new) | `third_party/cppzmq/zmq.hpp` | N/A (header-only) |
| libzmq | System library (new) | pkg-config | `BR2_PACKAGE_ZEROMQ` |
| GoogleTest | FetchContent (existing) | v1.14.0 | N/A (test only) |
| Python 3 + pyzmq | CLI tool (new) | pip/system | `BR2_PACKAGE_PYTHON3`, `BR2_PACKAGE_PYTHON_PYZMQ` |

---

## 6. Risk & Mitigation

| Risk | Mitigation |
|------|------------|
| CRC32(MAC) collision across drones | Extremely unlikely with <1000 drones. If needed, gateway rejects duplicate conv at registration |
| KCP session memory leak (disconnected drones) | `KCPServer::cleanupInactiveSessions(300000)` called every 10s. Sessions idle >5 min are removed + ipToConv entry cleaned |
| Command injection via CMD_REQUEST | Phase 3 scope: no sandboxing. Document that gateway should run on trusted network only |
| ZMQ PULL/PUB topology | PULL: multi-PUSH fair-queued. PUB: all SUBs receive, filter by topic + `id` field. No response stealing |
| `mesh0` interface not present on dev machines | Use `"lo"` (loopback) for development/testing. MAC is `00:00:00:00:00:00` but CRC32 is deterministic |

---

## 7. Implementation Order & Dependencies

```
Phase 0 ──────────────────────────────────────────────► (can verify independently)
    │
Phase 1 ──────────────────────────────────────────────► (can verify independently)
    │
    ├── Phase 2 ─────────────────┐
    │                            ├──► Phase 4 (Gateway)
    ├── Phase 3 ─────────────────┘         │
    │                                      ├──► Phase 6 (CMake)
    │                                      │         │
    └─────────────────── Phase 5 (Client) ─┘         ├──► Phase 7 (CLI)
                                                     │
                                                     └──► Phase 8 (Test)
```

**Parallelizable**: Phase 2 + Phase 3 can be done in parallel (no code dependency).
**Parallelizable**: Phase 4 + Phase 5 can be done in parallel (independent executables).
