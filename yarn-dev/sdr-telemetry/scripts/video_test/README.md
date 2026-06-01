# Video Latency & RTT Measurement

This directory contains scripts for measuring video transmission latency and Round-Trip Time (RTT) using GStreamer's `rtpbin` with RTCP feedback.

## Status: Working ✓

- RTCP bidirectional communication working
- RTT calculation validated with tshark capture
- Results match ping measurements

See [TEST_LOG.md](./TEST_LOG.md) for detailed test history and results.

---

## File Inventory

### ✅ Useful Scripts

| File | Description | Status |
|------|-------------|--------|
| `TEST_LOG.md` | Test results and documentation | ✅ Working |
| `rtcp_rtt_from_capture.py` | Calculate RTT from tshark pcap capture | ✅ Working |
| `tx_video_rtt.py` | TX script with GStreamer Python | ⚠️ Needs python3-gst-1.0 |
| `rx_video_rtt.py` | RX script with GStreamer Python | ⚠️ Needs python3-gst-1.0 |
| `mesh_latency_test.py` | Multi-hop UDP latency test | ✅ Working |

### ⚠️ Deprecated / Not Related

| File | Reason |
|------|---------|
| `check_rtcp_rr.py` | Old version, superseded |
| `mesh_rtcp_test.py` | Incomplete, not working |
| `multihop_latency.py` | Duplicate of mesh_latency_test.py |
| `simple_rtcp_test.py` | Old implementation |
| `rtcp_rtt_calculator.py` | Development version |
| `install_deps.sh` | May be outdated |
| `signaling_server.py` | Not related to RTCP latency |
| `rtsp_server_rtcp.py` | Not directly related |
| `webrtc_tx.py` | Not related |
| `README.md` | This file (to be replaced) |

---

## Quick Start: RTCP RTT Measurement

### Method: tshark Capture + Analysis (Recommended)

1. **On TX (sending drone):**
```bash
# Start packet capture
sudo tshark -i any -w /tmp/rtcp.pcap 'port 5001' &

# Run TX pipeline
gst-launch-1.0 -e rtpbin name=rtpbin latency=50 \
  filesrc location=/tmp/test_720p_3min.mp4 ! decodebin ! videorate ! \
  video/x-raw,framerate=30/1 ! videoconvert ! \
  x264enc tune=zerolatency speed-preset=ultrafast bitrate=2000 ! \
  rtph264pay pt=96 ! rtpbin.send_rtp_sink_0 \
  rtpbin.send_rtp_src_0 ! udpsink host=<RX_IP> port=5000 \
  rtpbin.send_rtcp_src_0 ! udpsink host=<RX_IP> port=5001 sync=false async=false \
  udpsrc port=5001 ! rtpbin.recv_rtcp_sink_0
```

2. **On RX (receiving drone):**
```bash
gst-launch-1.0 -e rtpbin name=rtpbin latency=50 \
  udpsrc port=5000 caps='application/x-rtp,media=video,clock-rate=90000,encoding-name=H264' ! \
  rtpbin.recv_rtp_sink_0 rtpbin. ! rtph264depay ! h264parse ! avdec_h264 ! \
  videoconvert ! fakesink sync=false \
  udpsrc port=5001 ! rtpbin.recv_rtcp_sink_0 \
  rtpbin.send_rtcp_src_0 ! udpsink host=<TX_IP> port=5001 sync=false async=false
```

3. **Stop capture** (after 30-60 seconds):
```bash
# On TX
sudo killall tshark

# Analyze
python3 rtcp_rtt_from_capture.py /tmp/rtcp.pcap
```

### RTT Calculation Formula
```
RTT = (RR_receive_time - SR_send_time) - DLSR
```

Where:
- SR = Sender Report (sent by TX)
- RR = Receiver Report (sent by RX)
- DLSR = Delay since Last SR (in 1/65536 second units)

---

## Prerequisites

- GStreamer 1.0 (`gst-launch-1.0`)
- tshark (for packet capture)
- Python 3 (for analysis scripts)
- Test video file: `/tmp/test_720p_3min.mp4`

---

## Test Results

### Ethernet (drone-10 → drone-16)
- **RTCP RTT: 0.43-0.52ms**
- Ping RTT: 0.45ms ✓ (validated)

### Mesh Multi-hop (drone-15 source)
| Hops | Path | Avg RTT | Max RTT |
|------|------|---------|---------|
| 1 | 15 → 11 | 3.31ms | 7.41ms |
| 2 | 15 → 16 | 4.43ms | 8.26ms |
| 3 | 15 → 5 | 9.15ms | 15.33ms |
| 4 | 15 → 10 | 13.53ms | 19.14ms |

All tests **pass** the <200ms target requirement.

---

## Key Discoveries

1. **RTCP requires bidirectional same port**: Both TX and RX must use the same RTCP port (e.g., 5001) for RR report blocks to be generated.

2. **LSR/DLSR in RR**: Valid LSR and DLSR values are needed for RTT calculation.

3. **DLSR variation**: DLSR varies widely (24ms to 5+ seconds) due to RTCP interval timing - this is normal.

4. **Alternative: ping/UDP**: For simple network latency testing, `ping` or UDP echo provides reliable measurements.
