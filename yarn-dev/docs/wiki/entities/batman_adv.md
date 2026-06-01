---
title: batman_adv
type: entity
tags: [routing, l2, kernel, mesh]
sources: [raw/specs/SRS.md, raw/specs/SDS.md, raw/specs/DEPLOYMENT_GUIDE.md]
updated: 2026-04-14
---

# batman-adv — L2 Mesh Routing Protocol

Better Approach To Mobile Ad-hoc Networking — advanced (kernel module).

## Role in System

Sits in the kernel networking stack between IP layer and [[macsec]]/[[mesh_mac]].

Stack order: IP → `bat0` → [[macsec]] (`macsec0`) → [[mesh_mac]] (`mesh0`) → Low MAC

## Key Features

- **OGM (Originator Messages)** — periodic beacons for neighbor discovery and TQ calculation
- **ELP (Echo Location Protocol)** — link quality probing
- **Gateway Mode** — Leader/Follower role via `batctl gw_mode server/client`
- **Multi-hop routing** — L2 frame forwarding between non-adjacent nodes
- **TQ (Transmit Quality)** — metric for path selection (0-255)
- **Translation Table** — maps client MACs to originator nodes

## Management

- `batctl o` — show originator table
- `batctl gw_mode server` — set as Leader/Gateway
- `batctl gw_mode client` — set as Follower
- `batctl if` — list attached interfaces

## SRS Requirements

| ID | Requirement | How batman-adv fulfills |
|----|-------------|------------------------|
| FR-TOP-01 | Neighbor discovery | OGM broadcasts |
| FR-TOP-02 | Link quality (TQ) | ELP/OGM metrics |
| FR-RTE-01 | Multi-hop routing | Built-in L2 forwarding |
| FR-RTE-02 | Best path selection | TQ-based routing |
| FR-RTE-03 | Multi-path failover | Alternate route table |
| FR-ROLE-01 | Leader role | Gateway mode server |
| FR-ROLE-02 | Follower role | Gateway mode client |
| FR-AUTO-02 | Self-healing | Automatic route reconvergence |

## Related

- [[mesh_mac]] — lower layer driver
- [[macsec]] — encryption layer
- [[telemetry_server]] — collects batman-adv data via `batctl`
- [[role_management]] — Leader/Follower configuration
