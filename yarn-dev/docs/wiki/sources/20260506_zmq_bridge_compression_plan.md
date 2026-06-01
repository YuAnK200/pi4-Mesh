---
title: ZMQ Bridge Compression Plan (sdr_server → zmq-bridge/backend)
type: source
tags: [zmq, compression, zstd, msgpack, wire-format, backend, bridge]
sources: [raw/plans/20260506_zmq_bridge_compression_plan.md]
related: [[telemetry_server], [kcp]]
updated: 2026-05-06
---

# ZMQ Bridge Compression Plan

**Source:** `raw/plans/20260506_zmq_bridge_compression_plan.md`  
**Status:** Draft (2026-05-06)  
**Goal:** Change sdr_server ZMQ PUB payload from plain JSON to **ZSTD-MSGPACK** to reduce bandwidth across machine boundaries (gateway → backend/bridge/QuestDB).

---

## Current Architecture (Inefficient)

```
sdr_client ─ KCP (zstd-msgpack) ──▶ sdr_server ── ZMQ PUB (JSON plaintext) ─▶ zmq-bridge ──▶ QuestDB
                                                                                   │
                                                                                   ▼
                                                                              backend (WS)
```

**Waste:** KCP segment is compressed (330–560 B typical), but server re-serializes to **uncompressed JSON** (2–3 KB) for ZMQ. For cross-host deployments (gateway separate from backend/DB), this wastes LAN bandwidth.

### Quantified Impact

Example telemetry from 8-drone fleet:
- KCP UDP packet: **~560 B** (zstd-msgpack, includes all 8 drones batman topology)
- After server ZMQ JSON serialization: **~2200 B** (4× expansion)
- At 1 Hz per drone × 8 = 8 msgs/sec → **~17.6 KB/s** on ZMQ PUB
- Over 10-minute test: ~1 GB JSON transmitted unnecessarily

For video-heavy deployments (V2 with FC telemetry), payloads will grow to 2–3 KB → ZMQ JSON could reach **5–10 KB/msg**.

---

## Proposed Change

Modify `src/server/main.cpp` line 178–181:

```cpp
// CURRENT:
pub.send(zmq::buffer(msg->serialize(sdr::WireFormat::JSON)), zmq::send_flags::none);

// PROPOSED:
pub.send(zmq::buffer(msg->serialize(sdr::WireFormat::ZSTD_MSGPACK)), zmq::send_flags::none);
```

**Scope:** Single line change; KCP V2 wire format already implemented and tested (commit `2b0d4706`). Downstream consumers (`zmq-bridge`, `backend`) must deserialize ZSTD_MSGPACK instead of JSON.

---

## Downstream Impact Assessment

| Consumer | Change Required | Risk |
|----------|----------------|------|
| `zmq-bridge/bridge.py` | Replace `json.loads()` with `msgpack.unpackb(zstd.decompress())` | Low: bridge already depends on `msgpack` package (used for KCP?). |
| `backend/zmq_handler.py` | Same — if backend subscribes to ZMQ PUB directly (it does) | Low: backend already uses protobuf msgpack for KCP; add zstd |
| `Grafana` dashboards | None — they query QuestDB SQL, not ZMQ | None |
| `scripts/sdr_cli.py` | Unaffected — CLI uses KCP CMD channel, not ZMQ PUB | None |
| External tools (future) | Document new format | Low |

**Backward compatibility:** NOT guaranteed. This is a **breaking change**. All ZMQ subscribers must update simultaneously.

---

## Implementation Steps

1. **Update sdr_server** WireFormat selection (config-driven? or hardcoded)
   - Option A: Hardcode to ZSTD_MSGPACK (simplest, no config churn)
   - Option B: Add `"zmq_wire_format": "json" | "zstd_msgpack"` to `server.json` (future-proof)
   - **Recommendation:** Option B to allow gradual rollout

2. **Update zmq-bridge** (`deploy/zmq-bridge/bridge.py`):
   ```python
   import zstandard as zstd, msgpack
   # Currently: payload = json.loads(msg_string)
   # New: payload = msgpack.unpackb(zstd.decompress(raw_bytes))
   ```

3. **Update backend** (`deploy/backend/zmq_handler.py`):
   - Same deserialization change for ZMQ SUB socket

4. **Smoke test** (local single-machine):
   ```bash
   # Start server with --zmq-format zstd_msgpack (or config)
   ./build/bin/sdr_server --config configs/server_zstd.json &
   python3 deploy/backend/backend.py
   python3 deploy/zmq-bridge/bridge.py
   # Check QuestDB: data appears, no decode errors
   ```

5. **Roll out to fleet** (gateway first, then backend/bridge machines)

---

## Benefits

| Metric | Before (JSON) | After (zstd-msgpack) | Gain |
|--------|---------------|----------------------|------|
| Wire size per telemetry | ~2200 B | ~560 B | **4× reduction** |
| 10-min ZMQ traffic | ~1 GB | ~250 MB | **75% less** |
| Cross-rack bandwidth | Saved for other services | — | Cost reduction (cloud) |
| Latency | Negligible change | zstd decompress ~µs | Neutral |

---

## Risks & Mitigations

| Risk | Impact | Mitigation |
|------|--------|-----------|
| Subscriber deserialization errors | Data pipeline halt | Deploy all three components (server, bridge, backend) in lockstep; use config flag to roll back quickly |
| zstd dictionary not shared | Slight compression loss | Use preset compression level (default 3) — no dict needed |
| CPU overhead (decompression) | Minor | Modern CPUs handle zstd at >1 GB/s; negligible at <10 msgs/sec |
| Debugging human-readable logs | Harder | Add optional `--zmq-debug-json` flag to server to also emit JSON copy to a separate socket for debugging |

---

## Dependencies

- **sdr_server V2 wire format:** Already implemented (`2b0d4706`), need to expose to ZMQ
- **Python zstandard:** `pip install zstandard` (add to `deploy/requirements.txt`)
- **Python msgpack:** Already used? Bridge may already depend on it; if not: `pip install msgpack`

---

## Alternatives Considered

| Alternative | Why Not |
|-------------|---------|
| **Cap'n Proto** | Too heavy; requires schema compilation |
| **FlatBuffers** | No random-access needed; adds build complexity |
| **Keep JSON, add gzip** | Zstd compresses better + faster; gzip would require stream management |
| **No compression** | Wasteful for multi-GB daily telemetry |

**Winner:** Reuse existing ZSTD-MSGPACK from KCP V2 — zero new dependencies, proven in production (since 2026-05-06).

---

## Related

- **KCP V2 plan:** `20260507_kcp_payload_compression_plan.md` — WireFormat::ZSTD_MSGPACK design
- **FC telemetry integration:** `20260506_gps_udp_integration_plan.md` — payload growing; compression more valuable
- **Implementation:** `src/common/message.cpp` — `serialize(WireFormat)` method
- **Report:** Pending — `202605XX_zmq_bridge_compression_report.md` (after deployment)

---

**Decision needed:** Approve to implement (Draft → Approved). Scope: sdr_server config option + zmq-bridge + backend updates. Estimated effort: 2–3 hrs total across 3 components.
