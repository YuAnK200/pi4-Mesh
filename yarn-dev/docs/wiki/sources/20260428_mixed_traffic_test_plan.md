---
title: Mixed Traffic Test Plan — Flight Control + Video Streaming
type: source
tags: [mixed-traffic, video-streaming, flight-control, telemetry, test-plan, qos]
sources: [raw/plans/20260428_mixed_traffic_test_plan.md]
related: [[telemetry_server], [batman_adv]]
updated: 2026-04-28
---

# Mixed Traffic Test Plan — Flight Control + Video

**Source:** `raw/plans/20260428_mixed_traffic_test_plan.md`  
**Status:** In Progress (Updated 2026-05-05)  
**Goal:** Validate coexistence of **10Hz flight control heartbeat (70B)** + **multi-resolution video streams** without packet loss on control channel (<5% required).

---

## Why This Test Matters

Previous optimizations (`20260428_mcast_loss_optimization_plan`) achieved <2% loss for **pure multicast** (500pps/500B) with `hop_penalty=5`. However:

- Video streaming (720p @ 30fps ≈ 3 Mbps × 7 drones = **21 Mbps aggregate**) consumes significant airtime
- Flight control telemetry (10Hz, 70B) is **safety-critical** — must not be starved by video congestion
- Unknown: Does video backpressure cause queue buildup that drops control packets? Does control traffic interfere with video GOP intervals?

**Key question:** Under combined load, can we maintain **<5% loss on ALL control packets** while keeping video streams decodable (subjective quality)?

---

## Traffic Mix

| Stream | Rate | Size | Periodic? | Priority |
|--------|------|------|-----------|----------|
| Flight control heartbeat | 10 Hz | 70 B | Yes (synchronous) | **Critical** |
| Video (720p) | ~3 Mbps | ~1500 B/pkt | Bursty (GOP) | Best-effort |
| Video (1080p) | ~6 Mbps | ~3000 B/pkt | Bursty | Best-effort |
| Video (2K/4K) | 12–25 Mbps | Larger MTU | Bursty | Best-effort |

**Test progression:** Start with 720p + control, scale up to 4K + control to find breaking point.

---

## Test Environment

- Same 8-node fleet as multicast loss optimization (drone-150–157 + gateway)
- Wi-Fi: 5 GHz IBSS (5745 MHz), 20/40/80 MHz bandwidth sweep
- Batman-adv: `hop_penalty=5` (optimized setting from previous test)
- Traffic generator: `scripts/sdr_cli.py traffic-start` with `--type multicast` (video) + custom FC injector

---

## Success Criteria

| Metric | Target | Rationale |
|--------|--------|-----------|
| FC packet loss (per node) | < 5% | Safety-critical; must get through |
| Video decodability | Subjective OK | No frozen frames, artifacts acceptable if control OK |
| Total mesh throughput | ≥ 25 Mbps aggregate | Supports 720p × 7 simultaneously |
| Convergence after node join/leave | < 5s | Mesh stability under churn |

---

## Implementation Status

- **Test scripts:** `scripts/mixed_traffic_test/` (exists)
- **FC injector:** `scripts/fake_fc_sender.py` (UDP 20000 → client → TELEMETRY)
- **Traffic orchestration:** `sdr_cli.py` traffic-start/stop with `--duration`

**Next steps (as of 2026-05-05):**
1. Run baseline: FC only (no video) → verify 0% loss
2. Add 720p video from single drone → check FC loss
3. Scale video to all 7 receivers simultaneously
4. Repeat with 1080p, 2K, 4K
5. Capture results → `docs/raw/reports/` (pending final report)

---

## Related

- **Parent plan:** `20260428_mcast_loss_optimization_plan` — established `hop_penalty=5` baseline
- **Entity:** [[telemetry_server]] — FC telemetry UDP receiver (port 20000)
- **Entity:** [[batman_adv]] — mesh routing, Hop Penalty
- **Test script:** `scripts/mixed_traffic_test/run.sh`
- **Expected report:** `docs/raw/reports/202605XX_mixed_traffic_test_report.md` (pending)

---

**Note:** Status "In Progress" as of 2026-05-05. Final results not yet written to reports/. This plan drives the mixed-traffic validation that ensures video doesn't break flight control.
