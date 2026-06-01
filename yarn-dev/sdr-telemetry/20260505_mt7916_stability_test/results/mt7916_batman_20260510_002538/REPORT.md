# MT7916 Batman-adv Stability Test Report

**Test Date**: $(basename "$RESULTS_DIR" | sed 's/^mt7916_batman_//')
**DUT**: drone-5 (10.101.129.5) <-> drone-16 (10.101.129.16)
**Interface**: bat0 (MT7916, channel 36, 802.11s mesh)
**Kernel**: 6.8.0-1052-raspi
**batman-adv**: 2024.0

---

## Executive Summary

| Metric | Result | Pass/Fail |
|--------|--------|-----------|
| 80MHz Throughput | TBD Mbps | (≥600 Mbps) |
| 40MHz Throughput | TBD Mbps | (≥350 Mbps) |
| 20MHz Throughput | TBD Mbps | (≥15 Mbps) |
| Ping Avg Latency | TBD ms | (<3 ms) |
| Ping Loss | TBD % | (<0.5%) |
| Restart Recovery (avg) | TBD s | (<10 s) |
| Multi-Stream scaling | TBD | (≥3.5×) |
| UDP loss @800Mbps | TBD % | (<2%) |
| Long-run stability | TBD | (no crash) |


## 1. Baseline Throughput (TC-01)
```
20MHz  TCP  14.9  Mbps
40MHz  TCP  70.6  Mbps
80MHz  TCP  678   Mbps
```

## 2. Ping Stability (TC-02)
```
Direction  Min                      Avg  Max  Loss%
5->16      0.413/0.514/8.254/0.302            
16->5      0.413/0.521/3.592/0.209            
```

## 3. Restart Recovery (TC-03)
Average: 15.9s, Min: 14s, Max: 18s

| Cycle | Time (s) | Status |
|-------|----------|--------|
| 1 | 14 | OK |
| 2 | 17 | OK |
| 3 | 16 | OK |
| 4 | 18 | OK |
| 5 | 14 | OK |
| 6 | 18 | OK |
| 7 | 14 | OK |
| 8 | 17 | OK |
| 9 | 14 | OK |
| 10 | 17 | OK |

## 4. Bandwidth Switching (TC-04)
```
Cycle  Bandwidth  Throughput_Mbps  ESTAB_Time_s
1      20         14.8             1
1      40         79.0             1
1      80         704              1
1      40         392              1
2      20         14.8             1
2      40         79.3             1
2      80         701              1
2      40         392              1
3      20         14.9             1
3      40         79.0             1
3      80         703              1
3      40         392              1
```

## 5. Multi-Stream (TC-05)
```
Streams  Throughput_Mbps
1        683
2        346
4        414
8        492
```

## 6. UDP Stress (TC-06)
```
Bandwidth  Target_Mbps  Actual_Mbps  Loss_pct      Jitter_ms
200        200          0.026        30/509497     
500        500          0.036        772/1273747   
800        534          0.092        1825/1361892  
```

## 7. Long-run Test (TC-07)
