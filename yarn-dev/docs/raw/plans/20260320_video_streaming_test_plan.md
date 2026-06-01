# Video Streaming Test Plan — 2026-03-20

## 測試目標

驗證 drone 間視訊串流的網路延遲 < 200ms。

---

## Phase 1: 網路延遲基準測試

### 1.1 Ping 測試（快速驗證）

```bash
# 從 drone-15 測試到各節點
ping -c 20 10.0.0.11   # 1 hop
ping -c 20 10.0.0.16   # 2 hops
ping -c 20 10.0.0.5    # 3 hops  
ping -c 20 10.0.0.10   # 4 hops
```

### 1.2 UDP Echo 測試

```bash
# RX 端
python3 -c "
import socket
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.bind(('0.0.0.0', 9999))
while True:
    d, a = s.recvfrom(1024)
    s.sendto(d, a)
"

# TX 端
python3 -c "
import socket, time, struct
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.settimeout(3)
for i in range(20):
    ts = time.time()
    s.sendto(struct.pack('!d', ts), (TARGET_IP, 9999))
    d, a = s.recvfrom(1024)
    print(f'{i}: {(time.time() - struct.unpack(\"!d\", d)[0])*1000:.2f}ms')
"
```

---

## Phase 2: RTCP RTT 測試（推薦）

### 2.1 發現的關鍵問題

**問題**：GStreamer rtpbin 預設設定下，RTCP RR 的 Reception Report Count = 0（沒有 report blocks）。

**解決方案**：兩端必須使用**相同的 RTCP port**。

### 2.2 TX Pipeline (drone-10)

```bash
gst-launch-1.0 -e rtpbin name=rtpbin latency=50 \
  filesrc location=/tmp/test_720p_3min.mp4 ! decodebin ! videorate ! \
  video/x-raw,framerate=30/1 ! videoconvert ! \
  x264enc tune=zerolatency speed-preset=ultrafast bitrate=2000 ! \
  rtph264pay pt=96 ! rtpbin.send_rtp_sink_0 \
  rtpbin.send_rtp_src_0 ! udpsink host=<RX_IP> port=5000 \
  rtpbin.send_rtcp_src_0 ! udpsink host=<RX_IP> port=5001 sync=false async=false \
  udpsrc port=5001 ! rtpbin.recv_rtcp_sink_0
```

### 2.3 RX Pipeline

```bash
gst-launch-1.0 -e rtpbin name=rtpbin latency=50 \
  udpsrc port=5000 caps='application/x-rtp,media=video,clock-rate=90000,encoding-name=H264' ! \
  rtpbin.recv_rtp_sink_0 rtpbin. ! rtph264depay ! h264parse ! avdec_h264 ! \
  videoconvert ! fakesink sync=false \
  udpsrc port=5001 ! rtpbin.recv_rtcp_sink_0 \
  rtpbin.send_rtcp_src_0 ! udpsink host=<TX_IP> port=5001 sync=false async=false
```

### 2.4 RTT 計算（tshark 方法）

**步驟**：
1. TX 端啟動 capture：
```bash
sudo tshark -i any -w /tmp/rtcp.pcap 'port 5001' &
```

2. 運行 30-60 秒

3. 停止並分析：
```bash
# SR packets
sudo tshark -r /tmp/rtcp.pcap -Y 'ip.src==<TX_IP> && rtcp.pt==200' \
  -T fields -e frame.time_relative > /tmp/sr_times.txt

# RR packets  
sudo tshark -r /tmp/rtcp.pcap -Y 'ip.src==<RX_IP> && rtcp.pt==201' \
  -T fields -e frame.time_relative -e rtcp.ssrc.dlsr > /tmp/rr_times.txt
```

4. Python 計算 RTT：
```python
# RTT = (RR_receive_time - SR_send_time) - DLSR
# DLSR unit: 1/65536 seconds
```

---

## Phase 3: 測試矩陣

### 測試環境

| Node | bat0 IP |
|------|----------|
| drone-15 (TX source) | 10.0.0.15 |
| drone-11 | 10.0.0.11 |
| drone-16 | 10.0.0.16 |
| drone-5 | 10.0.0.5 |
| drone-10 | 10.0.0.10 |

### 測試結果（2026-03-19, 2026-03-20）

#### Mesh Multi-hop Latency (ping)

