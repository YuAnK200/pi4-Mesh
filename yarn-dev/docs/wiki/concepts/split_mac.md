---
title: split_mac
type: concept
tags: [architecture, kernel, driver]
sources: [raw/specs/SRS.md, raw/specs/SDS.md]
updated: 2026-04-14
---

# Split MAC — Architecture Pattern

The system uses a strict Split MAC design separating High MAC and Low MAC responsibilities.

## Boundaries

| Layer | Responsibility | Owner | Context |
|-------|---------------|-------|---------|
| **High MAC** | Mesh routing, LAA mapping, MACsec, network management, APIs | ITRI | Kernel (SoftIRQ) + User Space |
| **Low MAC** | CSMA/CA, physical transmission, ACK/Retransmission, HW control | Vendor | HardIRQ / Process |

## Why Split?

- Vendor handles real-time PHY/MAC (timing-critical, FPGA-specific)
- ITRI handles mesh intelligence (routing, security, management)
- Clear interface: `hard_start_xmit` (Tx) and `rx_handler` (Rx)

## Kernel/User Boundary

- **Data Path** — runs in atomic context (SoftIRQ) for performance
- **Control Plane** — runs in process context via Netlink

## Stack

```
Application (BMS / UDP Data)
    ↓
Network Layer (IPv4)
    ↓
Routing Layer (batman-adv → bat0)
    ↓
Security Layer (MACsec → macsec0)
    ↓
Link Layer High MAC (mesh_mac → mesh0) ← SoftIRQ
    ↓
Link Layer/PHY Low MAC (Vendor Driver / FPGA) ← HardIRQ
```

## Related

- [[mesh_mac]] — High MAC implementation
- [[macsec]] — security layer in the stack
- [[batman_adv]] — routing layer in the stack
