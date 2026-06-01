---
title: SDR Client & Server Build, Deploy & Test Guide
type: guide
tags: [sdr-client, sdr-server, build, deployment, testing, telemetry, kcp, batman-adv]
sources: []
updated: 2026-05-11
---

# SDR Telemetry System — Build, Deploy & Test Guide

Complete instructions for building, deploying, and testing the `sdr_client` and `sdr_server` components of the SDR Mesh Network telemetry system.

## Table of Contents

1. [Prerequisites & Dependencies](#prerequisites--dependencies)
2. [Building](#building)
3. [Deployment](#deployment)
4. [Testing](#testing)
5. [Configuration](#configuration)
6. [Architecture Overview](#architecture-overview)
7. [Network Ports](#network-ports)
8. [CLI Reference](#cli-reference)
9. [Troubleshooting](#troubleshooting)

---

## Prerequisites & Dependencies

### Native Build (x86_64)

```bash
sudo apt update
sudo apt install -y build-essential cmake pkg-config libzmq3-dev git
```

### ARM Cross-Compilation (for drones)

The project includes a Docker-based cross-compilation toolchain. No manual toolchain setup required.

```bash
./scripts/build_arm.sh  # Uses Dockerfile.cross-arm64
```

### Third-Party Libraries

All libraries are either system packages or vendored in `third_party/`:

| Library | Purpose | Source |
|---------|---------|--------|
| KCP (ikcp.c) | Reliable UDP transport | Vendored (`third_party/kcp/`) |
| ZeroMQ (libzmq) | Message queue (server only) | System (`libzmq3-dev`) |
| spdlog | Logging | CMake FetchContent (auto-download) |
| nlohmann/json | JSON parsing | Vendored (`third_party/`) |
| zstd | Compression | System (`libzstd-dev`) |

---

## Building

### Quick Build (Local x86_64)

```bash
cd /home/k200/workspace/yarn/sdr-telemetry
./scripts/build.sh
```

**Output:**
- `build/bin/sdr_client` — UAV telemetry client
- `build/bin/sdr_server` — Gateway server
- `build/bin/mock_client` — Test client simulator
- Unit & integration tests built in `build/tests/`

### Manual CMake Build

```bash
mkdir -p build && cd build
cmake -DCMAKE_BUILD_TYPE=Release ..
make -j$(nproc)
```

### Build Options

| Option | Default | Description |
|--------|---------|-------------|
| `BUILD_TESTING` | `ON` | Build unit & integration tests |
| `BUILD_SERVER` | `ON` | Build sdr_server binary |
| `BUILD_CLIENT` | `ON` | Build sdr_client binary |
| `ENABLE_SANITIZERS` | `OFF` | Enable AddressSanitizer & UBSan (Debug builds only) |

Example:
```bash
cmake -DCMAKE_BUILD_TYPE=Debug -DENABLE_SANITIZERS=ON ..
```

### ARM Cross-Compile (Drones)

The project includes a Docker-based cross-compilation toolchain. **This MUST be run before deploying to drones with `deploy_all.sh`.**

```bash
./scripts/build_arm.sh
```

**Output:** `build_arm/bin/sdr_client` and `build_arm/bin/sdr_server` (ARM64 binaries)

The script:
1. Builds inside `Dockerfile.cross-arm64` environment
2. Installs ARM toolchain, headers, and dependencies
3. Compiles with `aarch64-linux-gnu-g++`
4. Fixes file ownership on output (matches host UID/GID)

**Note:** `deploy_all.sh deploy` copies binaries from `build_arm/bin/` to the drones. Run `build_arm.sh` first.

### Frontend Build (Angular UI)

```bash
cd frontend
npm install    # Already done — node_modules present
ng build       # Output: frontend/dist/sdr-mesh-ui/
ng serve       # Dev server at http://localhost:4200
```

---

## Deployment

### ⚠️ Build Dependency Matrix

| Deployment Target | Required Build | Binary Source | Deploy Script |
|-------------------|----------------|---------------|---------------|
| **Gateway server** (x86_64) | `./scripts/build.sh` | `build/bin/` | `deploy.sh` or manual SCP |
| **Drones (ARM64)** | `./scripts/build_arm.sh` | `build_arm/bin/` | `deploy_all.sh` (fleet) |
| **Single drone (x86_64 test)** | `./scripts/build.sh` | `build/bin/` | `deploy.sh` |

**Critical:** `deploy_all.sh` **MUST** be preceded by `build_arm.sh`. The script copies from `build_arm/bin/sdr_client` to all drones. If you skip ARM build, deployment fails with "No such file or directory".

### Configuration Files

**Client:** `configs/client.json`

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
    "server_ip": "127.0.0.1",
    "server_port": 12345,
    "send_interval_ms": 1000,
    "mesh_interface": "mesh0",
    "drone_id": "drone-01"
  },
  "fc_telemetry": {
    "bind_ip": "0.0.0.0",
    "port": 20000,
    "protocol": "json"
  }
}
```

**Server:** `configs/server.json`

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
    "pub_endpoint": "tcp://0.0.0.0:5556"
  }
}
```

### Single Machine (Local Development)

Uses native x86_64 binaries from `build.sh`.

**Option A — Local (all-in-one):**

```bash
# 1. Build
./scripts/build.sh

# 2. Start sdr_server (gateway)
./build/bin/sdr_server --config configs/server.json &

# 3. Start backend (Python digital twin + WebSocket)
cd deploy/backend
ZMQ_ENDPOINT=tcp://127.0.0.1:5556 \
ZMQ_CMD_ENDPOINT=tcp://127.0.0.1:5555 \
python3 backend.py &

# 4. Start monitoring stack (QuestDB + Grafana + ZMQ bridge)
cd ../..
docker-compose up -d

# 5. Access services:
#    - Grafana:    http://localhost:3000  (admin/admin)
#    - QuestDB:    http://localhost:9000
#    - Backend WS: ws://localhost:8765/ws/state
```

**Option B — Remote Gateway (SSH deployment):**

Use when the gateway runs on a separate machine (e.g., `10.101.129.2`):

```bash
# 1. Build locally (x86_64)
./scripts/build.sh

# 2. Copy sdr_server binary to remote gateway
scp build/bin/sdr_server k200@10.101.129.2:/tmp/
ssh k200@10.101.129.2 'sudo mv /tmp/sdr_server /usr/local/bin/ && sudo chmod +x /usr/local/bin/sdr_server'

# 3. Copy server config
scp configs/server.json k200@10.101.129.2:/tmp/
ssh k200@10.101.129.2 'sudo mv /tmp/server.json /etc/sdr-telemetry/server.json'

# 4. Start sdr_server on remote (use nohup or systemd)
ssh k200@10.101.129.2 'SDR_LOG_STDOUT=1 nohup /usr/local/bin/sdr_server --config /etc/sdr-telemetry/server.json > ~/sdr-server.log 2>&1 &'

# 5. Verify it's listening
ssh k200@10.101.129.2 'sudo ss -ulpn | grep :12345'
# Expected: udp 0 0 0.0.0.0:12345 users:(("sdr_server", ...))
```

**Environment variables for backend:**
```bash
ZMQ_ENDPOINT=tcp://127.0.0.1:5556              # ZMQ PUB from gateway
ZMQ_CMD_ENDPOINT=tcp://127.0.0.1:5555          # ZMQ PULL for commands
WS_PORT=8765                                     # WebSocket port
DIGITAL_TWIN_UPDATE_INTERVAL=0.1                # State broadcast interval (seconds)
DRONE_TIMEOUT=5.0                               # Drone GC timeout (seconds)
```

### Multi-Machine Fleet Deployment (Drones + Gateway)

**Complete verified workflow:**

#### Step 1 — Build ARM binaries (once)

```bash
cd /home/k200/workspace/yarn/sdr-telemetry
./scripts/build_arm.sh
# Output: build_arm/bin/sdr_client (ARM64)
```

#### Step 2 — Deploy sdr_client to all drones

```bash
./scripts/deploy_all.sh deploy
```

What happens:
- Generates unique `client.json` per drone (hostname-based `drone_id`)
- Copies `build_arm/bin/sdr_client` → `/usr/local/bin/` on each drone
- Copies `configs/client.json` → `/etc/sdr-telemetry/`
- Deploys `batman_setup.sh` script (mesh interface configuration)
- For drone-15/drone-16: also deploys `wifi_connect_ap.sh`, `vxlan.sh`, udev rules
- **Targets:** drone-150 → drone-157 on subnet `10.101.129.0/24`

#### Step 3 — Start services on all drones

```bash
./scripts/deploy_all.sh start
```

What happens per drone:
1. Runs `batctl` to set up IBSS ad-hoc (5GHz, 5745 MHz) and `bat0` virtual interface
2. Assigns IPs:
   - `bat0`: `10.0.0.150–157/24` (mesh network)
   - `wlan0`: `192.168.1.150–157/24` (physical IBSS)
3. Starts `sdr_client` as a background process (not systemd yet)
4. Client connects to gateway (IP from `client.json` → default `10.0.0.2`)

#### Step 4 — Start sdr_server on gateway

**On gateway machine** (x86_64, e.g., `10.101.129.2`):

```bash
# Build x86_64 binaries
./scripts/build.sh

# Deploy (if not already done)
scp build/bin/sdr_server k200@10.101.129.2:/usr/local/bin/
ssh k200@10.101.129.2 'sudo chmod +x /usr/local/bin/sdr_server'

# Copy server config
scp configs/server.json k200@10.101.129.2:/tmp/
ssh k200@10.101.129.2 'sudo mv /tmp/server.json /etc/sdr-telemetry/server.json'

# Start sdr_server (use nohup or systemd)
ssh k200@10.101.129.2 'SDR_LOG_STDOUT=1 nohup /usr/local/bin/sdr_server --config /etc/sdr-telemetry/server.json > ~/sdr-server.log 2>&1 &'

# Verify listening
ssh k200@10.101.129.2 'sudo ss -ulpn | grep :12345'
# Expected: udp 0 0 0.0.0.0:12345 users:(("sdr_server", ...))
```

#### Step 5 — Verify end-to-end telemetry

**Check gateway registrations:**

```bash
ssh k200@10.101.129.2 'tail -f ~/sdr-server.log | grep -E "Registered|Active sessions"'
```

Expected output within 30–60 seconds:
```
[Gateway] Drone drone-150 (10.0.0.150) registered, conv=...
[Gateway] Drone drone-151 (10.0.0.151) registered, conv=...
...
[Gateway] Active sessions: 8, Registered drones: 8
```

**Check continuous telemetry flow:**

```bash
ssh k200@10.101.129.2 'tail -f ~/sdr-server.log | grep TELEMETRY'
```

Expected:
```
[Gateway] TELEMETRY from drone-150 (10.0.0.150), conv=..., payload=12KB
[Gateway] TELEMETRY from drone-151 (10.0.0.151), conv=..., payload=13KB
... (updates every second per drone)
```

**Check backend (if running):**

```bash
# Backend connects to 10.101.129.2:5556 (ZMQ PUB)
tail -f /tmp/backend.log | grep "Stats:"
# Expected: drones=8, zmq_rx=<increasing counter>
```

#### Step 6 — Manage services

```bash
# Check status of all drones
./scripts/deploy_all.sh status

# Stop all sdr_client services (keeps batman running)
./scripts/deploy_all.sh stop

# Stop everything including batman mesh
./scripts/deploy_all.sh stop  # then manually: sudo systemctl stop batman-setup

# Cleanup batman interfaces (for testing)
./scripts/deploy_all.sh cleanup

# Install systemd services (auto-start on boot)
./scripts/deploy_all.sh install_service
```

**Notes:**
- `deploy_all.sh` manages **8 drones** (drone-150 → drone-157). Edit the `MACHINES` array in the script to customize.
- The gateway's IP in `client.json` defaults to `10.0.0.2` (configurable in `generate_client_config()` within `deploy_all.sh`).
- For a hybrid two-radio setup (drone-15, drone-16), the script auto-deploys `vxlan.sh` and `udev-wireless.rules`.

---

### Single-Drone Manual Deploy (x86_64 test target)

Use `deploy.sh` for single-machine deployment (e.g., local testing with x86_64 VMs or physical hosts). **This script uses native `build/bin/` binaries** (from `build.sh`), not ARM.

```bash
# Copy binary & config to target drone
./scripts/deploy.sh <drone_ip> /usr/local/bin /etc/sdr-telemetry

# SSH into drone and install systemd service
ssh <drone_ip> 'sudo cp /etc/sdr-telemetry/sdr-client.service /etc/systemd/system/'
ssh <drone_ip> 'sudo systemctl daemon-reload && sudo systemctl enable sdr-client && sudo systemctl start sdr-client'

**Important:** `deploy.sh` requires `./scripts/build.sh` to have been run first (it copies from `build/bin/`). For ARM drones, use `deploy_all.sh` instead.

---

## Verification

After deployment, verify the full data pipeline:

### Check drone mesh interfaces

```bash
# SSH to any drone
ssh k200@10.101.129.150

# Check bat0 interface
ip addr show bat0
# Expected: inet 10.0.0.150/24

# Check originators table (should see other drones)
batctl o
# Expected: list of all 8 drones with TQ (link quality)

# Check client process
ps aux | grep sdr_client | grep -v grep
# Expected: sdr_client running with --config /etc/sdr-telemetry/client.json
```

### Check gateway registrations

```bash
# On gateway (e.g., 10.101.129.2)
ssh k200@10.101.129.2 'tail -f ~/sdr-server.log | grep -E "Registered|Active sessions"'
```

Expected within 30–60 seconds after `deploy_all.sh start`:
```
[Gateway] Drone drone-150 (10.0.0.150) registered, conv=0x...
[Gateway] Drone drone-151 (10.0.0.151) registered, conv=0x...
...
[Gateway] Active sessions: 8, Registered drones: 8
```

### Verify continuous telemetry flow

```bash
ssh k200@10.101.129.2 'tail -f ~/sdr-server.log | grep TELEMETRY'
```

Expected (updates every second per drone):
```
[Gateway] TELEMETRY from drone-150 (10.0.0.150), conv=..., payload=12KB
[Gateway] TELEMETRY from drone-151 (10.0.0.151), conv=..., payload=13KB
...
```

Payload sizes vary based on mesh topology (originators table) and WiFi RSSI data.

### Check backend (digital twin)

```bash
# Backend should show increasing zmq_rx count and drone count
tail -f /tmp/backend.log | grep "Stats:"
```

Expected:
```
Stats: drones=8, ws_clients=0, zmq_rx=1000
Stats: drones=8, ws_clients=0, zmq_rx=1005
...
```

If `drones=0` but gateway shows 8 registered:
- Check ZMQ PUB endpoint: `ssh gateway 'sudo ss -tulpn | grep 5556'`
- Backend logs: `ZMQ SUB connected` → no errors
- Verify firewall allows TCP 5556 from gateway to backend host

---

### Docker Compose (Full Stack)

All services orchestrated with Docker Compose:

```bash
cd deploy
docker-compose up -d
```

**Services:**
| Service | Ports | Purpose |
|---------|-------|---------|
| `questdb` | 9000 (HTTP), 8812 (PostgreSQL), 9009 (ILP) | Time-series database |
| `zmq-bridge` | — | ZMQ → QuestDB ILP bridge |
| `grafana` | 3000 | Dashboards |
| `backend` | 8765 | Digital twin + WebSocket |

Configure via `deploy/.env` (copy from `.env.example`):

```bash
cp deploy/.env.example deploy/.env
# Edit deploy/.env with actual gateway IP
```

Key variables:
```bash
ZMQ_ENDPOINT=tcp://<gateway_ip>:5556
ZMQ_CMD_ENDPOINT=tcp://<gateway_ip>:5555
GRAFANA_USER=admin
GRAFANA_PASSWORD=admin
WS_PORT=8765
```

---

## Testing

### Unit & Integration Tests

**Build with tests:**
```bash
./scripts/build.sh  # BUILD_TESTING=ON by default
```

**Run all tests:**
```bash
cd build
ctest --output-on-failure
```

**Run individually:**
```bash
./tests/unit_tests          # All unit tests
./tests/integration_tests   # End-to-end KCP echo test
```

**Test coverage modules:**
- `kcp_wrapper_test.cpp` — KCP send/retransmit
- `message_test.cpp` — Serialization round-trip
- `command_executor_test.cpp` — Shell command execution safety
- `kcp_server_test.cpp` — Multi-session handling
- `net_utils_test.cpp` — Network helper functions
- `net_stats_collector_test.cpp` — Interface statistics
- `role_manager_test.cpp` — Batman role switching
- `fc_telemetry_collector_test.cpp` — FC UDP receiver

### Traffic Generation & Simulation

Use `scripts/sdr_cli.py` to send commands and generate traffic from the gateway:

```bash
# Send shell command to specific drone
python3 scripts/sdr_cli.py --zmq-push tcp://127.0.0.1:5555 \
  cmd --target 10.0.0.16 "ifconfig"

# Get command output
python3 scripts/sdr_cli.py --zmq-push tcp://127.0.0.1:5555 \
  cmd --target 10.0.0.16 "cat /proc/net/dev"

# Start multicast traffic (sender role)
python3 scripts/sdr_cli.py traffic-start \
  --target 10.0.0.10 \
  --type multicast \
  --role sender \
  --mcast-addr 224.0.0.1 \
  --mcast-port 5001 \
  --pps 500 \
  --duration 30

# Start unicast traffic (receiver role)
python3 scripts/sdr_cli.py traffic-start \
  --target 10.0.0.10 \
  --type unicast \
  --role receiver \
  --dest-ip 10.0.0.20 \
  --dest-port 5001 \
  --pps 1000 \
  --duration 60

# Get traffic statistics
python3 scripts/sdr_cli.py traffic-stats --target 10.0.0.10

# Stop traffic
python3 scripts/sdr_cli.py traffic-stop --target 10.0.0.10
```

### Mesh Performance Tests

**Quick batman throughput test:**
```bash
./scripts/quick_batman_test.sh
# Runs iperf3 between two nodes, reports Mbps
```

**Unicast throughput:**
```bash
./scripts/unicast_iperf_test.sh
# Tests point-to-point performance
```

**Multicast throughput:**
```bash
./scripts/multicast_iperf_test.sh
# Measures group transmission efficiency
```

**Multi-hop throughput:**
```bash
./scripts/multi_hop_iperf_test.sh
# Tests routing across 3+ nodes
```

**Video streaming quality:**
```bash
cd scripts/video_test
./run_all.sh
# Tests: frame loss rate, RTT, RTCP stats
```

**Mixed traffic patterns:**
```bash
cd scripts/mixed_traffic_test
./run.sh
# Combines video + telemetry + commands

```

**Stability stress tests:**
```bash
cd scripts/20260505_mt7916_stability_test
./run_suite.sh
# Long-run, bandwidth switching, restart recovery
```

### Mock Client

Simulate a drone without hardware:

```bash
./build/bin/mock_client --server-ip 127.0.0.1 --server-port 12345 \
  --drone-id drone-test-01 --interval 1000
```

---

## Configuration

### KCP Parameters

Reliable UDP tuning — adjust for your link characteristics:

| Parameter | Default | Recommended (high-latency) | Notes |
|-----------|---------|---------------------------|-------|
| `mtu` | 1200 | 1200–1400 | Keep < 1500 to avoid fragmentation |
| `nodelay` | 1 | 1 | Disable Nagle — lower latency |
| `interval_ms` | 10 | 10–50 | Update frequency |
| `resend` | 2 | 2–3 | Fast retransmit threshold |
| `nc` | 1 | 1 | No congestion control (Turbo) |
| `sndwnd`/`rcvwnd` | 128 | 256+ | High-bandwidth links |

### Client Configuration

Key fields in `client.json`:

| Field | Description | Example |
|-------|-------------|---------|
| `server_ip` | Gateway IP address | `"10.0.0.87"` |
| `server_port` | KCP listen port on gateway | `12345` |
| `mesh_interface` | Batman-adv virtual iface | `"bat0"` |
| `drone_id` | Unique node identifier | `"drone-15"` |
| `send_interval_ms` | Telemetry broadcast interval | `1000` |

**Conv derivation:** The client automatically computes the KCP conversation ID from the MAC address of `mesh_interface`. No manual `conv` configuration needed.

### Server Configuration

Key fields in `server.json`:

| Field | Description | Default |
|-------|-------------|---------|
| `bind_ip` | Listen address | `"0.0.0.0"` |
| `bind_port` | KCP UDP port | `12345` |
| `zmq.pull_endpoint` | CMD_REQUEST subscriber | `"tcp://127.0.0.1:5555"` |
| `zmq.pub_endpoint` | Telemetry publisher | `"tcp://0.0.0.0:5556"` |

**Session timeout:** Server auto-evicts inactive clients after 5 minutes (hardcoded).

---

## Architecture Overview

### Component Diagram

```
┌────────────────┐       UDP/KCP        ┌──────────────┐      ZMQ      ┌─────────────┐
│   sdr_client   │ ◄──────────────────► │  sdr_server  │ ◄────────►  │   Backend   │
│   (C++ on drone)│  (Reliable UDP)    │ (C++ Gateway)│  (Pub/Sub)  │  (Python)   │
└────────────────┘                     └──────┬───────┘              └──────┬──────┘
       │                                        │                            │
       │ batman-adv mesh                        │ ZMQ PUSH                   │ WebSocket
       ▼                                        ▼                            ▼
┌────────────────┐                     ┌──────────────┐              ┌──────────────┐
│ bat0 (virtual) │                     │ QuestDB ILP  │              │ Foxglove /   │
│ 10.0.0.0/24    │                     │  (TSDB)      │              │ Frontend UI  │
└────────────────┘                     └──────────────┘              └──────────────┘
       │
       │ Flight Controller (MAVLink → JSON)
       ▼
┌────────────────┐
│  FC Telemetry  │ (UDP port 20000)
│  (GPS, battery)│
└────────────────┘
```

### Data Flow

1. **Client → Server (telemetry):**
   - Reads batman-adv originators & neighbors (`batctl o`, `batctl n`)
   - Reads WiFi RSSI (`iw dev wlan0 station dump`)
   - Reads network interface counters (`/sys/class/net/`)
   - Receives FC telemetry via UDP (JSON)
   - Packs into protobuf message, compresses with zstd
   - Sends over KCP (UDP port 12345)

2. **Server → Backend:**
   - Accepts KCP sessions (one per client)
   - Decompresses, unpacks TELEMETRY messages
   - Publishes to ZMQ PUB endpoint (`tcp://0.0.0.0:5556`, topic `"telemetry"`)
   - Subscribes to ZMQ PULL (`tcp://127.0.0.1:5555`) for CMD_REQUEST
   - Routes command responses back via ZMQ PUB (`"cmd_resp"`)

3. **Backend (digital twin):**
   - Maintains in-memory state of all drones
   - Broadcasts updates via WebSocket to UI
   - Forwards UI commands → ZMQ PUSH → gateway

4. **ZMQ Bridge:**
   - Subscribes to `"telemetry"` topic
   - Parses messages, writes to QuestDB via ILP
   - Enables Grafana dashboards

### Key Classes

| Component | Class | Responsibility |
|-----------|-------|----------------|
| Client | `TelemetryCollector` | Aggregates mesh + NIC + FC data |
| Client | `KcpSender` | Manages KCP session, zstd compression |
| Client | `CommandExecutor` | Runs remote shell commands |
| Server | `KcpServer` | Multi-session KCP acceptor |
| Server | `SessionManager` | Tracks clients (IP → conv → drone_id) |
| Server | `ZmqBridge` | PUB telemetry, SUB commands |

---

## Network Ports

| Service | Host | Port | Protocol | Purpose |
|---------|------|------|----------|---------|
| sdr_server (KCP) | Gateway | 12345 | UDP | Telemetry ingress from all clients |
| Backend ZMQ PUB | Gateway | 5556 | TCP | Telemetry → backend/bridge |
| Backend ZMQ PULL | Gateway | 5555 | TCP | Command ingress from UI |
| Backend WebSocket | Gateway | 8765 | WS | Foxglove Studio UI |
| QuestDB HTTP | Gateway | 9000 | HTTP | Web console |
| QuestDB ILP | Gateway | 9009 | TCP | High-perf time-series write |
| QuestDB PostgreSQL | Gateway | 8812 | PostgreSQL | SQL queries |
| Grafana | Gateway | 3000 | HTTP | Dashboards |
| FC Telemetry | Drone | 20000 | UDP | Flight controller data |

**Network segments (typical):**
- Batman mesh: `10.0.0.0/24` (virtual `bat0`)
- IBSS ad-hoc: `192.168.1.0/24` (physical WiFi)
- Management/SSH: `10.101.129.0/24`

---

## CLI Reference

### sdr_client

```bash
./build/bin/sdr_client [OPTIONS]

Options:
  -c, --config FILE        JSON config file
  -s, --server-ip IP       Server IP (default: 127.0.0.1)
  -p, --server-port PORT   Server port (default: 12345)
  -i, --interval MS        Telemetry send interval (default: 1000)
  -h, --help               Show help message
```

**Example:**
```bash
./build/bin/sdr_client --config configs/client.json
```

### sdr_server

```bash
./build/bin/sdr_server [OPTIONS]

Options:
  -c, --config FILE        JSON config file
  -b, --bind-ip IP         Bind IP (default: 0.0.0.0)
  -p, --port PORT          Bind port (default: 12345)
  -h, --help               Show help message
```

**Example:**
```bash
./build/bin/sdr_server --config configs/server.json
```

### sdr_cli.py (Python control utility)

```bash
# Send shell command to drone
python3 scripts/sdr_cli.py --zmq-push tcp://127.0.0.1:5555 \
  cmd --target 10.0.0.16 "ls -la /tmp"

# Start traffic generator
python3 scripts/sdr_cli.py traffic-start \
  --target 10.0.0.10 \
  --type multicast \
  --role sender \
  --mcast-addr 224.0.0.1 \
  --mcast-port 5001 \
  --pps 500 \
  --duration 30

# Query traffic stats
python3 scripts/sdr_cli.py traffic-stats --target 10.0.0.10

# Stop traffic
python3 scripts/sdr_cli.py traffic-stop --target 10.0.0.10
```

---

## Mesh Interface Setup (batman-adv)

### Quick Setup (Gateway)

```bash
# Identify wireless interface
iw dev

# Configure for IBSS mesh
sudo ip link set wlx00c0cab96bed down
sudo iw dev wlx00c0cab96bed set type ibss
sudo iw dev wlx00c0cab96bed ibss join batman-net 5745 fixed-freq

# Enable batman-adv
sudo modprobe batman-adv
sudo ip link add name bat0 type batadv
sudo batctl if add wlx00c0cab96bed
sudo ip link set bat0 up

# Assign IP
sudo ip addr add 10.0.0.87/24 dev bat0
sudo ip addr add 192.168.1.87/24 dev wlx00c0cab96bed  # Optional: IBSS IP
```

### Persistent Setup (Systemd)

The `batman_setup.sh` script automates this. Install as a service:

```bash
sudo cp deploy/batman-setup.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable batman-setup
sudo systemctl start batman-setup
```

### Verify Mesh

```bash
# Check originators table
batctl o

# Check neighbors
batctl n

# Check interfaces
batctl i

# Check TQ (link quality) for specific neighbor
batctl n | grep DRONE_IP

# Ping through mesh
ping -I bat0 10.0.0.16
```

---

## Troubleshooting

### Build fails: `fatal error: zmq.h: No such file or directory`

**Fix:** Install ZeroMQ dev package
```bash
sudo apt install libzmq3-dev
```

### Server doesn't receive telemetry

**Checklist:**
1. Is `sdr_server` running? `ps aux | grep sdr_server`
2. Is UDP port 12345 open? `sudo netstat -ulpn | grep 12345`
3. Does client config have correct `server_ip`? Check `/etc/sdr-telemetry/client.json`
4. Is firewall blocking? `sudo ufw status`
5. Check server logs: `tail -f /tmp/sdr-server.log`

### Client can't reach server (connection timeout)

**Diagnose:**
```bash
# From drone: Check mesh interface
ip link show bat0
batctl o                     # Should see gateway in originators

# Test KCP path
ping -I bat0 <gateway_ip>

# Check server reachable
nc -u <gateway_ip> 12345 -zv

# View client logs
tail -f /tmp/sdr-client.log
```

### High packet loss in video streaming

**Possible causes:**
1. Weak WiFi signal — check RSSI: `iw dev wlan0 station dump`
2. Congested channel — switch to 5GHz if supported
3. MTU mismatch — ensure `mtu: 1200` in both client & server configs
4. Overloaded server — monitor CPU: `htop`

**Mitigation:**
- Lower video bitrate
- Increase `send_interval_ms` (reduce telemetry frequency)
- Add `resend: 3` to KCP config

### Docker services fail to start

```bash
# View logs
docker-compose logs
docker-compose logs backend
docker-compose logs zmq-bridge

# Check port conflicts
sudo netstat -tulpn | grep -E '9000|5555|5556|8765'

# Restart
docker-compose down
docker-compose up -d
```

### No nodes appear in Grafana

1. Verify data in QuestDB:
   ```bash
   # QuestDB console
   curl http://localhost:9000/exec?query=SELECT+*+FROM+telemetry+LIMIT+5
   ```

2. Check ZMQ bridge connectivity:
   ```bash
   # Bridge logs
   docker-compose logs zmq-bridge
   ```

3. Confirm backend is publishing:
   ```bash
   # Test WebSocket
   websocat ws://localhost:8765/ws/state
   ```

### Systemd service won't start

```bash
# Check service status
sudo systemctl status sdr-client

# View journal
sudo journalctl -u sdr-client -f

# Common issues:
# - Config file missing at /etc/sdr-telemetry/client.json
# - Binary not at /usr/local/bin/sdr_client
# - Mesh interface not up (Requires: bat0)

# Test manually first
sudo /usr/local/bin/sdr_client --config /etc/sdr-telemetry/client.json
```

### ARM binary fails with "exec format error"

**Cause:** Built for wrong architecture (e.g., x86 instead of ARM64)

**Fix:**
```bash
file build_arm/bin/sdr_client
# Should show: ELF 64-bit LSB executable, ARM aarch64

# Rebuild with proper toolchain
./scripts/build_arm.sh
```

### Port 12345 already in use (zombie sdr_server)

**Symptom:** `[error] [KCPServer] Failed to bind to port 12345`

**Diagnose:**
```bash
# Check who holds port
sudo ss -ulpn | grep :12345

# Check if process is zombie (STAT = Z)
ps -p <PID> -o pid,stat,cmd
# If STAT contains 'Z', it's a zombie
```

**Fix:**
```bash
# Kill parent process (often tmux or shell)
sudo kill -9 <parent_pid>
# Or kill -9 <zombie_pid> then kill -HUP <parent_pid>
# If all else fails, reboot the machine
```

### Port 8765 already in use (backend conflict)

**Symptom:** `OSError: [Errno 98] error while attempting to bind on address ('0.0.0.0', 8765)`

**Fix:**
```bash
# Find and kill existing backend
sudo fuser -k 8765/tcp
# Or: sudo kill -9 $(sudo ss -tulpn | grep :8765 | awk '{print $6}' | cut -d',' -f2 | cut -d'=' -f2)

# Start backend on alternate port
WS_PORT=8766 python3 backend.py
```

### Backend shows `drones=0` but gateway shows registered drones

**Cause:** ZMQ PUB endpoint mismatch or network/firewall blocking.

**Diagnose:**
```bash
# 1. Verify gateway ZMQ PUB is listening
ssh gateway 'sudo ss -tulpn | grep 5556'
# Expected: tcp 0 0 0.0.0.0:5556

# 2. Test connectivity from backend host
nc -zv <gateway_ip> 5556

# 3. Check backend logs for ZMQ connection
tail -f /tmp/backend.log | grep ZMQ
# Expected: "ZMQ SUB connected to tcp://<gateway>:5556"
```

**Fix:** Set correct `ZMQ_ENDPOINT` when starting backend:
```bash
ZMQ_ENDPOINT=tcp://10.101.129.2:5556 python3 backend.py
```

### `sdr_cli.py` command times out (no response)

**Cause:** The `mock_client` does **not** implement command execution. Only real `sdr_client` on drones handles CMD_REQUEST.

**Verify:** Gateway log shows CMD_REQUEST but no CMD_RESPONSE:
```
[Gateway] Received CMD_REQUEST from ... target=10.0.0.99
[no response follows]
```

**Fix:** Test with real drone client, not mock_client.

### Deploy fails: "Permission denied" when copying files

**Cause:** SCP destination is `/tmp` or root-owned directory without write permission.

**Fix:** Copy to user's home first, then `sudo mv`:
```bash
scp file user@host:/home/user/
ssh user@host 'sudo mv /home/user/file /target/ && sudo chown root:root /target/'
```

### Deploy fails: "No such file or directory" for `build_arm/bin/sdr_client`

**Cause:** `build_arm.sh` not run, or failed.

**Fix:**
```bash
# Verify ARM binaries exist
ls -l build_arm/bin/sdr_client
# If missing, run ARM build
./scripts/build_arm.sh
```

### Drone fails to register (no "registered" log on gateway)

**Checklist:**
1. Is batman mesh up? `ssh drone 'ip link show bat0'` → should be UP
2. Does client have correct gateway IP? `cat /etc/sdr-telemetry/client.json`
3. Is sdr_server running on gateway? `ssh gateway 'ps aux | grep sdr_server'`
4. Is UDP 12345 reachable from drone? `ssh drone 'nc -u -z <gateway_ip> 12345'`
5. Check client logs: `ssh drone 'tail -f /tmp/sdr-client.log'`

### Mesh interface (`bat0`) not coming up

```bash
# On drone, check wlan0
iw dev wlan0 info
# Should show type IBSS (ad-hoc)

# If not, re-run batman setup
sudo ./scripts/batman_setup.sh

# Check batctl module
lsmod | grep batman
# If not loaded: sudo modprobe batman_adv
```

---

## Related Documentation

- **Telemetry Server Architecture:** [[telemetry_server]] — Server component design
- **KCP Protocol:** [[kcp]] — Reliable UDP transport layer
- **Batman-adv Mesh:** [[batman_adv]] — Layer-2 mesh routing
- **Split MAC Architecture:** [[split_mac]] — Hardware/software MAC split
- **Deployment Guide (detailed):** `docs/raw/DEPLOYMENT_GUIDE.md`
- **Test Plans:** `docs/raw/plans/` — Comprehensive test suites

---

## Quick-Start Cheat Sheet

### Local development (single machine)

```bash
# Build x86_64 binaries
./scripts/build.sh

# Start server locally
./build/bin/sdr_server --config configs/server.json &

# Start backend
cd deploy/backend && \
  ZMQ_ENDPOINT=tcp://127.0.0.1:5556 \
  ZMQ_CMD_ENDPOINT=tcp://127.0.0.1:5555 \
  python3 backend.py &

# Start monitoring (QuestDB + Grafana)
cd ../.. && docker-compose up -d

# Run test suite
cd build && ctest --output-on-failure
```

### Fleet deployment (8 drones + remote gateway)

```bash
# On workstation (build machine)
cd /home/k200/workspace/yarn/sdr-telemetry

# 1. Build ARM binaries for drones
./scripts/build_arm.sh

# 2. Deploy sdr_client to all 8 drones
./scripts/deploy_all.sh deploy

# 3. Start batman mesh + sdr_client on all drones
./scripts/deploy_all.sh start

# 4. Deploy sdr_server to remote gateway (x86_64)
./scripts/build.sh
scp build/bin/sdr_server k200@10.101.129.2:/usr/local/bin/
ssh k200@10.101.129.2 'sudo chmod +x /usr/local/bin/sdr_server'
scp configs/server.json k200@10.101.129.2:/tmp/
ssh k200@10.101.129.2 'sudo mv /tmp/server.json /etc/sdr-telemetry/server.json'

# 5. Start sdr_server on remote gateway
ssh k200@10.101.129.2 'SDR_LOG_STDOUT=1 nohup /usr/local/bin/sdr_server --config /etc/sdr-telemetry/server.json > ~/sdr-server.log 2>&1 &'

# 6. Verify telemetry flow (on gateway)
ssh k200@10.101.129.2 'tail -f ~/sdr-server.log | grep -E "Registered|Active sessions"'
# Expected within 60s: Active sessions: 8, Registered drones: 8

# 7. (Optional) Start backend on local/remote host
ZMQ_ENDPOINT=tcp://10.101.129.2:5556 \
ZMQ_CMD_ENDPOINT=tcp://10.101.129.2:5555 \
python3 deploy/backend/backend.py

# 8. Check backend receiving telemetry
tail -f /tmp/backend.log | grep "Stats:"
# Expected: drones=8, zmq_rx=<increasing>
```

### Verification checklist

| Check | Command | Expected |
|-------|---------|---------|
| Drone bat0 up | `ssh drone 'ip link show bat0'` | `state UP` |
| Drone sees mesh | `ssh drone 'batctl o'` | 8 originators listed |
| Gateway listening | `ssh gw 'ss -ulpn \| grep :12345'` | `*:12345` bound by sdr_server |
| Drones registered | `ssh gw 'tail -n 50 ~/sdr-server.log \| grep "Active sessions"'` | `Active sessions: 8` |
| Telemetry flowing | `ssh gw 'tail -f ~/sdr-server.log \| grep TELEMETRY'` | 8 lines/sec, payload 5–13KB |
| Backend receiving | `tail -f /tmp/backend.log \| grep Stats` | `drones=8, zmq_rx=<rising>` |

### Stop / cleanup

```bash
# Stop all drone clients (keep batman running)
./scripts/deploy_all.sh stop

# Full cleanup (batman interfaces + IPs)
./scripts/deploy_all.sh cleanup

# Stop remote gateway
ssh k200@10.101.129.2 'sudo kill $(pgrep -f sdr_server)'

# Stop local backend
pkill -f backend.py
```

---

**Last updated:** 2026-05-11 (verified end-to-end with 8-drone fleet)
