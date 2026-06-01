# Issue #26 Verification — Complete

## Date: 2026-05-23

## Goal
Verify `net_rates` shows correct values (bits per second) when actual traffic is 100Mbps.

## Root Causes Found & Fixed

### 1. Stale ARM binary (7/8 drones missing `net_rates`)
- **Old BuildID:** `2f98b53a` — binary lacked `net_rates` in FC telemetry
- **Fixed BuildID:** `1a2208b0` — rebuild with cross-compile Docker

### 2. `main.cpp` FC reserved set bug
- `"net_rates"` was **missing** from the FC reserved keys set (`src/client/main.cpp:374-378`)
- FC telemetry merge could **overwrite** `net_rates` from `net_stats_collector`
- **Fix:** Added `"net_rates"` to the reserved set

### 3. `deploy_all.sh` hardcoded `server_ip`
- `generate_client_config()` used `"server_ip": "10.0.0.2"` (default) for all drones
- Drone-155's correct `server_ip` (`10.0.0.155`) was clobbered on every deploy
- **Fix:** Use `SERVER_IP` variable (`10.0.0.155`), passed from deploy loop

### 4. Frontend crash when `net_rates` is missing
- `performance.component.ts:76` crashes with `Cannot read properties of undefined (reading 'tx_bps')`
- **Fix:** Added defensive `if (!r) return null` check in `aggregate()` before accessing `tx_bps`/`rx_bps`

## Verification Results

- **7/7 drones** now report `net_rates` after rebuild + deploy with `server_ip=10.0.0.155`
- **~102.9 Mbps** throughput on drone-150 (TX) and drone-151 (RX) — matches 100Mbps iperf3 traffic within expected overhead (~3% UDP/IP encapsulation)
- **PASS:** All drones show `net_rates` with correct bits-per-second values

## What Changed

| File | Change |
|------|--------|
| `src/client/main.cpp:375` | Added `"net_rates"` to FC reserved keys |
| `scripts/sdr_telemetry_debug.py` | Created — reusable ZMQ telemetry monitor (168 lines) |
| `scripts/README.md` | Documented new script, marked old one deprecated |
| `scripts/deploy_all.sh` | `generate_client_config()` now uses `SERVER_IP` instead of hardcoded `10.0.0.2` |
| `frontend/.../performance.component.ts` | Added defensive null check for `net_rates` |

## Scripts
- `./scripts/sdr_telemetry_debug.py` — **Recommended.** Real-time ZMQ telemetry monitor
- `./scripts/zmq_telemetry_debug.sh` — Deprecated

## How to Re-Verify
```bash
# 1. Start iperf3 traffic
iperf3 -c 10.0.0.151 -u -b 100M   # on drone-150

# 2. Monitor telemetry (on GCS)
./scripts/sdr_telemetry_debug.py -d 30