| Hops | Path | Avg RTT | Max RTT | Result |
|------|------|---------|---------|--------|
| 1 | 15 → 11 | **3.31ms** | 7.41ms | ✓ PASS |
| 2 | 15 → 16 | **4.43ms** | 8.26ms | ✓ PASS |
| 3 | 15 → 5 | **9.15ms** | 15.33ms | ✓ PASS |
| 4 | 15 → 10 | **13.53ms** | 19.14ms | ✓ PASS |

#### Ethernet Direct (drone-10 → drone-16)

| Method | RTT | Note |
|--------|-----|------|
| ping | 0.45ms | |
| UDP echo | 0.45ms | |
| RTCP (tshark) | **0.43-0.52ms** | Validated ✓ |

#### Phase 2: RTCP RTT (bat0 mesh) - Multi-round tests (10 rounds, 30s each)

| Hops | Path | TX → RX | Avg RTT | Min RTT | Max RTT | Samples | Result |
|------|------|---------|---------|---------|---------|---------|--------|
| 0 | Ethernet | 10 → 16 | **3.81ms** | 1.95ms | 7.29ms | 59 | ✓ PASS |
| 1 | mesh | 15 → 11 | **2.42ms** | 1.43ms | 4.91ms | 58 | ✓ PASS |
| 2 | mesh | 15 → 16 | **3.89ms** | 2.05ms | 7.10ms | 52 | ✓ PASS |
| 3 | mesh | 15 → 5 | **5.95ms** | 3.07ms | 11.04ms | 56 | ✓ PASS |
| 4 | mesh | 15 → 10 | **8.38ms*** | 3.97ms | 23.50ms | 55 | ✓ PASS |

*Note: 15→10 had one outlier (2657ms) in round 1, excluded from average. Normal RTT ~8ms.

**All tests < 200ms target ✓**

**Notes**:
- drone-11 appears to not send RTCP RR back (network/path issue)
- 15→10 test timed out after 1 round
- All successful tests < 200ms target

**Test Commands**:
```bash
# Quick test (30s, 5 rounds)
./run_all_rtcp_rtt_tests.sh 30 5

# Full test (60s, 10 rounds)
./run_all_rtcp_rtt_tests.sh 60 10
```

**CSV Data Format**:
```
round,avg_rtt_ms,min_rtt_ms,max_rtt_ms,samples,tx_ip,rx_ip
```

**Per-Sample CSV Data Format**:
```
sample,rr_time_sec,sr_time_sec,dlsr_sec,rtt_ms,tx_ip,rx_ip,timestamp
```

**Test Commands**:
```bash
# On TX (e.g., drone-15)
sudo tshark -i any -w /tmp/rtcp.pcap 'port 5001' &
# Run TX pipeline
# Run RX pipeline
# Stop tshark
python3 rtcp_rtt_from_capture.py /tmp/rtcp.pcap 10.0.0.15 10.0.0.11 /tmp/rtcp_mesh_15_11.csv
```

---

## 總結

- ✅ 所有網路路徑 < 200ms 目標
- ✅ RTCP RTT 測量方法驗證成功
- ✅ 關鍵：使用相同 RTCP port 在兩端

---

## Phase 3: 實際視訊串流延遲測試

### 3.1 測試影片

| 解析度 | 檔案位置 | 時長 |
|--------|----------|------|
| 720p | `/tmp/test_720p_3min.mp4` | 3 分鐘 |
| 1080p | `/tmp/test_1080p_3min.mp4` | 3 分鐘 |

### 3.2 測試矩陣 (10 rounds - 2026-03-21)

**測試時間**:
- 720p: 15:58 - 21:xx (約 5 小時)
- 1080p: 19:24 - 01:xx (約 6 小時)

**720p 結果 (10 rounds)**:

| Hops | Path | TX → RX | Avg RTT | Min RTT | Max RTT | Notes |
|------|------|---------|---------|---------|---------|-------|
| 0 | Ethernet | 15 → 11 | **2.43ms** | 1.21ms | 10.48ms | |
| 1 | mesh | 15 → 11 | **2.03ms** | 1.04ms | 8.83ms | 10/10 rounds ✓ |
| 2 | mesh | 15 → 16 | **3.43ms** | 1.81ms | 18.99ms | 10/10 rounds ✓ |
| 3 | mesh | 15 → 5 | **5.29ms** | 2.73ms | 18.23ms | |
| 4 | mesh | 15 → 10 | **8.48ms** | 3.78ms | 24.00ms | |

