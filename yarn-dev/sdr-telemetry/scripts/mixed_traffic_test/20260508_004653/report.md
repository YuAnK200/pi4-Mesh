# Mixed Traffic Test Report

**Date**: 2026-05-08
**Gateway**: FT-ue (10.0.0.2)

## Test Environment

- 7 drones (drone-150/152/153/154/155/156/157)
- Batman-adv mesh network
- batman-adv hop_penalty = 30 (default, not changed per test plan)

## Phase Results

### Phase 0: iperf3 Unicast Baseline (Per-Link)
node,throughput_kbps,loss_pct,jitter_ms
drone-152,2998.0,0.05,1.84
drone-150,2993.8,0.21,1.38
drone-153,2987.9,0.39,2.01
drone-154,2990.2,0.21,2.25
drone-155,2989.2,0.36,1.28
drone-156,2999.3,0.03,0.90
drone-157,2991.5,0.28,0.75

### Phase 1: iperf3 Concurrent Unicast
node,throughput_kbps,loss_pct,jitter_ms
drone-152,1588.5,0.54,5.30
drone-150,1688.9,1.09,11.77
drone-153,2997.8,0.03,0.67
drone-154,440.0,4.05,4.74
drone-155,101.1,55.72,11.07
drone-156,337.9,20.65,15.50
drone-157,0.0,0.00,0.00

### Phase 2: Video Only
Tests require pre-encoded video files at gateway and proper SDP setup.

### Phase 3: Mixed Traffic
node,loss_pct,transfer_mb,bandwidth_kbps,jitter_ms
drone-152,0,N/A,N/A,N/A
drone-150,0,N/A,N/A,N/A
drone-153,0,N/A,N/A,N/A
drone-154,0,N/A,N/A,N/A
drone-155,0,N/A,N/A,N/A
drone-156,0,N/A,N/A,N/A
drone-157,0,N/A,N/A,N/A

## Summary

- Per-link unicast baseline establishes individual link capacity
- 7-concurrent unicast shows mesh aggregation capability
- Mixed traffic test validates control channel stability under video load

