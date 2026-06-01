# Video RTT Testing Log

## 2026-03-20

### RTCP RTT Test (Ethernet - drone-10 to drone-16)

**Test Method**:
1. On TX: `sudo tshark -i any -w /tmp/rtcp.pcap 'port 5001'`
2. Run TX and RX pipelines
3. Stop capture
4. Analyze with tshark

**TX Pipeline**:
```bash
gst-launch-1.0 -e rtpbin name=rtpbin latency=50 \
  filesrc location=/tmp/test_720p_3min.mp4 ! decodebin ! videorate ! \
  video/x-raw,framerate=30/1 ! videoconvert ! \
  x264enc tune=zerolatency speed-preset=ultrafast bitrate=2000 ! \
  rtph264pay pt=96 ! rtpbin.send_rtp_sink_0 \
  rtpbin.send_rtp_src_0 ! udpsink host=10.101.129.16 port=5000 \
  rtpbin.send_rtcp_src_0 ! udpsink host=10.101.129.16 port=5001 sync=false async=false \
  udpsrc port=5001 ! rtpbin.recv_rtcp_sink_0
```

**RX Pipeline**:
```bash
gst-launch-1.0 -e rtpbin name=rtpbin latency=50 \
  udpsrc port=5000 caps='application/x-rtp,media=video,clock-rate=90000,encoding-name=H264' ! \
  rtpbin.recv_rtp_sink_0 rtpbin. ! rtph264depay ! h264parse ! avdec_h264 ! \
  videoconvert ! fakesink sync=false \
  udpsrc port=5001 ! rtpbin.recv_rtcp_sink_0 \
  rtpbin.send_rtcp_src_0 ! udpsink host=10.101.129.10 port=5001 sync=false async=false
```

**Raw Capture Data**:

SR packets (TX -> RX):
```
Time(s)  NTP_MSW
0.000000000   3982985922
3.332065723   3982985925
6.467469546   3982985929
11.231960478  3982985933
14.546283391  3982985937
17.406012398  3982985940
22.832936731  3982985945
28.025537182  3982985950
```

RR packets (RX -> TX):
```
Time(s)  LSR       DLSR
0.434437294  2328009250  28437
5.747790249  2328227633  158289
11.625209281 2328745357  25750
16.940508380 2328962552  156886
20.681378383 2329149982  214630
26.758277192 2329505638  257229
```

**RTT Calculation**:
- Formula: `RTT = (RR_receive_time - SR_send_time) - DLSR`
- DLSR unit: 1/65536 seconds

**Calculated RTT**:
```
Sample 1:
  SR sent at: 0.0s
  RR received at: 0.434437294s
  DLSR: 0.433914s
  RTT = (0.434437294 - 0.0) - 0.433914 = 0.52ms

Sample 2:
  SR sent at: 3.332065723s
  RR received at: 5.747790249s  
  DLSR: 2.415298s
  RTT = (5.747790249 - 3.332065723) - 2.415298 = 0.43ms
```

**Result**: RTT = **0.43-0.52ms** (Ethernet direct)

**Verification**: This matches ping result (0.45ms) ✓

---

## 2026-03-19

### Multi-hop Mesh Latency Test (ping)

Testing from drone-15 across mesh topology: 15 -> 11 -> 16 -> 5 -> 10

| Hops | Path | Avg RTT | Max RTT | Result |
|------|------|---------|---------|--------|
| 1 | 15 → 11 | **3.31ms** | 7.41ms | ✓ PASS |
| 2 | 15 → 16 | **4.43ms** | 8.26ms | ✓ PASS |
| 3 | 15 → 5 | **9.15ms** | 15.33ms | ✓ PASS |
| 4 | 15 → 10 | **13.53ms** | 19.14ms | ✓ PASS |

**Conclusion**: All hop counts are well under 200ms target. Latency scales roughly 3-4ms per hop.

---

### UDP Latency Test (Ethernet)

| Network | Avg Latency | Max Latency |
|---------|-------------|-------------|
| Ethernet (eth0) | 0.45ms | 0.52ms |
| Mesh (bat0) | 5.96ms | 11.46ms |

---

### RTCP Test Status - RESOLVED

**Problem**: GStreamer rtpbin does NOT generate RTCP RR with report blocks.

**Root Cause**: 
- RTCP 需要雙向連接才能產生 report blocks
- 必須在兩端使用**相同的 RTCP port** (如都用 port 5001)

**Solution** (2026-03-20):
- 兩端都使用相同的 RTCP port（例如 5001）
- TX 發送 RTCP 到 RX 的 port 5001，同時也從 port 5001 接收
- RX 發送 RTCP 到 TX 的 port 5001，同時也從 port 5001 接收

Using tshark to verify:
```
Reception report count: 1
Last SR timestamp: 502034392 (valid!)
Delay since last SR timestamp: 298236
```

**Working Pipeline Commands**:

TX (drone-10):
```bash
gst-launch-1.0 -e rtpbin name=rtpbin latency=50 \
  filesrc location=/tmp/test_720p_3min.mp4 ! decodebin ! videorate ! \
  video/x-raw,framerate=30/1 ! videoconvert ! \
  x264enc tune=zerolatency speed-preset=ultrafast bitrate=2000 ! \
  rtph264pay pt=96 ! rtpbin.send_rtp_sink_0 \
  rtpbin.send_rtp_src_0 ! udpsink host=10.101.129.16 port=5000 \
  rtpbin.send_rtcp_src_0 ! udpsink host=10.101.129.16 port=5001 sync=false async=false \
  udpsrc port=5001 ! rtpbin.recv_rtcp_sink_0
```

