---
title: telemetry_server
type: entity
tags: [backend, frontend, websocket, zmq, monitoring]
sources: [raw/specs/API_REFERENCE.md, raw/specs/DEPLOYMENT_GUIDE.md]
updated: 2026-04-14
---

# telemetry_server — Monitoring & Control System

Full-stack telemetry system: Python backend + Angular frontend + C++ gateway/client.

## Architecture

```
Frontend (Angular) → WS :8765 → Backend (Python) → ZMQ → Gateway (C++) → KCP UDP → Client (C++)
```

## Components

### Frontend (Angular)
- `CommandService` — sends commands via `/ws/cmd`
- `DroneStateService` — receives state via `/ws/state`
- Dev server: port 4200

### Backend (Python)
- `ws_server.py` — WebSocket server (:8765)
- `zmq_handler.py` — ZMQ PUSH (:5555) / SUB (:5556)
- `digital_twin.py` — fleet state model, `get_state()` / `update_telemetry()`

### Gateway (sdr_server, C++)
- ZMQ PULL :5555 → KCP Server :12345/UDP → ZMQ PUB :5556
- Routes by IP → KCP conv mapping
- Does not inspect payload content

### Client (sdr_client, C++)
- `KCPWrapper` — reliable UDP transport
- `CommandExecutor` — shell command execution
- `BatmanCollector` — collects `batctl` data
- Sends telemetry every `send_interval_ms` (default 1000ms)

## Interfaces

| # | Interface | Protocol | Port |
|---|-----------|----------|------|
| ① | Frontend → Backend | WebSocket `/ws/cmd` | 8765 |
| ② | Backend → Frontend | WebSocket `/ws/state` | 8765 |
| ③ | Backend → Gateway | ZMQ PUSH | 5555 |
| ④ | Gateway → Backend | ZMQ PUB | 5556 |
| ⑤ | Gateway ↔ Client | KCP (UDP) | 12345 |

## Related

- [[kcp]] — reliable transport between gateway and client
- [[batman_adv]] — data source for topology and link quality
- [[role_management]] — `set_role` API (pending implementation)
