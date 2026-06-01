# KCP Client Bug - No Re-registration on Server Restart

**Date:** 2026-04-30

## Problem

When the KCP server restarts, the client continues to send telemetry without detecting that the server has died and needs to re-register.

### Current Behavior

1. Client connects to server → sends REGISTER → receives REGISTER_ACK → state = READY
2. Client sends TELEMETRY every 1 second
3. Server restarts (dies)
4. Client keeps sending telemetry, but doesn't know server is dead
5. Client remains in READY state, never re-registers

## Root Cause

Client-side code (src/client/main.cpp) lacks server liveness detection:

```cpp
enum class RegState { UNREGISTERED, REGISTERING, READY };
RegState reg_state = RegState::UNREGISTERED;

// On receiving REGISTER_ACK
case sdr::MessageType::REGISTER_ACK:
    reg_state = RegState::READY;  // Set to READY, but no tracking of server health
```

Once in READY state, there's no mechanism to detect if the server is still alive.

## Why This Matters

- Server restarts and loses all session state
- Client thinks it's still registered (state = READY)
- Client sends telemetry but server discards it (no valid session)
- No log shows "RETRY" or "re-register"

## Expected Behavior

1. Track last time of receiving server ACK/response
2. If no response for > 10 seconds, assume server dead
3. Reset reg_state = UNREGISTERED
4. Re-initiate registration

## Proposed Fix

Add server liveness tracking in client/main.cpp:

1. Add timestamp `last_server_response_`
2. In main loop, check: `if (now - last_server_response_ > 10000) { reg_state = RegState::UNREGISTERED; }`
3. Client will automatically retry REGISTER

## Affected Components

- sdr-telemetry/src/client/main.cpp

## Test Scenario

1. Start client → registers OK
2. Restart server (simulate crash)
3. Client should detect and auto re-register
4. Verify with server log showing "Drone X registered" again