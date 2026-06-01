---
title: "SDR Mesh Telemetry Plan (C++ Edition)"
type: source
tags: [design, plan, cpp, kcp, buildroot]
sources: [raw/design/20260207_sdr_mesh_telemetry_plan.md]
updated: 2026-04-14
---

# SDR Mesh Telemetry Plan — Summary

**Date:** 2026-02-07

## Summary

Initial project plan for C++17 telemetry agent running on SDR nodes under Buildroot. Defines hybrid data collection strategy: `libnl` for WiFi PHY + `popen("batctl -f json o")` for [[batman_adv]] routing.

## Key Decisions

- **Language**: C++17 with CMake
- **Serialization**: nlohmann/json (MessagePack for wire)
- **Transport**: [[kcp]] over UDP, Turbo mode (no congestion control)
- **MTU**: 1200 (SDR safe value)
- **Dependencies**: libnl-3, nlohmann/json, ikcp

## Phases

1. Buildroot env + C++ toolchain setup
2. Data collection (batctl + libnl)
3. KCP transport layer
4. Integration testing + systemd

## Links

→ [[kcp]], [[batman_adv]], [[telemetry_server]]
