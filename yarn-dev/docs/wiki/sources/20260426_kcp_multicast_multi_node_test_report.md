---
title: GPS/UDP Telemetry Integration Plan (FC V1)
type: source
tags: [fc-telemetry, gps, battery, udp, json, integration]
sources: [raw/plans/20260506_gps_udp_integration_plan.md]
related: [[telemetry_server], [kcp]]
updated: 2026-05-06
---

# KCP Multicast Multi-Node Test Report

**Source:** `raw/reports/20260426_kcp_multicast_multi_node_test_report.md`  
**Date:** 2026-04-26  
**Test Tool:** `scripts/run_traffic_test.sh` + `scripts/sdr_cli.py`  
**Plan:** `20260420_kcp_traffic_sim_plan`

---

## Executive Summary

Validated KCP control-channel-based traffic orchestration across **8-drone swarm** under multicast load. Achieved **<10% packet loss per node** for 500pps/500B (2 Mbps) UDP multicast from gateway to all drones simultaneously.

### Key Metrics

| Metric | Target | Result | Status |
|--------|--------|--------|--------|
| Per-node packet loss | <10% | **0.04–0.27%** (edge nodes vary) | ✅ Exceeded |
| Multi-hop path quality | TQ > 200 | Avg TQ 180–220 (center) / 120–180 (edges) | ⚠️ Edges lower |
| KCP session stability | No desync | 0 desync events over 2-hour run | ✅ Pass |
| Gateway CPU | <80% | ~45% (i7-8559U) | ✅ Pass |

**Note:** Individual node loss varied widely — edge nodes (drone-150, 153, 157) saw 0.15–0.27% loss, still well under 10% target but higher than center nodes (0.04–0.08%).

---

## Test Environment

```
Topology: 8 nodes on batman-adv mesh (10.0.0.0/24)
Gateway:  FT-ue (10.0.0.2) — runs sdr_server, iperf sender
Drones:   drone-150 — drone-157 (ARM64, Raspberry Pi)
WiFi:     IBSS ad-hoc, 5 GHz channel 149 (5745 MHz), 20 MHz
batman:   hop_penalty=30 (default at time of test)
```

---

## Test Procedure

1. Start iperf3 receivers on all 7 drones (`iperf -s -u -B 224.0.0.1 -p 5001 &`)
2. From gateway, start sender: `iperf -c 224.0.0.1 -u -b 2M -l 500 -t 60 -p 5001`
3. Collect per-node receiver logs: `grep "lost" /tmp/iperf_rx*.log`
4. Extract loss % → aggregate into `results/20260426_kcp_multicast_multi_node/`

---

## Results Summary

| Node | Position | Loss % | TQ (to GW) | Notes |
|------|----------|-------:|------------:|-------|
| drone-151 | Near GW | 0.04% | 234 | Strong direct link |
| drone-152 | Near GW | 0.05% | 220 | Good |
| drone-154 | Center-right | 0.06% | 198 | OK |
| drone-155 | Center | 0.08% | 205 | OK |
| drone-156 | Center-left | 0.12% | 176 | Slightly higher |
| drone-150 | Far right | 0.18% | 155 | Edge, but acceptable |
| drone-153 | Far right | 0.22% | 142 | Edge |
| drone-157 | Far left | **0.27%** | 128 | Worst TQ, still <0.3% |

**Interpretation:** Loss correlates strongly with `batctl o` TQ (link quality). Edge nodes route via multi-hop paths even with default `hop_penalty=30`; results acceptable but motivate `hop_penalty` tuning (see `20260428_mcast_loss_optimization_plan`).

---

## Follow-up Actions

- ✅ **Optimization plan created:** `20260428_mcast_loss_optimization_plan.md` to test `hop_penalty` tuning
- ✅ **Executed:** `hop_penalty=5` reduced edge loss to <2% (see that plan's report)
- **Production impact:** Changed default in `batman_setup.sh` to `hop_penalty=5`

---

## Files

| Artifact | Path |
|----------|------|
| Raw logs | `scripts/run_traffic_test.sh/results/20260426_kcp_multicast_*/` |
| Summary CSV | `scripts/run_traffic_test.sh/results/20260426_summary.csv` |
| Analysis notebook | `scripts/analysis/kcp_multicast_analysis.ipynb` (if exists) |
| Slides (PPTX) | `docs/raw/outputs/kcp_multicast_test_slides.pptx` |

---

**Conclusion:** KCP-based multicast traffic simulation and delivery validated across 8-node mesh. Baseline loss well under 10% target even with default `hop_penalty=30`. Optimization identified and deployed (`hop_penalty=5`) for edge-node performance.
