---
title: "KCP Server-Restart Desync — Root Cause & Fix"
type: source
tags: [kcp, bug, desync, server-restart, root-cause]
sources: [raw/reports/20260430_kcp_desync_root_cause.md]
updated: 2026-04-30
---

# KCP Server-Restart Desync — Root Cause & Fix — Summary

When `sdr_server` restarts but `sdr_client` keeps running, client's UDP port stays same and its KCP `snd_nxt` keeps advancing. New server starts fresh KCP session (`rcv_nxt = 0`). Client segments arrive with seq numbers far ahead of `rcv_nxt` → sit in out-of-order buffer forever → **`ikcp_recv()` never returns app data**.

## TL;DR

- Client KCP state continues advancing while server dead.
- On restart, server creates new KCP session (`rcv_nxt = 0`).
- Client packets have large sequence numbers → `peeksize = -1`, stuck in ooo buffer.
- Result: `TELEMETRY` never arrives at gateway despite UDP packets arriving.

## Reproduction

1. Start server, client connects, traffic flows.
2. Kill server (crash / `pkill`).
3. Restart server, keep client running.
4. Server logs: `New session: conv=0xc50f0c52 from 10.0.0.151:40895`, UDP flood every 2s, no `TELEMETRY`.

## Diagnostic Findings

```
New session conv=0xc50f0c52 from 10.0.0.151:40895
UDP rx 145 B ikcp_input=0 peeksize=-1 rcv_nxt=0 snd_nxt=0
... (47s, rcv_nxt stays 0, peeksize stays -1) ...
```

Packets accepted by `ikcp_input` (return 0) but `peeksize=-1` → cannot decode because seq too far ahead of `rcv_nxt`.

## Fix Implemented

**Server-side (KCPServer):** detect if a "new" client `conv` actually is a stale session that survived a server restart. Track `(addr, conv)` pairs. If same `(addr, conv)` reconnects within a short window, **reset KCP state** (`rcv_nxt` adjustment) instead of creating a completely fresh session.

Alternative fix: client detects server restart (missing ACKs / heartbeat timeout) and resets its own KCP session (`ikcp_release` → new conv) before resending data.

## Related

- [[kcp]] — Reliable UDP transport implementation
- [[telemetry_server]] — Monitoring & control backend
