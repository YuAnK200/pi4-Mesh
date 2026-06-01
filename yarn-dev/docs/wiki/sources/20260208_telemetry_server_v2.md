---
title: "Telemetry Server V2"
type: source
tags: [design, server, questdb, docker, architecture]
sources: [raw/design/20260208_telemetry_server_v2.md]
updated: 2026-04-14
---

# Telemetry Server V2 — Summary

**Date:** 2026-02-08

## Summary

Evolved architecture: Telegraf→ZMQ Bridge, InfluxDB→QuestDB. Three-layer decoupling: Gateway (C++) / Storage (ZMQ Bridge) / Logic (Python Backend).

## Key Changes from V1

| V1 | V2 | Reason |
|----|-----|--------|
| Telegraf | ZMQ Bridge (Python) | Telegraf doesn't support ZMQ multipart |
| InfluxDB | QuestDB | Zero-config, SQL queries, ILP writes |
| IPC sockets | TCP endpoints | Allow remote ZMQ subscribers |

## Architecture

```
Drone → KCP → Gateway(C++) → ZMQ PUB tcp://:5556
                                  ├→ ZMQ Bridge → QuestDB (ILP)
                                  └→ Python Backend → WebSocket → Frontend
```

## Phase Status

- Phase 1 (comms): ✅ Done
- Phase 2 (storage): ✅ Done (2026-02-27)
- Phase 3 (logic+control): ✅ Done (2026-02-28)

## Links

→ [[telemetry_server]], [[kcp]]