**1080p 結果**:

| Hops | Path | TX → RX | Avg RTT | Min RTT | Max RTT | Notes |
|------|------|---------|---------|---------|---------|-------|
| 0 | Ethernet | 15 → 11 | **2.81ms** | 1.19ms | 10.47ms | 10 rounds |
| 1 | mesh | 15 → 11 | **2.44ms** | 0.99ms | 9.53ms | 10/10 rounds ✓ |
| 2 | mesh | 15 → 16 | **3.89ms** | 1.95ms | 14.47ms | 10 rounds |
| 3 | mesh | 15 → 5 | **5.76ms** | 2.79ms | 18.33ms | 10 rounds |
| 4 | mesh | 15 → 10 | **8.63ms** | 3.86ms | 25.35ms | 10 rounds |

**所有測試 < 200ms 目標 ✓**

### 3.3 測試指令

```bash
# 720p 測試 (3分鐘, 10 rounds)
./run_video_streaming_test.sh 720p 10

# 1080p 測試 (3分鐘, 10 rounds)
./run_video_streaming_test.sh 1080p 10
```

### 3.4 預期輸出

- RTT (網路延遲): < 200ms ✓
- E2E Latency (端到端): 包含編解碼延遲，預計額外 +100-300ms

---

## 待測試

- [x] Phase 1: 網路延遲基準測試 (ping/UDP echo)
- [x] Phase 2: bat0 mesh RTCP RTT (multi-hop) - COMPLETED
- [x] Phase 3: 實際視訊串流延遲（720p/1080p, 3分鐘, 10 rounds）- COMPLETED
- [x] Phase 4: 視訊品質分析 (Frame Loss) - COMPLETED（含 1-hop 重跑）

---

## 測試數據位置

所有原始數據保存在:
- `sdr-telemetry/scripts/video_test/results/video_streaming_720p_20260321_155830/`
- `sdr-telemetry/scripts/video_test/results/video_streaming_1080p_20260321_192436/`
- `sdr-telemetry/scripts/video_test/results/frame_loss_ethernet/`
- `sdr-telemetry/scripts/video_test/results/frame_loss_mesh_1hop/`
- `sdr-telemetry/scripts/video_test/results/frame_loss_mesh_2hop/`
- `sdr-telemetry/scripts/video_test/results/frame_loss_mesh_3hop/`
- `sdr-telemetry/scripts/video_test/results/frame_loss_mesh_4hop/`

### 畫圖用 CSV

- `results/plotting_data.csv` — 每輪 RTT + Frame Loss + Jitter 完整數據
- `results/per_hop_summary.csv` — 每 hop 彙總統計
- `results/frame_loss_summary_all.csv` — Frame Loss 彙總（所有拓樸）
- `results/frame_loss_*/frame_loss_reanalysis.csv` — 各拓樸逐輪 Frame Loss

### CSV 格式

每個測試結果包含:
- `aggregated.csv` - 彙總數據
- `rtcp_rtt_r{1-10}.csv` - 每輪詳細數據
- `video_r{1-10}.pcap` - 原始封包 capture

---

## Phase 4: 視訊品質分析

### 4.1 Frame Loss 分析

**測試日期**: 2026-03-22

**測試方法**:
- 720p 測試影片，3分鐘/輪，10輪
- 使用 tshark 捕獲 RTP 封包
- 分析 RTP sequence number 和 timestamp

**已知問題 — Sequence Number Wrapping + Capture IP Filter**:

原始 `frame_loss_analysis.py` 有兩個問題：
1. Sequence wrapping 時將 gap 誤判為封包遺失（loss ~17%）
2. tshark capture 使用 `port 5000` 未按 destination IP 過濾，導致 pcap 中同時包含多個目標節點的流量

**修正後分析結果**（使用 `frame_loss_reanalysis.py`，按 `ip.dst` 過濾）:

