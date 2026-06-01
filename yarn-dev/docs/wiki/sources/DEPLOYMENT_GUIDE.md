---
title: "Deployment Guide"
type: source
tags: [spec, deployment, operations]
sources: [raw/specs/DEPLOYMENT_GUIDE.md]
updated: 2026-04-14
---

# Deployment Guide — Summary

## Summary

Step-by-step deployment for local machine (gateway) and drones.

## IP Plane

| Network | Subnet | Purpose |
|---------|--------|---------|
| Batman Mesh | 10.0.0.0/24 | Mesh (all nodes) |
| Ad-hoc Mesh | 192.168.1.0/24 | IBSS direct |
| Management | 10.101.129.0/24 | SSH access |

## Nodes

| Hostname | Batman IP | Role |
|----------|-----------|------|
| local | 10.0.0.87 | Gateway + Server |
| drone-16 | 10.0.0.16 | Hybrid (mesh + AP + VXLAN) |
| drone-10 | 10.0.0.10 | Mesh drone |
| drone-11 | 10.0.0.11 | Mesh drone |
| drone-15 | 10.0.0.15 | Mesh drone |

## Local Setup Steps

1. Build `sdr_server` (cmake)
2. Create `server.json` config
3. Setup IBSS mesh (5GHz Ch149, 5745MHz)
4. Create `bat0` and attach interface
5. Start `sdr_server` + backend (Python)

## Drone Setup

`deploy_all.sh` — deploy/start/stop/status/cleanup

## drone-16 Special

Hybrid: wlan1 (5GHz mesh) + wlan2 (2.4G STA) + VXLAN tunnel

## Links

→ [[telemetry_server]], [[batman_adv]]
