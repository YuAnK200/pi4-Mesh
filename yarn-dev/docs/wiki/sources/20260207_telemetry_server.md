---
title: "Telemetry Server Design"
type: source
tags: [design, server, gateway, python, zmq]
sources: [raw/design/20260207_telemetry_server.md]
updated: 2026-04-14
---

# Telemetry Server Design — Summary

**Date:** 2026-02-07

## Summary

Three-layer server architecture: C++ Gateway (KCP+ZMQ) + Python Backend (asyncio) + Frontend (Foxglove/Web).

## Architecture

- **Gateway (C++)**: KCP server, ZMQ PUB/PULL, pure protocol converter
- **Backend (Python)**: Digital Twin state, WebSocket, InfluxDB persistence
- **Frontend**: Foxglove Studio or custom web dashboard

## Data Flow

```
Drone → KCP → Gateway → ZMQ PUB → Backend (Python) → WebSocket → Frontend
                             ↓
                        Telegraf → InfluxDB → Grafana
```

## Key Points

- Gateway is stateless — no HTTP, no DB, just UDP↔ZMQ
- Python backend uses `asyncio` for non-blocking I/O
- InfluxDB for time-series storage

## Links

→ [[telemetry_server]], [[kcp]]
