---
title: "KCP Server Bug Fix - 2026-04-30"
type: source
tags: [bug, kcp, server, permission, telemetry, mock-client]
sources: [raw/reports/20260430_kcp_server_bug_fix.md]
updated: 2026-04-30
---

# KCP Server Bug Fix — 2026-04-30 — Summary

Two independent issues caused telemetry loss on KCP server:
1. **Log file permission** → server SIGABRT crash after ~2 min.
2. **KCP processing order** → `ikcp_recv()` returns -1 even though REGISTER succeeds.

## Issue 1: File Permission (Crash)

- `/tmp/sdr-server.log` was `644` (rw-r--r--).
- Server running as non-root unable to write after initial creation.
- `strace` showed `SIGABRT` ~2 minutes after start.
- **Fix:** `chmod 666 /tmp/sdr-server.log` or remove and let server recreate with correct perms.

## Issue 2: KCP Processing Order

- `mock_client` test: REGISTER → REGISTER_ACK works, but TELEMETRY never received.
- `ikcp_recv()` consistently returns -1.
- **Root cause:** `ikcp_update()` called incorrectly (once per poll loop, not once per fixed interval), and message boundaries / stream parsing were broken.

## Fixes Applied

1. Corrected `ikcp_update` timing to fixed 10ms interval.
2. Added missing `ikcp_flush` where needed.
3. Fixed stream parsing to handle multiple KCP messages in single UDP packet.
4. Corrected UDP socket handling (non-blocking recv + proper buffer drain).

## Verification

- `mock_client` now shows successful TELEMETRY delivery after fixes.
- Server logs show `[Gateway] TELEMETRY` from `mock_client`.

## Related

- [[kcp]] — Reliable UDP transport
- [[telemetry_server]] — Monitoring & control system
