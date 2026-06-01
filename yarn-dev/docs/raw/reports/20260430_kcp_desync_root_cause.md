# KCP Server-Restart Desync — Root Cause & Fix

**Date:** 2026-04-30
**Supersedes:** `20260430_kcp_server_bug_fix.md` (whose analysis was largely incorrect)

---

## TL;DR

When **`sdr_server` restarts but `sdr_client` keeps running**, the client's UDP source
port stays the same and its KCP `snd_nxt` keeps advancing. The new server starts a
fresh KCP session with `rcv_nxt = 0`. The client's segments arrive with sequence
numbers far ahead of `rcv_nxt`, so they sit in the out-of-order buffer forever and
**`ikcp_recv()` never returns any application data**.

The earlier analysis blamed `zmq::poll()`, missing `ikcp_update()`, missing
`ikcp_flush()`. None of those were real. Live testing with the unmodified code
showed all of those mechanisms work correctly when client + server are both fresh.

---

## Reproduction

1. Start server, drone-151 client connects, traffic flows.
2. Kill server (e.g., crash from log permission, or just `pkill`).
3. Restart server. Drone-151 keeps running, never restarts.
4. Result: server log shows `[KCPServer] New session: conv=0xc50f0c52 from
   10.0.0.151:40895` plus a flood of UDP arriving every 2 s, but no `[Gateway]
   TELEMETRY` is ever logged for drone-151.

## Diagnostic Trace

Added temporary `[DBG]` logging inside `KCPServer::inputFromUDP()` to print
`ikcp_input` return value, `peeksize`, `rcv_nxt`, `snd_nxt`. Observed:

```
16:22:43  New session conv=0xc50f0c52 from 10.0.0.151:40895
16:22:43  UDP rx 145 B ikcp_input=0  peeksize=-1  rcv_nxt=0   snd_nxt=0
… (every 2 s for 47 s, rcv_nxt stays 0, peeksize stays -1) …
16:23:30  Drone drone-151 registered  ← REGISTER finally delivered
16:23:30~16:24:04  REGISTER repeatedly re-delivered (client retransmitting)
16:24:04+ rcv_nxt=31 frozen, no further app messages delivered
```

Key facts:
- Same source port (40895) every packet → client process never restarted.
- `ikcp_input` always returns 0 (KCP accepts the packets without error).
- But `peeksize == -1` → no contiguous data ready for the application.
- `rcv_nxt` stays small while client keeps retransmitting.

## Root Cause

KCP is a stream protocol that requires contiguous, in-order segments to advance
`rcv_nxt`. The conv ID alone does **not** establish a session — there is no KCP
handshake.

When the server restarts:
- Server's KCP for `conv=0xc50f0c52` starts at `snd_nxt = rcv_nxt = 0`.
- Client's KCP still has `snd_nxt = N` (whatever the prior session advanced to).
- Client's outgoing segments carry `sn = N, N+1, …`. Server's KCP queues them
  into `rcv_buf` waiting for segments `0..N-1` that will never come.
- Client believes those earlier segments were already ACKed (by the dead server)
  and will not retransmit them.
- Result: permanent desync. Application data is never delivered.

The existing reconnect detection in
[`KCPServer::getOrCreateSession`](../sdr-telemetry/src/kcp/kcp_server.cpp) only
fires when the client's source IP/port changes. A long-running client retains
its ephemeral port, so the detection never triggers.

## Why doc 1's "fixes" don't matter

| doc 1 claim | reality |
|-------------|---------|
| Add `ikcp_update()` after `ikcp_input()` | `ikcp_input` already queues data into `rcv_queue`; `ikcp_update` is for sending/retransmitting. Doesn't affect the desync. |
| Add `ikcp_flush()` in `KCPWrapper::send()` | Main loop calls `updateKCP()` every iteration which flushes. No effect on desync. |
| Replace `zmq::poll()` with POSIX `poll()` | `zmq_poll()` does support standard fds via `socket=nullptr, fd=...`. Live test confirms UDP is received fine. |
| `/tmp/sdr-server.log` permission | This one was real — file owned by another user, writes failed, server SIGABRT. Solved by `rm` and recreate. |

## Fix

Two-sided fix is required because each side individually can recover from a stale
peer, but only the **client side** is the real safety net (server cannot tell a
desynced client from a slow one without a heuristic).

### Client side (`src/client/main.cpp`)
1. Track `last_server_msg_ts` — any inbound message from the server.
2. After successful REGISTER_ACK, if no inbound traffic for **`PEER_TIMEOUT_MS = 10000`**:
   - **Destroy and recreate the `KCPWrapper`** (not just reset state). The new socket
     gets a fresh ephemeral source port and the new KCP starts at `snd_nxt = 0`.
   - Re-poll on the new fd, reset `reg_state = UNREGISTERED`.
3. The new source port triggers the server's existing port-change reconnect
   detection in `getOrCreateSession`, which destroys & recreates the server-side
   KCP. Both sides are now synchronized at seq 0.

