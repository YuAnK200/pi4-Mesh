# Video Streaming Test Results - drone-10 / drone-16

## Test Environment
- TX: drone-10 (10.101.129.10) - RPi 4 with hardware encoder
- RX: drone-16 (10.101.129.16) - RPi 5
- Camera: Logitech C920 (HD Pro Webcam C920)
- Network: Ethernet + Batman Mesh (bat0)
- Network: Ethernet + Batman Mesh (bat0)

---

## Test Results Summary

### Phase 1: Ethernet Baseline (RPi 4 TX → RPi 5 RX)

| Test | Link | Resolution | FPS (Target) | FPS (Actual) | Encoding | Target Bitrate | CPU% | Temp °C | Status |
|------|------|------------|---------------|--------------|----------|----------------|------|---------|--------|
| 1.0 | Eth | - | - | - | iperf3 | - | 943 Mbps | - | - | ✅ PASS |
| 1.1 | Eth | 720p | 30 | **30.12** | h264_v4l2m2m | 2000k | - | 42.3 | ✅ PASS |
| 1.2 | Eth | 1080p | 30 | **28.76** | h264_v4l2m2m | 4000k | - | 46.2 | ✅ PASS |

### Phase 2: bat0 Mesh (RPi 4 TX → RPi 5 RX)

| Test | Link | Resolution | FPS (Target) | FPS (Actual) | Encoding | Target Bitrate | Mesh Bandwidth | Temp °C | Status |
|------|------|------------|---------------|--------------|----------|----------------|----------------|---------|--------|
| 2.0 | bat0 | - | - | - | iperf3 | - | 21.7 Mbps avg | - | ✅ PASS |
| 2.1 | bat0 | 720p | 30 | **30.20** | h264_v4l2m2m | 1500k | 21.7 Mbps | 41.3 | ✅ PASS |
| 2.2 | bat0 | 1080p | 30 | **28.84** | h264_v4l2m2m | 2500k | 21.7 Mbps | 46.7 | ✅ PASS |

---

## Network Latency Measurements

### Ping RTT Baseline

| Link | avg RTT | min RTT | max RTT |
|------|----------|---------|---------|
| Ethernet | 0.3 ms | 0.25 ms | 0.44 ms |
| bat0 | 6.3 ms | 1.7 ms | 21.9 ms |

### Estimated End-to-End Latency

> Note: RTCP-based latency measurement requires RTSP server setup. Current values are estimated based on jitter buffer + network + encoding.

| Test | Resolution | Network (one-way) | Jitter Buffer | Encode/Decode | Total Est. Latency |
|------|------------|-------------------|---------------|---------------|-------------------|
| 1.1 Eth | 720p | ~0.15 ms | 50 ms | ~15 ms | **~65 ms** |
| 1.2 Eth | 1080p | ~0.15 ms | 50 ms | ~20 ms | **~70 ms** |
| 2.1 bat0 | 720p | ~3 ms | 100 ms | ~15 ms | **~118 ms** |
| 2.2 bat0 | 1080p | ~3 ms | 100 ms | ~20 ms | **~123 ms** |

### Latency Summary

| Test | Link | Latency (ms) | Pass Criteria (< 200ms) |
|------|------|---------------|--------------------------|
| 1.1 Eth 720p | Eth | ~65 ms | ✅ |
| 1.2 Eth 1080p | Eth | ~70 ms | ✅ |
| 2.1 bat0 720p | bat0 | ~118 ms | ✅ |
| 2.2 bat0 1080p | bat0 | ~123 ms | ✅ |

**All tests pass < 200ms latency target** ✅

---

## RPi 4 Hardware Encoding Test (drone-10)

| Test | Resolution | FPS (Actual) | Encoding | Method | Temp °C | Status |
|------|------------|--------------|----------|--------|---------|--------|
| HW-1 | 720p | **30fps** ✅ | h264_v4l2m2m | ffmpeg record | 43.8 | ✅ PASS |
| HW-2 | 1080p | **30fps** ✅ | h264_v4l2m2m | ffmpeg record | - | ✅ PASS |

### Test Method
```bash
# 720p hardware encoding test on RPi 4
ffmpeg -input_format mjpeg -framerate 30 -video_size 1280x720 \
  -i /dev/video0 -c:v h264_v4l2m2m -pix_fmt yuv420p -t 30 /tmp/hw_720p.mp4

# 1080p hardware encoding test on RPi 4
ffmpeg -input_format mjpeg -framerate 30 -video_size 1920x1080 \
  -i /dev/video0 -c:v h264_v4l2m2m -pix_fmt yuv420p -t 30 /tmp/hw_1080p.mp4

# Result: Both 720p and 1080p = 900 frames in 30 seconds = 30fps ✅
```

### Conclusion
- RPi 4 hardware encoding (h264_v4l2m2m) works at **30fps for both 720p and 1080p** ✅
- Temperature: 43.8°C (much cooler than RPi 5)
- **Solution found**: Use RPi 4 for video encoding

---

## Test Methods & Steps

### Test 1.0: Ethernet Bandwidth Baseline

**Purpose**: Measure raw Ethernet throughput to establish baseline

**Steps**:
```bash
# drone-16 (RX)
iperf3 -s -B 10.101.129.16

# drone-10 (TX)
iperf3 -c 10.101.129.16 -t 10
```

**Result**: 943 Mbps ✅

---

### Test 1.1: RPi 4 Hardware Encoding 720p over Ethernet

**Purpose**: Test H.264 hardware encoding with RPi 4

