---
title: role_management
type: concept
tags: [leader, follower, batman-adv, gateway-mode]
sources: [raw/design/20260320_role_management_implementation_plan.md, raw/specs/SRS.md]
updated: 2026-04-14
---

# Role Management — Leader/Follower

Mesh node role assignment via `batctl gw_mode`.

## Roles

| Role | batman-adv Mode | Description |
|------|----------------|-------------|
| **Leader** | `gw_mode server` | Gateway node, provides internet/central access |
| **Follower** | `gw_mode client` | Wingman node, routes through Leader |

## Implementation Gaps (as of 2026-03-20)

| Layer | Status |
|-------|--------|
| Frontend UI (Angular) | ✅ Done |
| Frontend Service (`command.service.ts`) | ✅ Done |
| Backend WS (`ws_server.py`) | ❌ Only handles `cmd`, not `set_role` |
| Backend Digital Twin | ❌ No `role` field in DroneState |
| Gateway (sdr_server) | ✅ OK (pure passthrough) |
| Client (sdr_client) | ❌ CMD_REQUEST only does shell exec |
| Config persistence | ❌ No `role` field |
| Telemetry report | ❌ No `role` in payload |

## SRS Requirements

- FR-ROLE-01: Leader role (gateway mode server)
- FR-ROLE-02: Follower role (gateway mode client)
- FR-ROLE-03: Persistent across reboots

## Related

→ [[batman_adv]], [[telemetry_server]]
