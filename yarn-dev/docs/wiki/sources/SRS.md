---
title: "SRS — Software Requirements Specification"
type: source
tags: [spec, requirements, srs]
sources: [raw/specs/SRS.md]
updated: 2026-04-14
---

# SRS — Software Requirements Specification

**Date:** 2026-01-29 | **Version:** 0.1 (Draft)

## Summary

Defines software requirements for the SDR Mesh Network (fy115_mesh) — a UAV swarm wireless mesh using [[split_mac]] architecture.

## Key Requirements

### Topology Management
- FR-TOP-01~04: Neighbor discovery, TQ calculation, JSON API topology, GPS reporting

### Role Management
- FR-ROLE-01~03: Leader/Follower via [[batman_adv]] gateway mode, persistent config

### Routing
- FR-RTE-01~03: Multi-hop, best path selection (TQ), multi-path failover

### Performance Monitoring
- FR-PERF-01~04: RSSI collection, throughput stats, historical data, threshold alerts

### Fault Management
- FR-FLT-01~03: Alarms on threshold cross, device failure detection, queryable alarms

### Auto-Mesh
- FR-AUTO-01~02: Zero-touch init, self-healing route reconvergence

### PHY Control
- FR-PHY-01~05: Frequency/Power, hopping, CSMA backoff, RTS/CTS, channel status

## Design Constraints

- Split MAC boundary: High MAC (ITRI) vs Low MAC (Vendor)
- 6-byte MAC → 2-byte Short ID mapping ([[laa]])
- MACsec AES-GCM encryption ([[macsec]])
- Data path in SoftIRQ, control plane in process context

## Links

→ [[mesh_mac]], [[batman_adv]], [[split_mac]], [[laa]], [[macsec]]
