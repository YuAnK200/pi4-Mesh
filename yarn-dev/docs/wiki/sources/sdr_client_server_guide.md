---
title: SDR Client & Server Build, Deploy & Test Guide
type: source
tags: [sdr-client, sdr-server, build, deployment, testing, guide, arm-cross-compile, fleet-deployment]
sources: []
related: [[telemetry_server]], [[kcp]], [[batman_adv]]
updated: 2026-05-11
---

# SDR Client & Server — Build, Deploy & Test Guide

**Source:** `docs/raw/guides/sdr_client_server_guide.md`  
**Last updated:** 2026-05-11 (verified end-to-end with 8-drone fleet)  
**Read time:** ~15 min

---

## Executive Summary

Complete operational guide for the **sdr_client** (UAV/edge) and **sdr_server** (gateway) components of the SDR Mesh Telemetry system. Covers native x86_64 and ARM64 cross-compilation, single-machine and multi-drone fleet deployment, verification procedures, and troubleshooting.

**Key takeaway:** The deployment workflow has a critical dependency order:
```
build_arm.sh → build_arm/bin/sdr_client → deploy_all.sh deploy → deploy_all.sh start → sdr_server receives telemetry
```
`deploy_all.sh` **requires** `build_arm.sh` to have been run first (it copies from `build_arm/bin/`). For x86_64 gateway deployment, use `build.sh` → `build/bin/` instead.

**Verified environment:**
- Gateway: `10.101.129.2` (x86_64 Intel i7-8559U, Ubuntu 24.04)
- Drones: 8 × drone-150 – drone-157 (ARM64, Ubuntu 24.04)
- Network: Mgmt `10.101.129.0/24`, Batman mesh `10.0.0.0/24` (IBSS 5 GHz, 5745 MHz)
- Result: **8/8 drones registered**, continuous telemetry flow (5–13 KB/s per drone), backend digital twin receiving via ZMQ

---

## What's Inside

The guide is organized into 9 major sections:

1. **Prerequisites & Dependencies** — Native build (x86_64) and ARM cross-compile toolchain, third-party libraries (KCP, ZeroMQ, spdlog, zstd)
2. **Building** — `build.sh` (native), `build_arm.sh` (Docker-based ARM cross-compile), CMake options, frontend Angular build
3. **Deployment** — Three modes:
   - Single machine (local development, all-in-one)
   - Remote gateway via SSH (gateway on separate host)
   - Fleet deployment (`deploy_all.sh` → 8 drones)
   - Docker Compose (QuestDB + Grafana + backend)
4. **Testing** — Unit/integration tests (59 tests, GoogleTest), traffic simulation (`sdr_cli.py`), mesh performance tests (iperf3, video streaming, stability suites)
5. **Configuration** — KCP parameters (MTU, nodelay, windows), client `client.json`, server `server.json`
6. **Architecture Overview** — Component diagram, data flow (client → server → ZMQ → backend → WebSocket), key C++ classes
7. **Network Ports** — Reference table (KCP 12345/UDP, ZMQ 5555/5556/TCP, WS 8765, QuestDB 9000/8812/9009, Grafana 3000)
8. **CLI Reference** — `sdr_client`, `sdr_server`, `sdr_cli.py` usage
9. **Troubleshooting** — 12 common issues with diagnosed fixes (build errors, port conflicts, mesh down, telemetry not flowing)

---

## Key Sections

### Build Dependency Matrix（重要）

| Target | Build Script | Binary Location | Deploy Script |
|--------|--------------|-----------------|---------------|
| Gateway (x86_64) | `./scripts/build.sh` | `build/bin/` | `deploy.sh` or manual SCP |
| Drones (ARM64) | `./scripts/build_arm.sh` | `build_arm/bin/` | `deploy_all.sh` **(required)** |
| Single drone test (x86_64) | `./scripts/build.sh` | `build/bin/` | `deploy.sh` |

