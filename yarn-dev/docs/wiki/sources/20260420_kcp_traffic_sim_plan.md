---
title: "KCP Traffic Simulation Plan"
type: source
tags: [plan, traffic, multicast, video, simulation]
sources: [raw/plans/20260420_kcp_traffic_sim_plan.md]
updated: 2026-04-20
---

# KCP Traffic Simulation Plan — Summary

## Goal
Simulate simultaneous multicast + video streaming traffic across drone mesh network via KCP control channel, collecting tx/rx/loss stats to validate <10% loss target.

## Approach
- **No C++ changes** — only `sdr_cli.py` + `docs`
- KCP CMD channel = control plane (start/stop/stats commands)
- Actual traffic = iperf (multicast) + GStreamer (video) over mesh network
- `sdr_cli.py` subcommands generate shell commands, send via existing CMD mechanism

## New CLI Commands

| Command | Purpose |
|---------|---------|
| `traffic-start --type multicast ...` | Start iperf multicast sender/receiver |
| `traffic-start --type video ...` | Start GStreamer video sender/receiver |
| `traffic-stats --target IP` | Query stats from drone |
| `traffic-stop --target IP` | Kill all traffic generators |

## Files Changed

| File | Change |
|------|--------|
| `scripts/sdr_cli.py` | Added `traffic-*` subcommands (shell cmd combiner) |
| `scripts/run_traffic_test.sh` | Batch orchestration script |
| `docs/wiki/entities/kcp.md` | Traffic simulation API docs |

## Links
→ [[kcp]]