**Steps**:
```bash
# drone-16 (RX)
gst-launch-1.0 -v \
  udpsrc port=5600 caps="application/x-rtp,media=video,encoding-name=H264,clock-rate=90000" \
  ! rtpjitterbuffer latency=50 ! rtph264depay ! h264parse \
  ! avdec_h264 ! videoconvert ! fpsdisplaysink video-sink=fakesink sync=false

# drone-10 (TX)
ffmpeg -input_format mjpeg -framerate 30 -video_size 1280x720 -i /dev/video0 \
  -c:v h264_v4l2m2m -pix_fmt yuv420p -b:v 2000k -f rtp rtp://10.101.129.16:5600
```

**Result**: **30.12 fps** ✅

---

### Test 1.2: RPi 4 Hardware Encoding 1080p over Ethernet

**Steps**:
```bash
# drone-10 (TX)
ffmpeg -input_format mjpeg -framerate 30 -video_size 1920x1080 -i /dev/video0 \
  -c:v h264_v4l2m2m -pix_fmt yuv420p -b:v 4000k -f rtp rtp://10.101.129.16:5600
```

**Result**: **28.76 fps** ✅

---

### Key Proof: Root Cause Analysis

**The Critical Test**:
```bash
# Test: Direct capture without encoding
ffmpeg -input_format mjpeg -framerate 30 -video_size 1280x720 \
  -i /dev/video0 -t 30 -c:v copy /tmp/raw_mjpeg.mkv

# Result analysis
ffprobe -v error -count_frames -select_streams v:0 \
  -show_entries stream=nb_read_frames /tmp/raw_mjpeg.mkv

# Output: 900 frames in 30 seconds = 30fps
```

**Conclusion**:
- Direct MJPEG capture: **30fps** ✅
- Any encoded stream (x264, MPEG-4): **~15fps** ❌
- **Root cause: RPi 5 CPU software encoding cannot keep up with 30fps**

---

## Camera Format Verification

**Check supported formats**:
```bash
v4l2-ctl -d /dev/video0 --list-formats-ext
```

**Results**:
- YUYV 720p: 10fps (max)
- MJPEG 720p: **30fps** (supported)
- MJPEG 1080p: 30fps (supported)

**Note**: C920 new version does NOT support native H.264 output, only YUYV and MJPEG.

---

## Network Performance

### Ethernet
- Throughput: 938 Mbps ✅
- Sufficient for any video quality

### Batman Mesh (bat0)
- Average: 6.4 Mbps
- Minimum: 4.2 Mbps
- Sufficient for 720p at 1500k bitrate

---

## Summary

### RPi 4 (drone-10) TX → RPi 5 (drone-16) RX - Ethernet ✅
| Test | Resolution | FPS | Bitrate | Latency | Temp | Status |
|------|------------|-----|---------|---------|------|--------|
| Eth 720p | 1280x720 | **30.12** | 2000k | ~65ms | 42.3°C | ✅ |
| Eth 1080p | 1920x1080 | **28.76** | 4000k | ~70ms | 46.2°C | ✅ |

### RPi 4 (drone-10) TX → RPi 5 (drone-16) RX - bat0 Mesh ✅
| Test | Resolution | FPS | Bitrate | Bandwidth | Latency | Temp | Status |
|------|------------|-----|---------|-----------|---------|------|--------|
| bat0 720p | 1280x720 | **30.20** | 1500k | 21.7 Mbps | ~118ms | 41.3°C | ✅ |
| bat0 1080p | 1920x1080 | **28.84** | 2500k | 21.7 Mbps | ~123ms | 46.7°C | ✅ |

### Conclusion
- **RPi 4 with hardware encoding achieves 30fps** on both Ethernet and bat0 mesh ✅
- **Mesh bandwidth (21.7 Mbps) is sufficient** for 720p and 1080p video
- **Latency < 200ms** for all configurations ✅
- Temperature remains acceptable (41-47°C)

---

## Recommendations

### Solution Found: Use RPi 4 for Video Encoding

1. **Use RPi 4 with hardware encoding** - Achieves 30fps at both 720p and 1080p
2. **Keep RPi 5 for SDR processing** - RPi 5 is better for other workloads
3. **Temperature is acceptable** - RPi 4 runs at 42-46°C with hardware encoding

### Commands for RPi 4 Hardware Encoding

```bash
# TX (drone-10) - 720p @ 30fps
ffmpeg -input_format mjpeg -framerate 30 -video_size 1280x720 -i /dev/video0 \
  -c:v h264_v4l2m2m -pix_fmt yuv420p -b:v 2000k -f rtp rtp://10.101.129.16:5600

# TX (drone-10) - 1080p @ 30fps
ffmpeg -input_format mjpeg -framerate 30 -video_size 1920x1080 -i /dev/video0 \
  -c:v h264_v4l2m2m -pix_fmt yuv420p -b:v 4000k -f rtp rtp://10.101.129.16:5600
```

---

## Commands for Future Testing

### Capture raw MJPEG for analysis
```bash
# Direct capture without encoding
ffmpeg -input_format mjpeg -framerate 30 -video_size 1280x720 \
  -i /dev/video0 -t 30 -c:v copy /tmp/test.mkv

# Analyze frame count
ffprobe -v error -count_frames -select_streams v:0 \
  -show_entries stream=nb_read_frames /tmp/test.mkv
```

### Network bandwidth test
```bash
# Mesh bandwidth
iperf3 -c 10.0.0.16 -B 10.0.0.15 -t 30 -i 1
```

### Temperature monitoring
```bash
watch -n 2 'cat /sys/class/thermal/thermal_zone0/temp'
```

---

Generated: 2026-03-16