**Critical:** `deploy_all.sh deploy` copies `build_arm/bin/sdr_client` to drones. If `build_arm.sh` was not run, deployment fails with "No such file or directory".

### Multi-Machine Fleet Workflow（驗證流程）

**Step-by-step (verified):**

```bash
# workstation
./scripts/build_arm.sh                    # → build_arm/bin/sdr_client (ARM64)
./scripts/deploy_all.sh deploy            # → copies to drone-150..157
./scripts/deploy_all.sh start             # → starts batman mesh + sdr_client

# remote gateway (10.101.129.2)
./scripts/build.sh                        # → build/bin/sdr_server (x86_64)
scp build/bin/sdr_server k200@10.101.129.2:/usr/local/bin/
scp configs/server.json k200@10.101.129.2:/etc/sdr-telemetry/
ssh k200@10.101.129.2 'nohup /usr/local/bin/sdr_server --config /etc/sdr-telemetry/server.json &'

# verification
ssh k200@10.101.129.2 'tail -f ~/sdr-server.log | grep -E "Registered|Active sessions"'
# → [Gateway] Active sessions: 8, Registered drones: 8
```

**Timing:** Drones register within 30–60 seconds of `deploy_all.sh start`. Telemetry flows continuously thereafter (~1 msg/sec per drone).

### Verification Steps（實測有效）

| Check | Command | Expected result |
|-------|---------|-----------------|
| Drone bat0 interface | `ssh drone 'ip link show bat0'` | `state UP`, inet `10.0.0.150/24` |
| Mesh neighbors | `ssh drone 'batctl o'` | 8 originators listed, TQ 0–255 |
| Gateway listening | `ssh gw 'ss -ulpn \| grep :12345'` | `udp … 0.0.0.0:12345` → `sdr_server` |
| Drones registered | `ssh gw 'tail -n 100 ~/sdr-server.log \| grep "Active sessions"'` | `Active sessions: 8` |
| Telemetry flow | `ssh gw 'tail -f ~/sdr-server.log \| grep TELEMETRY'` | 8 lines/sec, payload 5–13 KB |
| Backend receiving | `tail -f /tmp/backend.log \| grep Stats` | `drones=8, zmq_rx=<rising counter>` |

### Troubleshooting Highlights（從實戰學到的）

- **Port 12345 bind fails** → Old zombie `sdr_server` (PID in `Zs` state). Kill parent process (often `tmux`) or reboot.
- **Backend shows `drones=0`** → Check `ZMQ_ENDPOINT` points to gateway's IP (not `host.docker.internal` when remote).
- **`sdr_cli.py` command times out** → `mock_client` does not implement command handling; only real drone clients respond.
- **ARM "exec format error"** → Deployed x86_64 binary to ARM drone. Re-run `./scripts/build_arm.sh`.
- **`deploy_all.sh` "No such file"** → Forgot to run `build_arm.sh`. ARM binaries missing from `build_arm/bin/`.

---

## Architecture & Data Flow

```
┌────────────────┐       UDP/KCP (port 12345)       ┌──────────────┐      ZMQ      ┌─────────────┐
│   sdr_client   │ ◄──────────────────────────────► │  sdr_server  │ ◄────────►  │   Backend   │
│   (C++ on ARM) │  (Reliable UDP, zstd+msgpack)   │ (C++ Gateway)│  (Pub/Sub)  │  (Python)   │
└────────────────┘                                 └──────┬───────┘              └──────┬──────┘
       │                                                       │                            │
       │ batman-adv mesh (bat0, 10.0.0.0/24)                 │ ZMQ PUSH                   │ WebSocket
       ▼                                                       ▼                            ▼
┌────────────────┐                                     ┌──────────────┐              ┌──────────────┐
│ batctl o/n     │                                     │ QuestDB ILP  │              │ Foxglove /   │
│ (topology)     │                                     │  (TSDB)      │              │ Frontend UI  │
└────────────────┘                                     └──────────────┘              └──────────────┘
```

