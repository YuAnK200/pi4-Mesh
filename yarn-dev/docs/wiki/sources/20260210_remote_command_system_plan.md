---
title: "Remote Command System"
type: source
tags: [design, command, zmq, kcp, implementation]
sources: [raw/design/20260210_remote_command_system_plan.md, raw/design/20260210_remote_command_system_plan_v2.md]
updated: 2026-04-14
---

# Remote Command System — Summary

**Date:** 2026-02-10

## Summary

Extends telemetry system with remote shell execution capability. CLI/Backend → ZMQ PUSH → Gateway → KCP → Drone → execute → response back.

## Architecture

- **ZMQ**: PULL (receive commands) + PUB (broadcast results + telemetry)
- **Topics**: `telemetry`, `cmd_response`
- **Message envelope**: `{type, id, target, source, payload}`
- **Message types**: TELEMETRY(1), CMD_REQUEST(2), CMD_RESPONSE(3), REGISTER(10), REGISTER_ACK(11)

## Key Design (V2)

| Decision | Choice |
|----------|--------|
| Multi-drone KCP | `KCPServer` class, demux by `conv` from KCP header |
| conv generation | `crc32(MAC_address)` of mesh interface |
| JSON library | nlohmann/json v3.11.3 |
| Event loop | `zmq_poll` with `ikcp_check()` timeout (no sleep) |
| Command executor | fork/exec/pipe with timeout, process group kill |

## Components

- `KCPServer` — multi-session KCP, single UDP socket
- `CommandExecutor` — fork/exec with timeout, 64KB output cap
- `Message` — typed envelope serialization
- Python CLI — `scripts/sdr_cli.py`

## Links

→ [[telemetry_server]], [[kcp]]
