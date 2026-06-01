---
title: FC Telemetry (GPS/Battery) UDP Integration Plan
type: source
tags: [fc-telemetry, gps, battery, udp, json, integration, flight-controller]
sources: [raw/plans/20260506_gps_udp_integration_plan.md]
related: [[telemetry_server], [kcp]]
updated: 2026-05-06
---

# FC Telemetry UDP Integration (GPS + Battery) — Plan & Implementation

**Source:** `raw/plans/20260506_gps_udp_integration_plan.md`  
**Status:** ✅ **Implemented (2026-05-11)** — see `docs/log.md`  
**Scope:** sdr_client receives Flight Controller telemetry (GPS + Battery) via UDP JSON, merges into existing TELEMETRY wire format (zstd-msgpack over KCP). First phase of multi-source FC integration (V2 planned for MAVLink UART + direct parsing).

---

## Background

Prior to this plan, `sdr_client` TELEMETRY payload contained only:
- `batman`: originators + neighbors
- `net_stats`: interface counters
- `wifi_stats`: RSSI per neighbor

**Missing:** Drone position (lat/lon/alt/heading) and battery state — essential for BMS dashboard and swarm geolocation.

### Data Source

External bridge (MAVROS / custom Python / mavlink-router) converts MAVLink messages to JSON and UDP-sends to sdr_client's `127.0.0.1:20000`.

Example packet:
```json
{
  "gps": {
    "latitude": 24.77653,
    "longitude": 120.89342,
    "altitude": 125.4,
    "heading": 87.2,
    "fix_type": 3,
    "satellites": 12
  },
  "battery": {
    "voltage": 16.8,
    "current": 12.5,
    "remaining_pct": 85
  }
}
```

---

## Wire Format Integration

**Constraint:** Existing `WireFormat::ZSTD_MSGPACK` V2 (commit `2b0d4706`) already compressed the 12-orig + 8-neighbor + net_stats payload from 2002 B → 334 B (5×). Adding FC data (~150–300 B JSON) increases envelope by <50 B post-compression — **free**, no KCP MTU or recv buffer changes needed.

**Design rule:** FC fields are **siblings** of `batman` / `net_stats` / `wifi_stats` in the TELEMETRY protobuf, NOT nested under reserved top-level keys (`drone_id`, `role`, etc.). This prevents bridge spoofing and keeps schema flat.

### Safety Checks

- TTL = 7 seconds: FC data older than 7s is dropped (stale)
- Malformed JSON → log error, keep last-good (no crash)
- Top-level array (non-object) → reject (prevents array-injection attacks)
- Port conflict (20000 already bound) → log warning, continue sans FC

---

## Implementation (2026-05-11)

### New Class: `FcTelemetryCollector`

- **Location:** `src/fc/fc_telemetry_collector.cpp/hpp`
- **Role:** UDP socket bind `0.0.0.0:20000`, JSON parse → protobuf `TelemetryMsg.fc` field
- **Threading:** Runs in its own thread, pushes latest snapshot to atomic shared pointer
- **Lifecycle:** Started by `TelemetryCollector::startFcListener()`, stopped automatically on `TelemetryCollector` dtor

### Tests Added (59 → 59 total still)

7 new unit tests in `tests/unit/fc_telemetry_collector_test.cpp`:
- `ReceivesValidGpsBatteryJson` — parses sample JSON, fields accessible
- `MalformedJsonDoesNotOverwriteLastGood` — bad packet rejected, previous snapshot retained
- `RejectsTopLevelArray` — array payload rejected
- `IsFreshExpires` — 7s TTL works
- `StopJoinsQuickly` — restartability
- `StartFailsOnPortInUse` — bind conflict handled

All tests pass; e2e verified against `sdr_server` ZMQ PUB:
- GPS + battery appear in payload
- 7 seconds after sender stops → no `gps`/`battery` in next 7 telemetries
- Port 20000 squatted → client logs `bind ... Address already in use` and continues running telemetry sans FC

---

## Configuration

`configs/client.json`:
```json
{
  "fc_telemetry": {
    "bind_ip": "0.0.0.0",
    "port": 20000,
    "protocol": "json"
  }
}
```

No new command-line flags; fully config-file driven.

---

## Next Phase (V2)

**Planned:** Multi-source FC parsing:
- MAVLink UART direct (serial from Pixhawk)
- MAVLink UDP stream (no JSON bridge)
- Support for additional fields: `attitude` (roll/pitch/yaw), `mode`, `armed`, `servo_output_raw`

This will deprecate the JSON bridge requirement for direct serial connections while keeping the JSON receiver for compatibility.

---

## Files Changed

| File | Change |
|------|--------|
| `src/fc/fc_telemetry_collector.cpp` | New (235 lines) |
| `src/fc/fc_telemetry_collector.hpp` | New |
| `src/client/telemetry_collector.cpp` | Added `startFcListener()` call |
| `CMakeLists.txt` | Added `src/fc/` to client build |
| `tests/unit/fc_telemetry_collector_test.cpp` | New (7 tests) |
| `configs/client.json` | Added `fc_telemetry` section |
| `scripts/fake_fc_sender.py` | New test utility (UDP JSON injector) |

---

## Related

- **Entity:** [[telemetry_server]] — Gateway receives FC from client via KCP
- **Entity:** [[kcp]] — WireFormat V2 (zstd-msgpack) carries FC data
- **Test utility:** `scripts/fake_fc_sender.py` — simulate FC without hardware
- **Implementation plan:** `20260506_gps_udp_integration_plan.md` (this doc)
- **Follow-up:** V2 multi-source plan (not yet written)

---

**Verification (2026-05-11):**
```
[Client] FC telemetry listener started on 0.0.0.0:20000
[Client] Received FC: GPS(24.77653, 120.89342, h=87.2°, 12 sats) Bat: 16.8V 12.5A 85%
[Server] TELEMETRY from drone-X payload=555B (includes fc)
```
✅ FC data end-to-end from UDP injector to backend.
