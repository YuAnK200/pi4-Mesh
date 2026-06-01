---
title: "KCP Client Bug - No Re-registration on Server Restart"
type: source
tags: [bug, kcp, telemetry, client, registration]
sources: [raw/reports/20260430_kcp_bug_fix.md]
updated: 2026-04-30
---

# KCP Client Bug — No Re-registration on Server Restart — Summary

When KCP server restarts, client remains in `READY` state and never re-registers. Missing server liveness detection.

## Problem

1. Client connects → sends `REGISTER` → receives `REGISTER_ACK` → state = `READY`
2. Client sends `TELEMETRY` every 1s
3. Server restarts (dies)
4. **Client keeps sending telemetry, unaware server is down**
5. State remains `READY` — no re-registration attempt

## Root Cause

Client (`src/client/main.cpp`) lacks server health tracking:

```cpp
case MessageType::REGISTER_ACK:
    reg_state = RegState::READY;  // No liveness check after this
```

Once `READY`, no mechanism detects server failures.

## Fix Required

- Add heartbeat/pong timeout detection
- On send failure or timeout → revert to `UNREGISTERED`
- Trigger re-registration automatically

## Related

- [[kcp]] — Reliable UDP transport details
- [[telemetry_server]] — Monitoring & control system