RX (drone-16):
```bash
gst-launch-1.0 -e rtpbin name=rtpbin latency=50 \
  udpsrc port=5000 caps='application/x-rtp,media=video,clock-rate=90000,encoding-name=H264' ! \
  rtpbin.recv_rtp_sink_0 rtpbin. ! rtph264depay ! h264parse ! avdec_h264 ! \
  videoconvert ! fakesink sync=false \
  udpsrc port=5001 ! rtpbin.recv_rtcp_sink_0 \
  rtpbin.send_rtcp_src_0 ! udpsink host=10.101.129.10 port=5001 sync=false async=false
```

**Note**: RTT calculation from RTCP requires TX to track when it sent the original SR.
For simple RTT estimation, use DLSR * 2 (approximate one-way delay × 2).
Note: DLSR varies widely (24ms to 5+ seconds) due to RTCP interval timing.

---

## Summary

### Network Latency Results (ping/UDP)
- ✅ All network paths tested are well under 200ms target
- ✅ Multi-hop latency scales roughly 2-3ms per hop

### RTCP RTT Results (2026-03-20)
- ✅ **Ethernet (drone-10 → drone-16): 0.43-0.52ms** (verified with tshark capture)
- ✅ RTT = (RR_receive_time - SR_send_time) - DLSR
- ✅ Validated against ping results (0.45ms) ✓
- ✅ Bidirectional RTCP working with same port configuration

---

## Test Results

### RTCP Analysis (using tshark)

Using tshark to capture and parse RTCP packets:

```bash
# On TX side
sudo tshark -i any -f 'port 5005' -Y 'rtcp' -V
```

**Finding**: RR packets have `Reception report count: 0`

This means no reception report blocks are generated by GStreamer rtpbin,
making RTT calculation impossible via RTCP.

---

## Working Commands

### TX (drone-10) - Sending RTP + RTCP SR
```bash
gst-launch-1.0 -v rtpbin name=rtpbin latency=50 \
  filesrc location=/tmp/test_720p_3min.mp4 ! decodebin ! \
  videoconvert ! x264enc tune=zerolatency speed-preset=ultrafast bitrate=2000 ! \
  h264parse ! rtph264pay ! rtpbin.send_rtp_sink_0 \
  rtpbin.send_rtp_src_0 ! udpsink host=10.101.129.16 port=5000 \
  rtpbin.send_rtcp_src_0 ! udpsink host=10.101.129.16 port=5001 sync=false async=false \
  udpsrc port=5005 ! rtpbin.recv_rtcp_sink_0
```

### RX (drone-16) - Receiving RTP + Sending RTCP RR
```bash
gst-launch-1.0 -v rtpbin name=rtpbin latency=50 \
  udpsrc port=5000 caps='application/x-rtp,media=video,clock-rate=90000,encoding-name=H264' ! \
  rtpbin.recv_rtp_sink_0 rtpbin. ! rtph264depay ! h264parse ! avdec_h264 ! \
  videoconvert ! fpsdisplaysink sync=false \
  udpsrc port=5001 ! rtpbin.recv_rtcp_sink_0 \
  rtpbin.send_rtcp_src_0 ! udpsink host=10.101.129.10 port=5005 sync=false async=false
```

### Using bat0 mesh (alternative)
Replace IP addresses:
- TX sends to RX: `host=10.0.0.16`
- RX sends to TX: `host=10.0.0.87`

---

## Key Discoveries

1. **RTCP RR requires proper rtpbin configuration**
   - RX must receive RTP from TX before it generates RR with report blocks
   - Pipeline must include both `recv_rtcp_sink` and `send_rtcp_src`

2. **v4l2h264enc (hardware encoder) has memory issues**
   - Fallback to x264enc (software) works but lower performance
   - Test videos used as source to avoid camera issues

3. **RTCP RR report blocks are essential for RTT**
   - RR with RC=0 (no report blocks) cannot be used for RTT
   - Need RC>0 to get LSR/DLSR values

---

## Issues Encountered

1. **v4l2h264enc failures**: Hardware encoder on RPi 4 fails with memory errors
   - Solution: Use x264enc software encoder or test video files

2. **RTCP RR had RC=0 (no report blocks)**: RESOLVED
   - Root cause: RTCP port mismatch between TX and RX
   - Fix: Use same RTCP port on both sides (e.g., port 5001)

3. **Network connectivity issues**: Some UDP packets not reaching destination
   - Possibly firewall or routing issues on certain interfaces

---

## Next Steps

1. **Implement full RTT calculation**
   - TX needs to track when it sends each SR
   - Compare with receive time of RR
   - Subtract DLSR to get accurate RTT

2. **Test multi-hop RTCP**
   - Test RTCP across mesh topology (15->11->16->etc)
   - Verify RTT scales with hop count

3. **Video streaming test**
   - Use working RTCP setup for actual video latency measurement
   - Compare Ethernet vs mesh performance

---

## Test Files

- `/tmp/test_720p_3min.mp4` - 720p 180s test video (on TX)
- `/tmp/test_1080p_3min.mp4` - 1080p 180s test video (on TX)

---

## Scripts

Location: `sdr-telemetry/scripts/video_test/`
- `tx_video_rtt.py` - Python TX with RTT extraction
- `rx_video_rtt.py` - Python RX script
- `rtsp_server_rtcp.py` - RTSP server with RTCP
- `rtcp_rtt_from_capture.py` - Analyze RTT from tshark capture

---

## Notes

- RPi 4 camera device: `/dev/video0`
- RTCP requires bidirectional UDP communication
- RTCP reports typically sent every 1-5 seconds
- Minimum test duration should be 60-180 seconds for statistical significance
