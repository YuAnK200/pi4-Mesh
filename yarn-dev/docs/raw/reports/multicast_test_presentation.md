# Batman-Adv Multicast Performance Test
## SDR Telemetry - 2026-03-20

---

## Test Configuration

- **Sender**: drone-15 (10.0.0.15)
- **Receivers**: drone-11, drone-16, drone-5, drone-10
- **Multicast Address**: 224.0.0.1
- **Protocol**: UDP
- **Duration**: 30 seconds per test
- **Iterations**: 10 times per parameter
- **Total Tests**: 16 parameter combinations × 10 iterations = 160 tests

---

## Network Topology

```
                     ┌─────────────┐
                     │   local     │
                     │ 10.0.0.87  │
                     └─────────────┘
                          ▲ vxlan
                          │
┌──────────┐        ┌──────────┐        ┌──────────┐        ┌──────────┐        ┌──────────┐
│ drone-16 │───────▶│ drone-5  │───────▶│ drone-10 │───────▶│ drone-11 │───────▶│ drone-15 │
│10.0.0.16│ wlan0  │10.0.0.5 │ wlan0  │10.0.0.10│ wlan0  │10.0.0.11│ wlan1  │10.0.0.15│
└──────────┘        └──────────┘        └──────────┘        └──────────┘        └──────────┘

Path: drone-15 → drone-11 → drone-16 → drone-5 → drone-10 (4 hops)
```

---

## MTU Discovery

- **WiFi MTU**: 1500 bytes
- **Max safe UDP payload**: 1472 bytes (tested with `ping -M do -s 1472`)
- **Problem**: Packets > 1472 bytes get fragmented and cause severe packet loss

---

## Throughput Results

![Throughput](multicast_throughput.png)

---

## Loss Results

![Loss](multicast_loss.png)

---

## Jitter Results

![Jitter](multicast_jitter.png)

---

## Key Findings

### Safe Operating Range
| Packet Size | Max Rate | Expected Loss |
|-------------|----------|---------------|
| 500B | ≤2000 pps | 0% |
| 1000B | ≤2000 pps | 0% |
| 500B | 4000 pps | ~33% |
| 1000B | 4000 pps | ~57% |
| 1400B | >100 pps | >40% |

---

## Bandwidth Limits

- **Max stable throughput**: ~16 Mbps (1000B @ 2000 pps)
- **500B @ 4000 pps**: 9.94 Mbps (32.6% loss)
- **1000B @ 2000 pps**: 16.00 Mbps (0% loss)

---

## Recommendations

| Scenario | Size | Rate | Expected Loss |
|----------|------|------|---------------|
| Stable control | 500B | ≤500pps | 0% |
| Standard transmission | 1000B | ≤2000pps | 0% |
| High-frequency | 500B | 4000pps | ~30% |
| AVOID | 1400B | >100pps | >40% |

---

## Jitter Characteristics

- **Low load**: < 0.1 ms (excellent)
- **High load**: 1-3 ms
- **1400B at high load**: Significant jitter increase

---

## Conclusion

1. ✅ Multicast works reliably up to 2000 pps with ≤1000B packets
2. ⚠️ 4000 pps causes 30-60% packet loss
3. ⚠️ Avoid packets >1000B at high rates
4. 📈 Maximum stable throughput: ~16 Mbps

---

## Appendix: Raw Data

Full CSV data: `sdr-telemetry/scripts/results/multicast_20260320_132219/results_summary.csv`

---

## Questions?

