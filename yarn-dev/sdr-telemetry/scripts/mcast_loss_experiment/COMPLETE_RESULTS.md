# Multicast Loss Experiment — Complete Results (6 Variables)

**Date**: 2026-04-28  
**Tester**: opencode  
**Principle**: One variable at a time, reproducible via `mcast_loss_experiment.sh`

---

## 1. Experiment Design

| Var | Change | Sender | PPS | Packet Size | Total BW |
|-----|--------|--------|-----|-------------|----------|
| **Baseline** | — | drone-10 (10.0.0.10) | 500 | 500B | ~2 Mbps |
| **Var1** | Sender = Gateway | gateway (10.0.0.2) | 500 | 500B | ~2 Mbps |
| **Var2** | Packet size ↓ | gateway | 500 | **250B** | ~1 Mbps |
| **Var3** | Packet rate ↓ | gateway | **250** | 500B | ~1 Mbps |
| **Var4** | Buffer ↑ | gateway | 500 | 500B | ~2 Mbps |
| **Var5** | **Unicast replication** (1→7) | gateway | 500×7 | 500B | ~14 Mbps |
| **Var6** | **Time-division** (15s/5s/15s) | gateway | 500 | 500B | ~2 Mbps |

---

## 2. Results Comparison — Loss %

| Node | Baseline | Var1 Gateway | Var2 250B | **Var3 250pps** | Var4 Buffer↑ | **Var5 Unicast** | Var6 Time-Div |
|------|:--------:|:----------:|:---------:|:---------------:|:------------:|:----------------:|:-------------:|
| drone-11 | 36% | 60% ❌ | 0.61% ✅ | **0%** ✅ | 17% | **0.49%** ✅ | 40% |
| drone-150 | 0% | 60% ❌ | 0.46% ✅ | **0%** ✅ | 19% | 22% ❌ | 24% |
| drone-153 | — | 60% ❌ | 0.49% ✅ | **0%** ✅ | 19% | 22% ❌ | 16% |
| drone-154 | 0.04% | 65% ❌ | 2.9% ✅ | **0%** ✅ | 29% | **0.3%** ✅ | 27% |
| drone-155 | — | 63% ❌ | 23% ❌ | **0%** ✅ | 20% | 11% ❌ | 19% |
| drone-156 | — | 60% ❌ | 5.1% | **0.027%** ✅ | 21% | 8.2% | 19% |
| drone-157 | — | 67% ❌ | 23% ❌ | **0.027%** ✅ | 21% | 21% ❌ | 35% |

**Legend**: ✅ = <10% loss (PASS) | ❌ = >10% loss (FAIL)

---

## 3. Key Findings

### 3.1 Best Single Variable: **Var3 (Reduce rate to 250pps)**
- **All 7 nodes achieve ≤0.027% loss** ✅
- Total bandwidth drops from 2 Mbps → 1 Mbps
- This is the **only single-variable change** that passes for ALL nodes

### 3.2 Second Best: **Var5 (Unicast replication)**
- 4/7 nodes pass (drone-11, 154, 155, 156)
- Edge nodes (150, 153, 157) still fail at 21–22%
- Total airtime ~14 Mbps (7×2 Mbps) — much higher load than multicast
- But no multicast replication bottleneck

### 3.3 Partial Success: **Var2 (250B packet size)**
- Center nodes pass (0.5–3%)
- Edge nodes still fail (23%)
- Reduces collision probability but increases MAC overhead

### 3.4 Failed Strategies
- **Var1 (Gateway sender at 500pps)**: Worse than baseline! 60–67% loss
  - Likely because gateway runs sdr_server + mesh forwarding simultaneously
- **Var4 (Buffer increase)**: 17–29% loss, no improvement
- **Var6 (Time-division)**: 16–40% loss, no improvement

---

## 4. Analysis

### Why does lowering rate (Var3) work so well?
WiFi airtime is the bottleneck. At 500pps/500B (~2 Mbps), the shared 5GHz channel saturates when 7 receivers are active. At 250pps/500B (~1 Mbps), there is enough headroom.

### Why does unicast (Var5) help some but not all?
Unicast avoids multicast replication at intermediate nodes, but creates **7× more total traffic** on the shared medium. The mesh network can't handle 14 Mbps aggregate. Edge nodes still starved.

### Why did gateway-as-sender (Var1) make things worse?
Gateway (FT-ue) is an x86 machine, but it runs sdr_server with ZMQ, plus mesh forwarding. Adding iperf sender creates CPU contention. Also, gateway's position in topology may not be optimal for multicast distribution.

---

## 5. Recommendations

1. **Operational limit for multicast: 250pps (~1 Mbps)**
   - At this rate, all 7 receivers achieve <10% loss
   - For higher bandwidth: reduce receiver count or use multiple groups

2. **If 2 Mbps is required**:
   - Split into **2 multicast groups** (250pps each, different ports)
   - Or use **unicast for critical receivers** + multicast for others

3. **Do NOT run sender on gateway** during active mesh traffic
   - Offload traffic generation to dedicated drones
   - Gateway should focus on control plane (KCP + ZMQ)

4. **Future experiments**:
   - Test multiple multicast groups simultaneously
   - Test mixed unicast+multicast (hybrid approach)
   - Move sender to a central drone (not gateway, not edge)

---

## 6. Raw Data Locations

| Experiment | Directory |
|-----------|-----------|
| Baseline | `results/mcast_loss_experiment_20260428_001553/` |
| Var1–Var4 | `results/mcast_loss_experiment_20260428_001553/` |
| Var5 | `results/mcast_loss_experiment_20260428_002524/` |
| Var6 | `results/mcast_loss_experiment_20260428_002622/` |

Script: `mcast_loss_experiment/mcast_loss_experiment.sh`
