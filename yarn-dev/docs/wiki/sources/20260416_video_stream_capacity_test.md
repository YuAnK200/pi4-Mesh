---
title: "Video Stream Capacity Test Plan"
type: source
tags: [plan, video, capacity, mesh, 7-drone, 21Mbps]
sources: [raw/plans/20260416_video_stream_capacity_test.md]
updated: 2026-04-22
---

# Video Stream Capacity Test Plan — Summary

Multi-drone (7 units) streaming 1080p 30fps video simultaneously to a single ground station. Verify if BATMAN mesh network can sustain **21 Mbps aggregated traffic** (7 × 3 Mbps per stream).

## Test Overview

| Parameter | Value |
|-----------|-------|
| Sending nodes | 7 |
| Per-stream spec | 1080p 30fps → **3 Mbps UDP** |
| Aggregate traffic | 7 × 3 = **21 Mbps** |
| Network layer | batman-adv (bat0), 10.0.0.x/24 |
| Test structure | Two phases: iperf2 UDP capacity → ffmpeg RTP video quality |
| Actual adoption | **720p 30fps** (due to RPi CPU limitation) |

**Key finding**: Due to RPi CPU limits, 1080p 30fps encoding unstable, switched to **720p 30fps** (3 Mbps/stream) for 7-stream concurrent testing.

## Node Configuration

| Node | SSH IP | Batman IP | Role |
|------|--------|-----------|------|
| drone-150 | 10.101.129.150 | 10.0.0.150 | Sender |
| drone-151 | 10.101.129.151 | 10.0.0.151 | Sender |
| drone-152 | 10.101.129.152 | 10.0.0.152 | Sender |
| drone-153 | 10.101.129.153 | 10.0.0.153 | Sender |
| drone-154 | 10.101.129.154 | 10.0.0.154 | Sender |
| drone-155 | 10.101.129.155 | 10.0.0.155 | Sender |
| drone-156 | 10.101.129.156 | 10.0.0.156 | Sender |
| drone-157 | 10.101.129.157 | 10.0.0.157 | **Receiver (fixed)** |

## Test Framework - Two Phases

```
Phase 1: iperf2 UDP Capacity Test
  ├─ Question: Can mesh sustain this traffic?
  ├─ Tool: iperf2 (bandwidth, jitter, loss, no video semantics)
  └─ Result: pass → Phase 2 / fail → tune mesh

Phase 2: ffmpeg RTP + RTCP Video Quality Test
  ├─ Question: After capacity confirmed, how is H.264 stream quality?
  ├─ Tool: ffmpeg (sender) + ffplay/GStreamer (receiver) + RTCP Reports
  └─ Prerequisite: Phase 1 must all pass
```

**Why not use ffmpeg directly?**  
ffmpeg reflects real video quality, but if mesh bandwidth insufficient, dropped frames/stalling cause unclear. iperf2 establishes baseline first.

## Phase 1 Results (iperf2 UDP)

| Test | Target | Actual | Loss avg | Jitter avg | CPU | Result |
|------|--------|--------|----------|------------|-----------|--------|
| Pre-flight (7×1M) | 7 Mbps | 7.35 Mbps | 0% | — | — | ✅ |
| 1 (1-route) | 3 Mbps | 3.15 Mbps | 0% | 0.00 ms | — | ✅ |
| 2 (3-route) | 9 Mbps | 9.44 Mbps | 0% | 0.47 ms | — | ✅ |
| 3 (7-route) | 21 Mbps | 22.02 Mbps | 0.004% | 1.57 ms | 2% | ✅ |
| 4-A (7-route) | 35 Mbps | 36.46 Mbps | 0.475% | 2.34 ms | 95% | ⚠️ |
| 4-B (7-route) | 56 Mbps | 58.57 Mbps | 0.244% | 1.92 ms | 95% | ✅ |
| 4-C (7-route) | 84 Mbps | 29.84 Mbps | 14.51% | 5.13 ms | 95% | ❌ |

**Phase 1 Conclusion**:
- Practical limit: **~56-60 Mbps** (7 × 8 Mbps, corresponding to 4K 30fps)
- 84 Mbps causes network collapse, actual received only 35%, 3 nodes (150/153/154) lost >19%
- **Final recommendation**: Use **720p 30fps** (21 Mbps total) for formal testing.

## Phase 2: Video Quality Test

### Tools Comparison

| Role | Tool | Direction |
|------|------|---------|
| Sender (7 streams) | `ffmpeg` | Read test video, encode H.264, send RTP |
| Receiver | `ffmpeg -i rtp://...` or `vlc` | Decode, with RTCP stats output |
| RTCP monitoring | ffmpeg `-stats` + SR/RR log | Output jitter, loss, RTT per second |

### Key Test Results

| Round | Resolution | Sender fps | Receiver fps | TX dropped | Result |
|-------|------------|-----------|--------------|-----------|--------|
| Baseline (no tuning) | 720p | ~12 fps | — | — | ❌ TX queue overflow |
| Round 1 (txqueuelen=5000) | 720p | **30 fps** | **30 fps** | ~1000-8000 pkt/s | ✅ |
| Round 1 (1080p) | 1080p | 30 fps | 30 fps | ~1200-8300 pkt/s | ✅ |

**Tuning method**: `sudo ip link set bat0 txqueuelen 5000` + `echo 4194304 | sudo tee /proc/sys/net/core/wmem_max`

## Acceptance Criteria

| Metric | Pass | Warning | Fail |
|--------|------|---------|--------|
| RTCP fraction_lost | < 0.01 (1%) | — | > 1% |
| RTCP jitter | < 900 ticks (10ms @90kHz) | — | > 900 ticks |
| Visual check | No artifacts, no stall | — | Visible artifacts |
| Decode latency | < 200ms | — | > 200ms |

## Related Documents

- [[VIDEO_STREAMING_TEST_PLAN]] — Single-path video streaming test plan
- [[VIDEO_STREAMING_TEST_RESULTS]] — Video streaming test results
- [[20260320_video_streaming_test_plan]] — Another video test plan (with RTCP RTT)
- [[multicast_test_report]] — Multicast throughput baseline data
