# SDR Telemetry Debug Report - 2026-03-01

## Summary
Clients successfully registered with server but failed to send telemetry data. Three bugs were identified and fixed. All 4 drones now sending telemetry successfully.

---

## Issues and Fixes Applied

### 1. Client Telemetry Never Sent — Source File Corruption (FIXED)
**Problem:** `src/client/main.cpp` had corruption with `#MW|`, `#HM|`, `#WH|` prefixes on the telemetry send lines, preventing compilation. The deployed binary was from an older build that never had `client.send(msg.serialize())` in the telemetry section.

**Root Cause:** The original code collected batman telemetry data but never actually called `client.send()`. When someone tried to add the send call and logging, the lines were corrupted with hash prefixes (`#MW|`, `#HM|`, `#WH|`), making the file uncompilable.

**Fix Applied:**
- Removed `#MW|`, `#HM|`, `#WH|` corruption prefixes
- Restored `client.send(msg.serialize())` call
- Added telemetry logging: `[Client] Sent TELEMETRY (payload bytes: ...)`
- Added `drone_id` to telemetry payload for subscriber identification
- Removed duplicate `lastTelemetry = now;`

**Status:** ✅ Fixed and verified

---

### 2. Batman Collector Crash — batctl JSON Format Mismatch (FIXED)
**Problem:** Client crashed immediately after registration with:
```
Error: [json.exception.type_error.302] type must be number, but is object
```

**Root Cause:** `batman_collector.cpp` assumed `tt_flags` was a `uint32_t`, but the actual `batctl tgj`/`tlj` output returns `tt_flags` as a JSON object:
```json
{"tt_flags": {"del": false, "roam": false, "wifi": false, ..., "raw": 256}}
```
Similarly, `tt_vid` is `-1` (signed) but was parsed as `uint16_t`.

**Fix Applied:**
- `tt_flags`: Check if value is object, extract `raw` sub-field; fallback to direct integer parse
- `tt_vid`: Parse as `int` then cast to `uint16_t` to handle signed values

**Status:** ✅ Fixed and verified

---

### 3. Deploy Script Config Overwrite Bug (FIXED)
**Problem:** `deploy_all.sh` had duplicate config deployment code. The last block overwrote each drone's unique per-drone config with the generic `configs/client.json` (drone_id: "drone-01").

**Fix Applied:** Removed duplicate config deployment blocks (lines 210-218)

**Status:** ✅ Fixed

---

### 4. Message Deserialization Error Handling (PREVIOUSLY FIXED)
**Problem:** `Message::deserialize()` didn't handle malformed messages gracefully.

**Fix Applied:**
- Added try-catch block in `Message::deserialize()`
- Added validation to check if `type` field is an integer before extraction
- Returns `std::nullopt` on any parse error instead of crashing

**Status:** ✅ Fixed (dev branch, commit d38623ac)

---

### 5. Cross-Compilation GLIBC Compatibility (PREVIOUSLY FIXED)
**Problem:** Binary built on drone-15 (glibc 2.41) failed on other drones.

**Solution:** Build on drone-10 which has older glibc (2.36)

**Status:** ✅ ARM64 binary works on all drones

---

### 6. Client Configuration Fixes (PREVIOUSLY FIXED)
- Fixed `server_ip`: was `127.0.0.1`, now `10.194.87.136`
- Fixed `mesh_interface`: was `mesh0`, now `bat0`
- Each drone has unique `drone_id` and KCP conv derived from MAC address

---

## Current Status (2026-03-01)

### Server (10.194.87.136)
- ✅ Running: `./build/bin/sdr_server --config configs/server.json`
- ✅ Listening on UDP port 12345
- ✅ ZMQ PUB bound to tcp://0.0.0.0:5556
- ✅ Receiving and forwarding TELEMETRY from all 4 drones

### Clients (All 4 drones)
| Drone | SSH IP | Batman IP | Status | Telemetry |
|-------|--------|-----------|--------|-----------|
| drone-10 | 10.101.129.10 | 10.0.0.10 | Registered ✅ | Sending ~5.5KB/s ✅ |
| drone-11 | 10.101.129.11 | 10.0.0.11 | Registered ✅ | Sending ~5.5KB/s ✅ |
| drone-05 | 10.101.129.5 | 10.0.0.5 | Registered ✅ | Sending ~5.5KB/s ✅ |
| drone-15 | 10.101.129.15 | 10.0.0.15 | Registered ✅ | Sending ~5.5KB/s ✅ |

### Server Log (verified)
```
[Gateway] TELEMETRY from drone-10 (10.0.0.10), conv=0x5dbd97a3, payload=5522B
[Gateway] TELEMETRY from drone-11 (10.0.0.11), conv=0x41894400, payload=5523B
[Gateway] TELEMETRY from drone-05 (10.0.0.5), conv=0x9fe2ebc9, payload=5522B
[Gateway] TELEMETRY from drone-15 (10.0.0.15), conv=0xe63d07af, payload=5522B
```

---

## Files Modified
- `sdr-telemetry/src/client/main.cpp` — Corruption fix + telemetry send + drone_id in payload
- `sdr-telemetry/src/batman/batman_collector.cpp` — tt_flags object handling + tt_vid signed cast
- `sdr-telemetry/src/server/main.cpp` — Added TELEMETRY reception logging
- `sdr-telemetry/scripts/deploy_all.sh` — Removed duplicate config overwrite bug

---

## Commands Reference

### Rebuild on drone-10
```bash
# On local machine:
rsync -az --exclude='build/' --exclude='.git/' /home/k200/workspace/yarn/sdr-telemetry/ k200@10.101.129.10:/home/k200/workspace/yarn/sdr-telemetry/

# On drone-10 (10.101.129.10):
cd /home/k200/workspace/yarn/sdr-telemetry
rm -rf build && mkdir -p build && cd build
cmake -DCMAKE_BUILD_TYPE=Release -DBUILD_TESTING=OFF ..
make -j$(nproc)
```

### Deploy to all drones
```bash
# Pull ARM64 binary from drone-10 to local:
scp k200@10.101.129.10:/home/k200/workspace/yarn/sdr-telemetry/build/bin/sdr_client /tmp/sdr_client

# Push to each drone from local:
scp /tmp/sdr_client k200@10.101.129.x:/home/k200/sdr_client
ssh k200@10.101.129.x "sudo mv /home/k200/sdr_client /usr/local/bin/sdr_client && sudo chmod +x /usr/local/bin/sdr_client"
```

### Start/Restart Clients
```bash
ssh k200@10.101.129.x "sudo pkill -x sdr_client; sudo rm -f /tmp/sdr_client.log; sudo bash -c '/usr/local/bin/sdr_client --config /etc/sdr-telemetry/client.json > /tmp/sdr_client.log 2>&1 &'"
```

### Check Logs
```bash
# Client log:
ssh k200@10.101.129.x "sudo cat /tmp/sdr_client.log | tail -30"

# Server log:
tail -30 /tmp/sdr_server.log
```