### Server side (`src/kcp/kcp_server.cpp`)
Add a per-session desync detector so the server self-heals even if the client
is dumb (e.g., a third-party tool that doesn't implement liveness checks):

1. Track `udp_pkts_since_last_app_msg` per session.
2. Increment in `inputFromUDP()` for every received UDP datagram of that conv.
3. Reset to 0 whenever `ikcp_recv()` returns data.
4. If counter exceeds **`DESYNC_THRESHOLD = 10`** packets, log a warning and
   force-recreate the KCP context for that conv (preserve `addr`, drop the
   `kcp` pointer, call `ikcp_create` again).
5. Client's next packet will then sync (because client believes it's mid-stream
   but server's KCP is fresh — same situation as a port change). In practice
   this still requires the client to also notice and reset — server-side reset
   alone cannot resync a client whose `snd_nxt` is high. So the server-side
   reset is mainly to prevent unbounded memory in `rcv_buf` and to log clearly
   that a desync is happening; the client liveness check is what actually
   restores the connection.

## Test plan

1. Start server, start client (sdr_client or mock_client). Verify TELEMETRY
   reaches server.
2. `pkill -9 sdr_server`, restart it.
3. Within `PEER_TIMEOUT_MS + a few seconds`, observe client log:
   `[Client] No server response for 10s — recreating KCP session…`
4. Server log should show a new session with a different source port and
   `Drone X registered` again, then TELEMETRY flowing normally.

## Files Touched

- `sdr-telemetry/src/client/main.cpp` — liveness detection + KCPWrapper recreation
- `sdr-telemetry/src/kcp/kcp_server.cpp` — desync detection + KCP reset helper
- `sdr-telemetry/src/kcp/kcp_server.hpp` — declarations for the new helper

---

## Follow-up bugs uncovered during fleet validation (2026-05-02)

After deploying the first cut and observing the 8-drone fleet, three more
distinct bugs surfaced. The full real-world fix is the union of all of them.

### Bug A — `DEFAULT_BUFFER_SIZE = 8192` truncates large TELEMETRY

`KCPServer::inputFromUDP` originally called `ikcp_recv` with an 8 KB stack
buffer (the project-wide `DEFAULT_BUFFER_SIZE`). Real fleet TELEMETRY with
40+ originators / neighbors is ~10–13 KB. KCP's `ikcp_recv` returns `-3` when
`peeksize > buffer`, **without removing the assembled message from
`rcv_queue`**. The message stays there forever, the receive window fills up,
new fragments stop progressing, and from outside this looks exactly like a
KCP desync.

Fix: drain with `ikcp_peeksize` and a dynamically-sized `std::string`:

```cpp
while (true) {
    int peek = ikcp_peeksize(session.kcp);
    if (peek <= 0) break;
    std::string msg_buf(static_cast<size_t>(peek), '\0');
    int ret = ikcp_recv(session.kcp, msg_buf.data(), peek);
    if (ret <= 0) break;
    msg_buf.resize(static_cast<size_t>(ret));
    on_message_(conv, msg_buf);
}
```

### Bug B — Desync check fired before `ikcp_recv` had a chance to deliver

Original placement: increment counter and reset KCP **inside** the
`recvfrom` loop. A burst of 11+ UDP segments (a single fragmented telemetry,
or rapid REGISTER retransmits while waiting for ACK) tripped the threshold
and destroyed the KCP context before the assembled REGISTER could be pulled
out. ACK was never queued, client kept retrying, the cycle never converged.

Fix: move the desync check to **after** the `ikcp_recv` drain loop so
application data always gets a chance to flow first.

### Bug C — Pure-count desync threshold falsely fires on healthy fragmented telemetry

`DESYNC_THRESHOLD = 10` was naive. One healthy 13 KB TELEMETRY is ~11 KCP
segments, so a normal 1 Hz client tripped it every second.

Fix: require **both** a packet count AND a wall-clock window to be exceeded:

```cpp
static constexpr uint32_t DESYNC_PKT_THRESHOLD = 20;
static constexpr uint64_t DESYNC_TIME_THRESHOLD_MS = 8000;
```

Plus rate-limit consecutive resets per conv with `DESYNC_RESET_COOLDOWN_MS =
30000` so a stuck legacy peer cannot spam logs/CPU.

### Bug D — Client liveness only updated on application messages

Steady-state TELEMETRY traffic from client to server is acknowledged at the
KCP layer only — the server never sends an application message back. The
client's `last_server_msg` therefore went stale within `PEER_TIMEOUT = 10 s`,
the wrapper was recreated, every drone churned through reconnects every 10 s
even though everything was working.

Fix: bump `last_server_msg` on **any** UDP `POLLIN` event, not just on
successful `ikcp_recv`:

```cpp
if (ret > 0 && (fds[0].revents & POLLIN)) {
    last_server_msg = std::chrono::steady_clock::now();
    client_ptr->inputFromUDP();
}
```

### Validation result

After all four follow-up fixes were applied and the new `sdr_client` was
cross-compiled with `scripts/build_arm.sh` and pushed to all 8 drones:

- 8 / 8 drones streaming TELEMETRY at ~1 Hz (8–13 KB payloads)
- 0 desync warnings under steady state
- Reconnects only when the mesh actually dropped (e.g., five drones
  simultaneously went silent for 8 s, all auto-recovered cleanly)
- Server log is clean and informative