**Data path:**
1. Client collects: batman-adv originators/neighbors (`batctl o`/`n`), WiFi RSSI (`iw`), NIC stats (`/sys/class/net/`), FC telemetry (UDP 20000 JSON)
2. Client packs → protobuf → zstd+msgpack → KCP conv (derived from MAC) → UDP 12345
3. Server: multi-session KCP acceptor, decompresses, publishes to ZMQ topics `"telemetry"` and `"cmd_resp"`
4. Backend: Digital Twin state, WebSocket broadcast, command routing
5. ZMQ Bridge → QuestDB ILP → Grafana dashboards

---

## Component Responsibilities

| Component | File/Location | Role |
|-----------|---------------|------|
| **sdr_client** | `src/client/main.cpp` | Telemetry collection + KCP sender |
| **sdr_server** | `src/server/main.cpp` | KCP server + ZMQ gateway |
| **KCP wrapper** | `src/kcp/kcp_wrapper.cpp` | Reliable UDP session (ikcp.c) |
| **Session manager** | `src/server/session_manager.cpp` | Drone registration + conv mapping |
| **Telemetry collector** | `src/client/telemetry_collector.cpp` | batctl + iw + /sys/ parsing |
| **Command executor** | `src/command/command_executor.cpp` | Remote shell via KCP CMD_REQUEST |
| **Backend** | `deploy/backend/backend.py` | Digital twin + WebSocket server |
| **ZMQ Bridge** | `deploy/zmq-bridge/bridge.py` | Telemetry → QuestDB ILP |

---

## Configuration Reference

### KCP Parameters (`client.json` / `server.json`)

| Parameter | Default | Recommended | Notes |
|-----------|---------|-------------|-------|
| `mtu` | 1200 | 1200–1400 | Keep < 1500 to avoid IP fragmentation |
| `nodelay` | 1 | 1 | Disable Nagle algorithm (lower latency) |
| `interval_ms` | 10 | 10–50 | Internal KCP update interval |
| `resend` | 2 | 2–3 | Fast retransmit threshold |
| `nc` | 1 | 1 | No congestion control (Turbo mode) |
| `sndwnd` / `rcvwnd` | 128 | 256+ | High-bandwidth links |

### Client Config (`client.json`)

```json
{
  "kcp": { "mtu": 1200, "nodelay": 1, "interval_ms": 10, "resend": 2, "nc": 1, "sndwnd": 128, "rcvwnd": 128 },
  "client": {
    "server_ip": "10.0.0.2",          // Gateway IP (on bat0 mesh)
    "server_port": 12345,             // KCP UDP port
    "send_interval_ms": 1000,         // Telemetry broadcast interval
    "mesh_interface": "bat0",         // Batman virtual interface
    "drone_id": "drone-150",          // Unique ID (auto-generated by deploy_all.sh)
    "batctl_path": "/usr/sbin/batctl"
  },
  "fc_telemetry": { "bind_ip": "0.0.0.0", "port": 20000, "protocol": "json" }
}
```

**Note:** `conv` (KCP conversation ID) is auto-derived from the MAC address of `mesh_interface`. No manual configuration needed.

### Server Config (`server.json`)

```json
{
  "kcp": { ...same as client... },
  "server": { "bind_port": 12345, "bind_ip": "0.0.0.0" },
  "zmq": {
    "pull_endpoint": "tcp://127.0.0.1:5555",   // CMD_REQUEST from backend
    "pub_endpoint": "tcp://0.0.0.0:5556"       // Telemetry to backend/bridge
  }
}
```

**Session timeout:** 5 minutes (hardcoded). Inactive clients are evicted automatically.

---

## Testing & Validation

### Unit & Integration Tests (59 tests)

```bash
cd build
ctest --output-on-failure
# All 59 tests pass in ~4 seconds
```

Coverage: KCP wrapper, message serialization (protobuf + msgpack + zstd), command executor (timeout, truncation, safety), KCP multi-session server, net_utils (CRC32, MAC→conv), net_stats collector, role manager (batctl mode switching), FC telemetry collector (UDP JSON), echo test (KCP round-trip).

