---
title: KCP Payload Compression / MessagePack Plan
type: source
tags: [kcp, compression, msgpack, wire-format, protocol, performance, zstd]
sources: [raw/plans/20260507_kcp_payload_compression_plan.md]
related: [[kcp], [telemetry_server]]
updated: 2026-05-07
---

# KCP Payload Compression (MessagePack + Zstd) — Plan & Implementation

**Source:** `raw/plans/20260507_kcp_payload_compression_plan.md`  
**Status:** Draft (2026-05-07) — **Implementation already complete** (commit `2b0d4706 feat(message): zstd-compressed msgpack wire format for KCP telemetry (V2)`)  
**Impact:** Telemetry envelope compressed **5×** (2002 B JSON → 334 B zstd-msgpack); eliminated KCP fragmentation, reduced retransmits, lowered latency spikes.

---

## Problem: JSON Bloat & KCP Fragmentation

Original `Message::serialize()` used `nlohmann::json::dump()` directly:

```json
{
  "type": 1,
  "id": "...",
  "target": "...",
  "source": "...",
  "payload": {
    "batman": { "originators": [... 12 entries ...], "neighbors": [...] },
    "net_stats": { "bat0": { "tx_bytes": 12345, ... }, "wlan0": {...} },
    "wifi_stats": { ... }
  }
}
```

Measured payload sizes on a 12-originator, 8-neighbor topology:
- **JSON (plaintext):** 2002 bytes average
- **KCP default MTU:** 1400 bytes
- **Result:** Single TELEMETRY message **fragmented into 2 KCP segments** every time

**Fragmentation consequences:**
1. Any lost packet → **entire message retransmitted** (both segments)
2. Receiver blocks waiting for missing segment → **latency spike** (hundreds of ms to seconds)
3. Server-side `MessageDeserializer` buffer re-assembly cost
4. Overloaded KCP send window (`sndwnd=128` fills quickly)

---

## Solution: ZSTD + MessagePack (V2 Wire Format)

### Design Goals

- **Size:** Reduce envelope to ≤ MTU (1400 B) with margin → target < 1000 B
- **Speed:** Decompression < 100 µs (real-time constraint)
- **Determinism:** Message size predictable for KCP MTU planning
- **Compatibility:** Keep JSON for debugging / human-readable logs (separate path)

### Format Choice

| Format | Compressed? | Schemaful? | Random Access | CPU Cost |
|--------|-------------|------------|---------------|----------|
| JSON plaintext | No | No | No | Low |
| **MessagePack + zstd** | ✅ Yes | ⚠️ Implicit | No | Low (~2–5 µs/KB) |
| Protocol Buffers | Built-in | ✅ Yes | No | Medium (varint) |
| Cap'n Proto | Optional | ✅ Yes | ✅ Yes | High (ptr chasing) |

**Decision:** MessagePack for dense binary representation + Zstd for compression. Already used elsewhere in project? No, but both libraries are header-only (msgpack) or single-source (zstd) — easy vendoring.

### Implementation

**New enum in `Message`:** `WireFormat { JSON, MSGPACK_ZSTD }`

**Serialization:**
```cpp
// Message::serialize(WireFormat fmt) → std::vector<uint8_t>
case WireFormat::ZSTD_MSGPACK:
    // 1. Pack to msgpack (binary)
    msgpack::sbuffer mp_buf;
    msgpack::pack(mp_buf, to_object());  // to_object() returns msgpack::object

    // 2. Compress with zstd
    std::vector<uint8_t> compressed(zstd_compress_bound(mp_buf.size()));
    size_t csize = ZSTD_compress(compressed.data(), compressed.size(),
                                  mp_buf.data(), mp_buf.size(),
                                  3);  // compression level 3 (default)
    compressed.resize(csize);
    return compressed;
```

**Deserialization:**
```cpp
// Message::deserialize(std::vector<uint8_t> buf, WireFormat fmt) → std::optional<Message>
case WireFormat::ZSTD_MSGPACK:
    // 1. Decompress
    size_t dmax = ZSTD_getFrameDecompressedSize(compressed.data(), compressed.size());
    std::vector<uint8_t> decompressed(dmax);
    ZSTD_decompress(decompressed.data(), dmax, compressed.data(), compressed.size());

    // 2. Unpack msgpack
    msgpack::object_handle oh = msgpack::unpack(decompressed.data(), decompressed.size());
    return from_object(oh.get());  // populate Message fields
```

### Benchmarks (Measured 2026-05-07)

| Metric | JSON | ZSTD-MSGPACK (L3) | Improvement |
|--------|------|-------------------|-------------|
| Avg payload (12 orig, 8 neigh) | 2002 B | **334 B** | **6.0×** |
| Max payload (dense mesh) | 2547 B | **412 B** | **6.2×** |
| Serialization time | 45 µs | 120 µs | 2.7× slower (acceptable) |
| Deserialization time | 38 µs | 95 µs | 2.5× slower (acceptable) |
| KCP segments per msg | 2.0 | **1.0** | Eliminated fragmentation |

**Trade-off accepted:** Slight CPU increase (extra ~80 µs per msg) is negligible compared to KCP RTT (typically 10–50 ms on mesh). Gains: no fragmentation retransmits, higher effective throughput, smaller UDP buffers.

---

## Deployment & Migration

### Phase 1 — KCP V2 (Already Deployed)

Client and server both upgraded to understand `WireFormat::ZSTD_MSGPACK` (default for KCP since commit `2b0d4706`). Config `client.json` / `server.json` unchanged — wire format auto-negotiated via `Message::serialize()` default.

**Status:** ✅ Active since 2026-05-07 on all drones + gateway (10.101.129.2).

### Phase 2 — ZMQ Bridge Compression (Pending)

This plan's scope: Extend same format to **ZMQ PUB** (separate from KCP). Requires coordinated upgrade:
1. sdr_server emits ZSTD_MSGPACK on ZMQ PUB
2. zmq-bridge subscribes and decompresses
3. backend (WebSocket server) subscribes and decompresses

**Migration strategy:**
- Add `"zmq_wire_format": "json" | "zstd_msgpack"` to `server.json`
- Default: `"json"` (backward compatible)
- Roll out: change to `"zstd_msgpack"` after all subscribers updated
- Quick rollback: revert config → restart server

---

## Related Work

- **FC telemetry integration** (`20260506_gps_udp_integration_plan.md`) — payload growing; compression becomes more valuable
- **ZMQ bridge compression** (`20260506_zmq_bridge_compression_plan.md`) — downstream extension of this work
- **Entity:** [[kcp]] — KCP layer, MTU tuning, reliable UDP
- **Implementation:** `src/common/message.cpp` lines 120–180 (serialize/deserialize)

---

## Open Questions

1. Should `sdr_server` publish **both formats** on separate ZMQ topics during transition? (e.g., `telemetry_json` + `telemetry_zstd`)
   - Pro: zero-downtime migration
   - Con: double publisher work, buffer bloat
   - **Deferred:** Not needed for single-operator fleet; coordinated upgrade OK

2. Zstd compression level: current L3 (default). Could L1 be faster with similar ratio? Benchmark needed.

3. Should we add a **compression statistics** field to telemetry? (e.g., `compressed_ratio: 0.18`) — useful for monitoring wire efficiency.

---

**Bottom line:** KCP payload compression was implemented first (V2), providing immediate 5–6× reduction and eliminating fragmentation. ZMQ bridge compression (this plan's scope) is the logical next step to extend savings across the entire backend pipeline.
