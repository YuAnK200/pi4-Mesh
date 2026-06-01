# Mesh Multicast Loss Optimization Test Plan

**Date**: 2026-04-28  
**Owner**: opencode  
**Status**: Completed  
**Related Report**: `docs/raw/reports/20260428_kcp_multicast_multi_node_test_report.md`

---

## 1. Objective

### 1.1 Problem Statement

In the SDR Telemetry UAV swarm mesh network, multicast traffic from the Ground Control Station (GCS / Gateway) to multiple drones experiences **critical packet loss on edge nodes**:

| Node | Loss (default config) | vs Target |
|------|:---------------------:|:---------:|
| drone-150 | **60%** | 6× over target |
| drone-153 | **60%** | 6× over target |
| drone-157 | **67%** | 6.7× over target |
| drone-154 | 0.04% | Pass |
| drone-155 | — | — |
| drone-156 | — | — |

**Project target**: <10% packet loss **per node** (not mesh-wide average).

### 1.2 Root Cause Hypothesis

With batman-adv `hop_penalty=30` (default), edge nodes are forced to use **weak direct links** to the gateway, ignoring stronger **multi-hop paths** through physically adjacent neighbors (e.g., drone-157 → drone-156 → gateway).

### 1.3 Test Goal

Identify a **single-variable change** that achieves **<10% loss on ALL 7 receiver drones** under 500pps/500B (~2 Mbps) multicast load, while maintaining maximum bandwidth.

---

## 2. Test Environment

### 2.1 Hardware

| Role | Node | IP (SSH) | IP (bat0) | Location |
|------|------|----------|-----------|----------|
| Gateway / GCS | FT-ue | 10.101.129.2 | 10.0.0.2 | Center |

| Sender (baseline) | drone-151 | 10.101.129.151 | 10.0.0.151 | Near center |
| Receiver | drone-152 | 10.101.129.152 | 10.0.0.152 | Near center |
| Receiver | drone-150 | 10.101.129.150 | 10.0.0.150 | Far right |
| Receiver | drone-153 | 10.101.129.153 | 10.0.0.153 | Far right |
| Receiver | drone-154 | 10.101.129.154 | 10.0.0.154 | Center-right |
| Receiver | drone-155 | 10.101.129.155 | 10.0.0.155 | Center |
| Receiver | drone-156 | 10.101.129.156 | 10.0.0.156 | Center-left |
| Receiver | drone-157 | 10.101.129.157 | 10.0.0.157 | Far left |

### 2.2 Physical Topology

```
Top-down view (approximate positions):

157  .   .   .   .   [GW]  .   .   152 153
     156 155 .   .   .     .   151 150
              ↑

     drone-151, drone-152 (near center, strong signal)
```

**Key observations**:
- drone-157 is far from gateway but adjacent to drone-156
- drone-150, 153 are on the far right edge
- drone-154 is centrally located

- drone-151, 152 have strong signal due to proximity to gateway

### 2.3 Software Stack

| Component | Version |
|-----------|---------|
| OS | Raspberry Pi OS (ARM64) |
| batman-adv | 2024.2 (BATMAN_IV) |
| KCP (ikcp) | 1.7 |
| iperf | v2.1.8 |
| WiFi driver | brcmfmac (BCM43455) |
| Channel | 149 (5745 MHz), 20 MHz width |

### 2.4 Baseline Configuration

- **batman-adv hop_penalty**: 30 (default)
- **Multicast address**: 224.0.0.1:5001
- **Test duration**: 30 seconds per experiment
- **Traffic**: UDP multicast, 500 packets/sec, 500 bytes/packet (~2 Mbps)

---

## 3. Test Methodology

### 3.1 Principle: One Variable at a Time

Each experiment changes **exactly one parameter** from the baseline, runs the identical 500pps/500B multicast test, and measures per-node loss. This isolates cause and effect.

### 3.2 Test Procedure