### Traffic Simulation (`sdr_cli.py`)

```bash
# Send shell command to drone (real hardware only; mock_client doesn't implement)
python3 scripts/sdr_cli.py --target 10.0.0.150 --command "uptime" --zmq-push tcp://10.101.129.2:5555

# Start multicast traffic generation (sends CMD_REQUEST → drone runs iperf)
python3 scripts/sdr_cli.py traffic-start \
  --target 10.0.0.150 --type multicast --role sender \
  --mcast-addr 224.0.0.1 --mcast-port 5001 --pps 500 --duration 30

# Query traffic stats
python3 scripts/sdr_cli.py traffic-stats --target 10.0.0.150

# Stop traffic
python3 scripts/sdr_cli.py traffic-stop --target 10.0.0.150
```

### Mesh Performance Test Scripts

| Script | Purpose |
|--------|---------|
| `scripts/quick_batman_test.sh` | iperf3 throughput between two nodes |
| `scripts/unicast_iperf_test.sh` | Point-to-point performance |
| `scripts/multicast_iperf_test.sh` | Group transmission efficiency |
| `scripts/multi_hop_iperf_test.sh` | 3+ node routing throughput |
| `scripts/video_test/run_all.sh` | Video streaming (frame loss, RTT, RTCP) |
| `scripts/mixed_traffic_test/run.sh` | Combined video + telemetry + commands |
| `scripts/20260505_mt7916_stability_test/run_suite.sh` | Long-run stress, restart recovery |

---

## Verification Checklist (Post-Deployment)

After `deploy_all.sh start`, verify within 60 seconds:

```bash
# 1. Gateway sees 8 registered drones
ssh k200@10.101.129.2 'tail -n 50 ~/sdr-server.log | grep "Active sessions"'
# OUTPUT: [Gateway] Active sessions: 8, Registered drones: 8

# 2. Continuous telemetry from all drones
ssh k200@10.101.129.2 'tail -f ~/sdr-server.log | grep TELEMETRY'
# OUTPUT: [Gateway] TELEMETRY from drone-150 (10.0.0.150), conv=0x..., payload=13203B
#         [Gateway] TELEMETRY from drone-151 (10.0.0.151), conv=0x..., payload=13156B
#         ... (8 lines per second)

# 3. Drone mesh interfaces up
ssh k200@10.101.129.150 'ip link show bat0'
# OUTPUT: 8: bat0: <BROADCAST,MULTICAST,NOARP,UP,LOWER_UP> mtu 1500 …

# 4. Drone sees full mesh topology
ssh k200@10.101.129.150 'batctl o | wc -l'
# OUTPUT: 9  (header + 8 originators including itself)

# 5. Backend receiving (if running)
tail -f /tmp/backend.log | grep "Stats:"
# OUTPUT: Stats: drones=8, ws_clients=0, zmq_rx=1000+  (counter increasing)
```

**If any check fails:** See Troubleshooting section below.

---

## Common Pitfalls & Fixes

### ❌ `deploy_all.sh` fails: "No such file or directory: build_arm/bin/sdr_client"

**Cause:** `build_arm.sh` not executed or failed.  
**Fix:** Run `./scripts/build_arm.sh` first. Verify `build_arm/bin/sdr_client` exists (should be ~2.1 MB, ELF ARM aarch64).

### ❌ Gateway port 12345 already in use

**Diagnose:**
```bash
ssh gw 'sudo ss -ulpn | grep :12345'
# If PID shows, check if zombie:
ps -p <PID> -o pid,stat,cmd  # STAT contains 'Z' → zombie
```

**Fix:** Kill parent process (often `tmux` holding defunct child):
```bash
ssh gw 'sudo kill -9 <parent_pid>'
# If zombie persists, reboot gateway.
```

### ❌ Backend shows `drones=0` but gateway log shows `Active sessions: 8`

