---
title: "SDS — Software Design Specification"
type: source
tags: [spec, design, sds]
sources: [raw/specs/SDS.md]
updated: 2026-04-14
---

# SDS — Software Design Specification

**Date:** 2026-01-29 | **Version:** 0.1 (Draft)

## Summary

Translates SRS requirements into concrete software structures. Covers kernel [[mesh_mac]] driver and user space Management App (`mesh_svc`).

## Key Designs

### Management App (`mesh_svc`)
- **TopologyMonitor** — periodic `batctl o` fetch
- **HealthCheck** — RSSI/Throughput via Netlink
- **ConfigManager** — persists to `/etc/mesh/config.json`
- **AlarmDispatcher** — pushes events to BMS

### mesh_mac Driver
- Netlink server (`FY115_MESH_CTRL`)
- LAA Mapper (hashtable)
- Tx: `ndo_start_xmit` → Vendor Header encapsulation
- Rx: `rx_handler` → Vendor Header decapsulation

### Netlink Commands
| ID | Command | Direction |
|----|---------|-----------|
| 1 | SET_CONFIG | User→Kernel |
| 2 | GET_CONFIG | User↔Kernel |
| 3 | GET_STATS | User↔Kernel |
| 4 | EVENT | Kernel→User |

### Security Flow
End-to-end encryption via [[macsec]]: cleartext outer header for routing, encrypted payload.

## Requirements Traceability

25 FR items mapped to specific SDS components (full table in raw spec).

## Links

→ [[mesh_mac]], [[batman_adv]], [[telemetry_server]], [[split_mac]]