```
For each variable:
  1. Stop all existing iperf processes on all nodes
  2. Apply ONE configuration change
  3. Start iperf receivers on all 7 drones

  4. Start iperf sender (gateway or drone-151) for 30s
  5. Collect per-node loss statistics from receivers
  6. Rollback the variable change
  7. Log results to CSV + raw text files
```

### 3.3 Evaluation Criteria

| Metric | Target | Notes |
|--------|--------|-------|
| Packet loss per node | < 10% | All 7 receivers must pass individually |
| Total bandwidth | ≥ 1 Mbps | Preferably maintain 2 Mbps |
| Change reversibility | Required | Must be able to rollback |
| Convergence time | < 15s | For dynamic routing changes |

---

## 4. Test Variables

### 4.1 Routing & Topology (Vars 1, 7)

| Var | Name | Change | Hypothesis |
|-----|------|--------|------------|

| Baseline | — | drone-151 as sender | Reference point |
| **Var1** | Gateway sender | Sender = gateway (10.0.0.2) | Central position may reduce hop count |
| **Var7** | **hop_penalty ↓** | **30 → 5** | **Allow multi-hop routing for edge nodes** |

### 4.2 Traffic Parameters (Vars 2, 3)

| Var | Name | Change | Hypothesis |
|-----|------|--------|------------|
| **Var2** | Small packets | 500B → 250B | Lower collision probability |
| **Var3** | Low rate | 500pps → 250pps | Reduce airtime saturation |

### 4.3 System Tuning (Var 4)

| Var | Name | Change | Hypothesis |
|-----|------|--------|------------|
| **Var4** | Buffer increase | rmem/wmem max=16MB, bat0 qlen=5000 | Reduce queue drops at receivers |

### 4.4 Transport Mode (Vars 5, 6, 8)

| Var | Name | Change | Hypothesis |
|-----|------|--------|------------|
| **Var5** | Unicast replication | 7 independent unicast streams | Avoid multicast flooding bottleneck |
| **Var6** | Time-division | 15s on / 5s off / 15s on | Reduce concurrent airtime usage |
| **Var8** | Hybrid | Center nodes: multicast, Edge nodes: unicast | Best of both worlds |

### 4.5 WiFi PHY Optimizations (Vars 9-12)

| Var | Name | Change | Hypothesis |
|-----|------|--------|------------|
| **Var9** | RTS/CTS | Enable RTS threshold=500 bytes | Prevent hidden-node collisions |
| **Var10** | Retry limit ↑ | short=16, long=16 | More retransmissions on failure |
| **Var11** | Coverage class ↑ | coverage class = 30 | Longer range ACK timeout |
| **Var12** | Combined WiFi | Var9 + Var10 + Var11 | Synergistic effect |

---

## 5. Execution Plan

### 5.1 Prerequisites

- [ ] All 8 nodes (gateway + 7 drones) accessible via SSH
- [ ] iperf installed on all nodes
- [ ] `batctl` available on all nodes
- [ ] `iw` tool installed (for WiFi PHY tests)
- [ ] Multicast route added: `ip route add 224.0.0.0/4 dev bat0`

### 5.2 Test Script

```bash
# Location: sdr-telemetry/scripts/mcast_loss_experiment/mcast_loss_experiment.sh
# Usage:
bash mcast_loss_experiment.sh [baseline|var1|var2|...|var12|all]
```

### 5.3 Execution Order

```
Day 1:

  1. Run baseline (drone-151 sender)
  2. Run Var1-4 (gateway-based tests)
  3. Run Var5-6 (unicast / time-division)

Day 2:
  4. Run Var7 (hop_penalty) — EXPECTED WINNER
  5. Run Var8 (hybrid)
  6. Run Var9-12 (WiFi PHY tests)
  7. Compile comparison report
```

### 5.4 Data Collection

