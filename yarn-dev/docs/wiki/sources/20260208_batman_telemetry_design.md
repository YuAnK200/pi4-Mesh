---
title: "Batman Telemetry Design"
type: source
tags: [design, batman, collector, cpp]
sources: [raw/design/20260208_batman_telemetry_design.md]
updated: 2026-04-14
---

# Batman Telemetry Design — Summary

**Date:** 2026-02-08

## Summary

Design for BatmanCollector C++ module. Collects 4 data types from [[batman_adv]] via `batctl` JSON output.

## Data Structures

| Struct | Source Command | Fields |
|--------|--------------|--------|
| Originator | `batctl meshif bat0 originators_json` | orig_address, neigh_address, tq, throughput, best |
| Neighbor | `batctl meshif bat0 neighbors_json` | neigh_address, throughput, last_seen |
| TransGlobal | `batctl meshif bat0 transtable_global_json` | tt_address, orig_address, tt_vid, tt_crc32 |
| TransLocal | `batctl meshif bat0 transtable_local_json` | tt_address, tt_vid, tt_crc32 |

## Implementation

- `src/batman/batman_collector.hpp/cpp`
- `toJson()` serializes to JSON for [[kcp]] transmission
- Selective collection: can disable trans_global/trans_local for bandwidth savings
- Recommended collection interval: 1-5 seconds

## Links

→ [[batman_adv]], [[telemetry_server]]
