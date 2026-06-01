---
title: "API Reference"
type: source
tags: [spec, api, interfaces]
sources: [raw/specs/API_REFERENCE.md]
updated: 2026-04-14
---

# API Reference — Summary

**Date:** 2026-03-20 | **Version:** 1.1

## Summary

Defines all 5 interfaces in the [[telemetry_server]] system.

## Interfaces

| # | Interface | Protocol | Port |
|---|-----------|----------|------|
| ① | Frontend → Backend | WebSocket `/ws/cmd` | 8765 |
| ② | Backend → Frontend | WebSocket `/ws/state` | 8765 |
| ③ | Backend → Gateway | ZMQ PUSH | 5555 |
| ④ | Gateway → Backend | ZMQ PUB | 5556 |
| ⑤ | Gateway ↔ Client | [[kcp]] (UDP) | 12345 |

## Key Points

- **① `/ws/cmd`** — actions: `cmd` (shell exec), `set_role` (⚠️ not yet implemented)
- **② `/ws/state`** — 100ms broadcast of `FleetState` with per-drone `DroneState`
- **③④ ZMQ** — Gateway does pure IP→KCP routing, no payload inspection
- **⑤ KCP** — JSON envelope with 5 message types (TELEMETRY, CMD_REQUEST/RESPONSE, REGISTER/ACK)

## DroneState Fields

`originators`, `neighbors`, `net_stats`, `wifi_stats`, `role` (⚠️ pending), `online`, `last_seen`

## Links

→ [[telemetry_server]], [[kcp]]
