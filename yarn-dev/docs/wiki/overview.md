---
title: SDR Telemetry — Overview
type: overview
tags: [sdr, mesh, uav, telemetry]
sources: [raw/specs/SRS.md, raw/specs/SDS.md, raw/specs/API_REFERENCE.md]
updated: 2026-04-14
---

# SDR Mesh Telemetry

UAV swarm wireless mesh network using Software Defined Radio (SDR), project fy115_mesh.

## Architecture

**[[split_mac]]** design — strict Kernel/User boundary.

### Stack (top to bottom)

```
BMS / Application
    ↓
IPv4
    ↓
[[batman_adv]] (bat0) — L2 mesh routing
    ↓
[[macsec]] (macsec0) — AES-GCM encryption
    ↓
[[mesh_mac]] (mesh0) — High MAC kernel driver (SoftIRQ)
    ↓
Vendor Low MAC / FPGA — CSMA/CA, PHY
```

### Telemetry Pipeline

```
Frontend (Angular) ←→ [[telemetry_server]] (Python) ←→ Gateway (C++) ←→ [[kcp]] UDP ←→ Client (C++)
```

## Entities

- [[mesh_mac]] — High MAC kernel driver
- [[batman_adv]] — L2 mesh routing protocol
- [[telemetry_server]] — monitoring & control system
- [[kcp]] — reliable UDP transport

## Concepts

- [[split_mac]] — architecture pattern (High MAC / Low MAC)
- [[laa]] — Ethernet MAC ↔ 2-byte Short ID mapping
- [[macsec]] — IEEE 802.1AE encryption layer

## Sources Ingested

- [[SRS]] — Software Requirements Specification
- [[SDS]] — Software Design Specification
- [[API_REFERENCE]] — All 5 interface specifications
- [[DEPLOYMENT_GUIDE]] — Deployment steps and IP plane