**Cause:** Backend connected to wrong ZMQ endpoint (default `host.docker.internal:5556` only works for local Docker).  
**Fix:** Start backend with correct gateway IP:
```bash
ZMQ_ENDPOINT=tcp://10.101.129.2:5556 \
ZMQ_CMD_ENDPOINT=tcp://10.101.129.2:5555 \
python3 backend.py
```

### ❌ `sdr_cli.py` command times out

**Cause:** `mock_client` does not implement CMD_REQUEST handling. Only real `sdr_client` on drone hardware executes remote commands.  
**Workaround:** Test with actual drone, or use traffic generation (which doesn't require reply).

### ❌ Drone doesn't register (no "registered" log on gateway)

**Checklist:**
1. `ssh drone 'ip link show bat0'` → must be `state UP`
2. `ssh drone 'cat /etc/sdr-telemetry/client.json'` → `server_ip` must match gateway's bat0 IP
3. `ssh gw 'ps aux | grep sdr_server'` → server running
4. `ssh drone 'nc -u -z <gateway_bat0_ip> 12345'` → reachable (succeeds)
5. `ssh drone 'tail -f /tmp/sdr-client.log'` → look for "ACK received" or errors

### ❌ `bat0` interface not coming up

```bash
# On drone
sudo ./scripts/batman_setup.sh   # Re-run setup (requires root)
sudo modprobe batman_adv         # Load kernel module if missing
iw dev wlan0 info                # Should show type IBSS (ad-hoc)
```

---

## Related Entities

This guide documents operational use of the following system components:

- **[[telemetry_server]]** — sdr_server gateway architecture, KCP session management, ZMQ bridging
- **[[kcp]]** — Reliable UDP transport protocol (ikcp.c), conv derivation, MTU tuning
- **[[batman_adv]]** — Layer-2 mesh routing, IBSS ad-hoc setup, originator tables, TQ metrics

For deeper architectural context, see those entity pages.

---

## Quick Reference

### One-liners

```bash
# Full fleet deployment (8 drones)
./scripts/build_arm.sh && ./scripts/deploy_all.sh deploy && ./scripts/deploy_all.sh start

# Check all drone status
./scripts/deploy_all.sh status

# Stop all drone clients
./scripts/deploy_all.sh stop

# Remote gateway deploy (x86_64)
scp build/bin/sdr_server k200@10.101.129.2:/usr/local/bin/ && \
ssh k200@10.101.129.2 'sudo chmod +x /usr/local/bin/sdr_server && \
  nohup /usr/local/bin/sdr_server --config /etc/sdr-telemetry/server.json &'

# Verify gateway receiving from all 8
ssh k200@10.101.129.2 'tail -n 20 ~/sdr-server.log | grep "Active sessions"'
# Expected: Active sessions: 8

# Run all tests
cd build && ctest --output-on-failure  # 59/59 pass
```

### File Locations

| Artifact | Path |
|----------|------|
| ARM binaries | `build_arm/bin/sdr_client` |
| x86_64 binaries | `build/bin/sdr_{client,server}` |
| Test binaries | `build/bin/unit_tests`, `integration_tests` |
| Drone config | `/etc/sdr-telemetry/client.json` (remote) |
| Gateway config | `/etc/sdr-telemetry/server.json` (remote) |
| Gateway log | `~/sdr-server.log` (on gateway host) |
| Drone logs | `/tmp/sdr-client.log` (remote) |
| Backend log | `/tmp/backend.log` (local) |

---

## Change Log

- **2026-05-11** — Initial comprehensive guide (833 → 1157 lines after verification)
- **2026-05-11** — Verified end-to-end with 8-drone fleet deployment to `10.101.129.150–157`, gateway `10.101.129.2`
- **Known gaps:** Command & control (`sdr_cli.py cmd`) untested with real hardware (mock client doesn't implement); requires live drone for validation

---

**Maintainer note:** This guide reflects the **verified** workflow as of May 2026. The `deploy_all.sh` → `build_arm/bin/` dependency is non-optional; do not skip ARM build.