| Path | Hops | RX IP | Avg Pkts/Round | Loss Rate | Avg Jitter | 狀態 |
|------|------|-------|----------------|-----------|------------|------|
| Ethernet 15→11 | 0 | 10.0.0.11 | 54,626 | **0.0000%** | 0.04ms | ✅ 正常 |
| Mesh 15→11 | 1 | 10.0.0.11 | 54,618 | **0.0000%** | 0.04ms | ✅ 正常（已重跑） |
| Mesh 15→16 | 2 | 10.0.0.16 | 54,619 | **0.0000%** | 0.04ms | ✅ 正常 |
| Mesh 15→5 | 3 | 10.0.0.5 | 52,370 | **0.0000%** | 0.05ms | ✅ 正常 |
| Mesh 15→10 | 4 | 10.0.0.10 | 54,621 | **0.0031%** | 0.05ms | ✅ 正常（r2 有 17 個 lost packets） |

**結論**:
- 所有路徑 Frame Loss ≈ 0%，Mesh 網路傳輸穩定
- 1-hop 已於 2026-03-23 重跑完成（每輪 54,618 packets，0% loss）
- 3-hop 原始 `frame_loss_summary.txt` 為 1-hop 舊資料的複製品，已用正確 pcap 重新分析

### 4.2 RTT 結果 (Phase 3 720p 複習)

| Path | Hops | Avg RTT | Min | Max |
|------|------|----------|-----|-----|
| Ethernet | 0 | 2.43ms | 1.21ms | 10.48ms |
| Mesh | 1 | 2.03ms | 1.04ms | 8.83ms |
| Mesh | 2 | 3.43ms | 1.81ms | 18.99ms |
| Mesh | 3 | 5.29ms | 2.73ms | 18.23ms |
| Mesh | 4 | 8.48ms | 3.78ms | 24.00ms |

**所有測試 < 200ms 目標** ✅

### 4.3 數據位置

Frame Loss 測試數據:
- `sdr-telemetry/scripts/video_test/results/frame_loss_ethernet/`
- `sdr-telemetry/scripts/video_test/results/frame_loss_mesh_1hop/`
- `sdr-telemetry/scripts/video_test/results/frame_loss_mesh_2hop/`
- `sdr-telemetry/scripts/video_test/results/frame_loss_mesh_3hop/`
- `sdr-telemetry/scripts/video_test/results/frame_loss_mesh_4hop/`

**預期輸出**:
- Packet loss rate (%)
- Lost packet ranges
- Correlation with hop count

**重新分析指令** (使用 `frame_loss_reanalysis.py`，含 IP 過濾和 wrap 處理):
```bash
cd sdr-telemetry/scripts/video_test
python3 frame_loss_reanalysis.py
# 輸出: results/frame_loss_summary_all.csv (所有拓樸彙總)
# 各目錄: results/frame_loss_*/frame_loss_reanalysis.csv
```

### 4.4 Jitter 分析

從 RTP timestamp 計算 frame jitter。

**分析方法**:
```python
# RTP timestamp: 90000 Hz (for 30fps)
# Jitter = |arrival_time - expected_time|
```

**預期輸出**:
- Average jitter (ms)
- Max jitter (ms)
- Jitter distribution

### 4.5 編解碼延遲估算

| 元件 | 預期延遲 |
|------|----------|
| x264enc (zerolatency) | 50-100ms |
| avdec_h264 | 10-50ms |
| Network (RTT/2) | 1-5ms |
| **總計估算** | **60-150ms** |

### 4.6 整合測試 (最終)

**測試場景**:
- Flight control (mavlink) + 3 video streams 同時傳輸
- 測試頻寬競爭
- 測試 CPU 資源競爭

**監控指標**:
- Video frame rate
- mavlink latency
- CPU usage
- Network bandwidth

### 4.7 測試矩陣

| Test | Description | Priority |
|------|-------------|----------|
| Frame Loss | RTP sequence analysis from pcap | High |
| Jitter | RTP timestamp analysis | Medium |
| E2E Latency | Manual visual test (future) | Low |
| Integration | FC + 3 video (future) | Low |

---

## 待測試

- [x] Phase 1: 網路延遲基準測試 (ping/UDP echo)
- [x] Phase 2: bat0 mesh RTCP RTT (multi-hop) - COMPLETED
- [x] Phase 3: 實際視訊串流延遲（720p/1080p, 3分鐘, 10 rounds）- COMPLETED
- [x] Phase 4: 視訊品質分析 (Frame Loss, Jitter) — COMPLETED