- **Primary**: Packet loss % per node (from iperf output)
- **Secondary**: Transfer (MB), Bandwidth (Mbps), Jitter (ms)
- **Location**: `results/mcast_loss_experiment_YYYYMMDD_HHMMSS/`
- **Format**: `summary.csv` + `{experiment}_raw.log`

---

## 6. Risk Management

### 6.1 Identified Risks

| Risk | Likelihood | Impact | Mitigation |
|------|:----------:|:------:|------------|
| SSH connection fails mid-test | Medium | High | Use KCP CMD channel as fallback |
| batman-adv routing unstable after hop_penalty change | Low | Medium | Wait 10s for convergence; verify with `batctl o` |
| iperf receiver crashes | Low | Medium | Auto-restart via script; verify with `pgrep iperf` |
| Gateway CPU saturated | Medium | High | Offload sender to dedicated drone if needed |
| WiFi driver rejects PHY settings | Medium | Low | Check `iw` output; skip unsupported settings |

### 6.2 Rollback Strategy

Every experiment **must** include rollback:

```bash
# hop_penalty rollback
batctl meshif bat0 hop_penalty 30

# Buffer rollback
sysctl -w net.core.rmem_max=212992
sysctl -w net.core.wmem_max=212992
ip link set bat0 qlen 1000

# WiFi PHY rollback
iw phy0 set rts off
iw phy0 set retry short 7 long 4
iw phy0 set coverage 0
```

---

## 7. Expected Results

### 7.1 Hypothesis Ranking

| Strategy | Expected Loss | Expected Verdict |
|----------|:-------------:|:----------------:|
| **Var7: hop_penalty=5** | **<5%** | **Most likely to pass all nodes** |
| Var3: 250pps | <2% | Conservative pass (but 50% bandwidth loss) |
| Var5: Unicast | 5-30% | May pass center nodes, fail edge |
| Var2: 250B | 5-40% | Partial improvement |
| Var9-12: WiFi | 20-70% | Unlikely to help multicast broadcast |
| Var1: Gateway sender | 50-70% | May worsen due to gateway CPU load |

### 7.2 Success Criteria

- **Primary success**: At least one variable achieves <10% on all 7 nodes
- **Secondary success**: Identify why other variables fail
- **Deliverable**: Reproducible test script + comparison report

---

## 8. Deliverables

| Deliverable | Location | Status |
|-------------|----------|:------:|
| Test script | `scripts/mcast_loss_experiment/mcast_loss_experiment.sh` | ✅ Done |
| Test plan | `docs/raw/plans/20260428_mcast_loss_optimization_plan.md` | ✅ This doc |
| Test report | `docs/raw/reports/20260428_kcp_multicast_multi_node_test_report.md` | ✅ Done |
| PPTX slides | `scripts/mcast_loss_experiment/*.pptx` | ✅ Done |
| Raw data | `scripts/mcast_loss_experiment/results/` | ✅ Done |

---

## 9. Post-Test Actions

### 9.1 Immediate (if Var7 succeeds)

```bash
# Apply on all nodes
sudo batctl meshif bat0 hop_penalty 5
```

### 9.2 Persistent Configuration

Add to `batman_setup.sh` or `deploy_all.sh`:
```bash
# After bat0 interface creation
batctl meshif bat0 hop_penalty 5
```

### 9.3 Dynamic Monitoring (Future Work)

Implement daemon to auto-adjust:
```python
# Pseudocode
if multicast_loss > 10%:
    set_hop_penalty(5)   # Stable mode
elif loss < 1% for 30s:
    set_hop_penalty(30)  # Fast mode
```

---

## 10. References

- `docs/raw/reports/20260426_kcp_multicast_multi_node_test_report.md` — Baseline test report
- `docs/wiki/entities/kcp.md` — KCP traffic simulation API
- `scripts/run_traffic_test.sh` — Original traffic orchestrator
- `scripts/sdr_cli.py` — CLI tool with traffic subcommands

---

*Plan created: 2026-04-28*
*Test execution: 2026-04-28 to 2026-04-29*
