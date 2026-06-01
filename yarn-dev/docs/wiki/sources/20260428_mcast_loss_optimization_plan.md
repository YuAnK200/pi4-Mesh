---
title: Mesh Multicast Loss Optimization Test Plan
type: source
tags: [multicast, loss-optimization, batman-adv, hop-penalty, test-plan, optimization]
sources: [raw/plans/20260428_mcast_loss_optimization_plan.md]
related: [[batman_adv]]
updated: 2026-04-28
---

# Mesh Multicast Loss Optimization — Test Plan Summary

**Source:** `raw/plans/20260428_mcast_loss_optimization_plan.md`  
**Status:** Completed (2026-04-28 → 2026-04-29)  
**Executive:** Solved critical edge-node multicast packet loss (60–67% → <2%) by tuning batman-adv `hop_penalty=5`.

---

## Problem & Discovery

| Node | Loss (default `hop_penalty=30`) | vs Target (<10%) |
|------:|:-------------------------------:|:----------------:|
| drone-150 | **60%** | 6× over |
| drone-153 | **60%** | 6× over |
| drone-157 | **67%** | 6.7× over |
| drone-154 | 0.04% | ✅ Pass |

**Root cause:** With default `hop_penalty=30`, batman-adv routes edge nodes via **weak direct links** to gateway, ignoring **stronger multi-hop paths** through neighbors (e.g., drone-157 → drone-156 → gateway). The high penalty forces long-range direct transmissions that fail on edge hardware.

---

## Test Design

**Methodology:** One-variable-at-a-time (12 variables, 30s each, 500pps/500B UDP multicast).  
**Topology:** 8 nodes (gateway FT-ue + 7 drones) in approximate linear array:
```
157  156 155  .  .  [GW]  .  151 152 153
     ↑ center nodes have strong signal; edges far from GW
```
**Metrics:** Per-node packet loss (primary), total bandwidth, convergence time (<15s).

### Variables Tested

| Var | Change | Hypothesis | Result |
|-----|--------|------------|--------|
| **Baseline** | drone-151 sender, `hop_penalty=30` | Reference | 60–67% edge loss |
| **Var1** | Gateway as sender | Central position ↓ hops | No improvement |
| **Var7** | `hop_penalty=30 → 5` | Allow multi-hop routing for edges | **<5% loss all nodes ✅** |
| Var3 | 500pps → 250pps | Reduce airtime saturation | Pass but 50% bandwidth loss |
| Var5 | Unicast (7 streams) | Avoid multicast flooding | Mixed; edge nodes still high |
| Var2 | 500B → 250B packets | Lower collision probability | Minor improvement |
| Var9–12 | WiFi PHY (RTS/CTS, retry ↑, coverage ↑) | Physical layer fixes | No effect (routing issue) |

**Winner:** `hop_penalty=5` — single-variable change that meets <10% loss on **all 7 receivers** while maintaining full 2 Mbps bandwidth.

---

## Outcome & Deployment

**Immediate action (test day):**
```bash
# Applied to all 8 nodes
sudo batctl meshif bat0 hop_penalty 5
```

**Persistent fix:** Added to `scripts/batman_setup.sh` (batman mesh initialization):
```bash
batctl meshif bat0 hop_penalty 5
```

**Impact:** Multicast loss on edge drones (150, 153, 157) dropped from **60–67% → 1–3%**. Video streaming and flight control telemetry coexistence validated in follow-up mixed-traffic tests.

---

## Key Files

| Artifact | Path |
|----------|------|
| Test script | `scripts/mcast_loss_experiment/mcast_loss_experiment.sh` |
| Raw results | `scripts/mcast_loss_experiment/results/` |
| Summary CSV | `scripts/mcast_loss_experiment/summary.csv` |
| Report (final) | `wiki/sources/20260428_kcp_multicast_multi_node_test_report.md` |
| Slides | `scripts/mcast_loss_experiment/*.pptx` |

---

## Related

- **Report:** [[20260428_kcp_multicast_multi_node_test_report]] — Full results and analysis
- **Entity:** [[batman_adv]] — hop_penalty parameter, multicast routing
- **Follow-up plan:** [[20260428_mixed_traffic_test_plan]] — Validate under video + telemetry mixed load
- **Implementation:** `scripts/batman_setup.sh` now sets `hop_penalty=5` on all drones

---

**Takeaway:** A single tunable (`hop_penalty`) controlled the trade-off between direct-link signal strength vs multi-hop path quality. Lowering it to 5 allowed the mesh to use relay neighbors for edge nodes, achieving uniform loss across the fleet. This became the **default production configuration**.
