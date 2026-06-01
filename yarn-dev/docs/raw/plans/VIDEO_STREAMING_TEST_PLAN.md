# Video Streaming Test Plan — drone-10 / drone-16 (RPi 4 TX + RPi 5 RX)

## 1. 測試目標

在 B.A.T.M.A.H. mesh 網路上驗證單路即時視訊串流的可行性與效能極限。

| 項目 | 規格 |
|------|------|
| 目標延遲 | < 500ms（理想 < 200ms） |
| 解析度 | 720p → 1080p（漸進式） |
| 幀率 | 30 fps |
| 傳輸方式 | 先 Ethernet (baseline) → 再 bat0 (mesh) |
| 輸入源 | 測試影片檔案 (測試用) |

---

## 2. 測試影片檔案

### 2.1 生成測試影片

在本地端生成測試影片（避免 camera 相容性問題）：

```bash
# 720p 30fps
ffmpeg -f lavfi -i testsrc=duration=30:size=1280x720:rate=30 \
  -c:v libx264 -pix_fmt yuv420p -crf 23 -y test_720p_30fps.mp4

# 1080p 30fps
ffmpeg -f lavfi -i testsrc=duration=30:size=1920x1080:rate=30 \
  -c:v libx264 -pix_fmt yuv420p -crf 23 -y test_1080p_30fps.mp4
```

### 2.2 傳輸到 TX 端

```bash
scp test_720p_30fps.mp4 test_1080p_30fps.mp4 drone-10:/tmp/
```

---

## 2. 測試環境

### 2.1 硬體

| 角色 | Node | Mgmt IP | Batman IP | 硬體 |
|------|------|---------|-----------|------|
| **TX（發送端）** | drone-10 | 10.101.129.10 | 10.0.0.87 | **RPi 4** |
| **RX（接收端）** | drone-16 | 10.101.129.16 | 10.0.0.16 | **RPi 5** (BCM2712, Cortex-A76 x4) |
| **Ground（監控）** | local | 10.101.129.87 | - | x86 workstation |

### 2.2 編碼方式

> **重要：由於 v4l2h264enc (硬體編碼器) 有記憶體穩定問題，改用軟體編碼**
>
> | 編碼器 | 解析度 | CPU 負載 | 說明 |
> |--------|--------|----------|------|
> | x264enc (ultrafast) | 720p@30fps | ~35-40% | 主要測試方案 |
> | x264enc (ultrafast) | 1080p@30fps | ~50-60% | 需要散熱 |
>
> - 使用**測試影片檔案**替代 camera，避免硬體編碼問題
> - RPi 4/5 均使用 x264enc 軟體編碼

### 2.3 網路拓撲

```
Phase 1 (Ethernet):    drone-10 ──eth──> drone-16    (~100 Mbps, 排除無線變數)
Phase 2 (bat0 mesh):  drone-10 ──5GHz IBSS──> bat0 ──> drone-16
```

---

## 3. 前置作業

### 3.1 安裝依賴（兩台 drone 都裝）

```bash
sudo apt update
sudo apt install -y \
  gstreamer1.0-tools \
  gstreamer1.0-plugins-base \
  gstreamer1.0-plugins-good \
  gstreamer1.0-plugins-bad \
  gstreamer1.0-plugins-ugly \
  gstreamer1.0-libav \
  gstreamer1.0-v4l2 \
  iperf3 nload htop
```

### 3.2 生成測試影片（在本地端執行）

```bash
# 720p 30fps 3分鐘
ffmpeg -f lavfi -i testsrc=duration=180:size=1280x720:rate=30 \
  -c:v libx264 -pix_fmt yuv420p -crf 23 -y /tmp/test_720p_3min.mp4

# 1080p 30fps 3分鐘
ffmpeg -f lavfi -i testsrc=duration=180:size=1920x1080:rate=30 \
  -c:v libx264 -pix_fmt yuv420p -crf 23 -y /tmp/test_1080p_3min.mp4

# 傳送到 TX 端
scp /tmp/test_720p_3min.mp4 /tmp/test_1080p_3min.mp4 drone-10:/tmp/
```

# 期望輸出（新版 C920，已移除硬體 H.264）：
#   Index 0: 'YUYV' — YUV 4:2:2（raw，1080p 僅 5fps，不可用）
#   Index 1: 'MJPG' — Motion-JPEG（1080p@30fps ✅）
#
# 若看到 3 種格式（含 H264），恭喜是舊版，直接跳到 Test 1.3

# 查看完整解析度/幀率表
v4l2-ctl -d /dev/video0 --list-formats-ext
```

> **C920 格式選擇策略：**
>
> | 場景 | 輸入格式 | 原因 |
> |------|---------|------|
> | 720p | MJPEG 30fps | YUYV 720p 可到 10fps 但太低 |
> | 1080p | MJPEG 30fps | YUYV 1080p 僅 5fps，**必須用 MJPEG** |
> | 舊版 C920 | H.264 直出 | 零 CPU 編碼，最佳方案 |

### 3.3 確認 RPi 5 無硬體編碼器

```bash
# 預期：找不到 bcm2835-codec encode 設備
v4l2-ctl --list-devices | grep -A5 "codec"

# 預期：找不到插件
gst-inspect-1.0 v4l2h264enc 2>&1   # 應報 "No such element"
gst-inspect-1.0 omxh264enc 2>&1    # 應報 "No such element"

# 確認 x264enc 可用（唯一編碼路徑）
gst-inspect-1.0 x264enc            # 應列出參數
```

### 3.4 散熱確認

```bash
# 確認主動散熱風扇運作中
cat /sys/class/thermal/thermal_zone0/temp   # 單位 millidegree
# 閒置溫度應 < 50°C（50000）

# 若無風扇，必須加裝後再測試，否則 1080p 編碼必定觸發降頻
```

### 3.5 確認網路連通性

```bash
# Ethernet
ping -c 3 10.101.129.16   # from drone-15

# Batman mesh
ping -c 3 10.0.0.16       # from drone-15（確認 bat0 已啟動）
```

### 3.6 NTP 時鐘同步（延遲量測前置條件）

> 所有延遲量測方法都依賴 TX/RX 時鐘同步。RPi 沒有 RTC，每次開機必須同步。

```bash
# 兩台 drone 都執行 — 對同一 NTP server 同步
sudo apt install -y chrony
sudo chronyd -q 'server 10.101.129.87 iburst'   # 以 local 為 NTP server
# 或用公網：
# sudo chronyd -q 'server pool.ntp.org iburst'

# 確認偏移量 < 1ms
chronyc tracking | grep "System time"
# 預期："System time : 0.000000xxx seconds fast/slow"

# 快速確認兩台時鐘差異
# drone-15:
date +%s%N
# drone-16:（同時執行）
date +%s%N
# 差異應 < 1,000,000 ns (1ms)
```

> ⚠️ 若無法 NTP 同步（離線環境），改用 **方法 B（RTP timestamp）** 或 **方法 C（視覺對比法）**，不依賴系統時鐘。

### 3.7 端對端延遲量測方法

> 目標：量測從 camera capture → RX display/decode 的完整延遲，並比較 Ethernet vs bat0 差異。
> 提供三種方法，依精度排序。每個 test case 至少用一種方法記錄延遲。

#### 方法 A：GStreamer pipeline 時間戳記（推薦，精度 ~1ms）

> 在 TX 端將系統時間嵌入每幀 metadata，RX 端解出後與本地時間相減。
> **前提：TX/RX 已完成 NTP 同步（3.6）。**

**TX 端 — 嵌入時間戳記 overlay：**

```bash
# 在 videoconvert 之後、encoder 之前插入 clockoverlay
# clockoverlay 會在畫面上印出 TX 端的即時系統時間（精度到 ms）
# 同時 RX 端也用 clockoverlay 印出 RX 即時時間
# 兩個時間的差值 = 端對端延遲

# === drone-15 (TX) — 720p with timestamp overlay ===
gst-launch-1.0 -v \
  v4l2src device=/dev/video0 \
  ! "image/jpeg,width=1280,height=720,framerate=30/1" \
  ! jpegdec \
  ! videoconvert \
  ! clockoverlay time-format="%H:%M:%S.%3N" halignment=left valignment=top \
      font-desc="Sans Bold 24" shaded-background=true \
  ! x264enc \
      tune=zerolatency \
      speed-preset=ultrafast \
      bitrate=2000 \
      key-int-max=30 \
      threads=2 \
      option-string="bframes=0:ref=1:rc-lookahead=0:sync-lookahead=0" \
  ! "video/x-h264,profile=baseline" \
  ! h264parse config-interval=1 \
  ! rtph264pay config-interval=1 pt=96 mtu=1400 \
  ! udpsink host=10.101.129.16 port=5600 sync=false
```

**RX 端 — 疊加本地時間 + 截圖比對：**

```bash
# === drone-16 (RX) — 顯示兩個時間 ===
gst-launch-1.0 -v \
  udpsrc port=5600 caps="application/x-rtp,media=video,encoding-name=H264,clock-rate=90000" \
  ! rtpjitterbuffer latency=50 \
  ! rtph264depay ! h264parse ! avdec_h264 \
  ! videoconvert \
  ! clockoverlay time-format="RX: %H:%M:%S.%3N" halignment=right valignment=top \
      font-desc="Sans Bold 24" shaded-background=true \
  ! autovideosink sync=false

# 畫面上會同時出現：
#   左上角：TX 時間（嵌入畫面中）
#   右上角：RX 時間（即時疊加）
# 延遲 = RX 時間 - TX 時間
```

**自動化量測（截圖 + OCR）：**

```bash
# 安裝 OCR 工具
sudo apt install -y tesseract-ocr

# RX 端：每秒截圖一次，持續 30 秒
for i in $(seq 1 30); do
  gst-launch-1.0 -e \
    udpsrc port=5600 caps="application/x-rtp,media=video,encoding-name=H264,clock-rate=90000" \
    ! rtpjitterbuffer latency=50 \
    ! rtph264depay ! h264parse ! avdec_h264 \
    ! videoconvert ! pngenc snapshot=true \
    ! filesink location="/tmp/latency_frame_${i}.png"
  sleep 1
done

# 用 OCR 讀取每張截圖中的 TX/RX 時間，計算差值
# 或直接目測截圖中兩個時鐘的差異
```

#### 方法 B：RTP timestamp 分析（不依賴 NTP，精度 ~1ms）

> 用 RX 端的 RTP jitter/delay 統計。不需要時鐘同步，但只量測**網路傳輸延遲**（不含編解碼）。

```bash
# === drone-16 (RX) — 開啟 RTP 統計 ===
GST_DEBUG="rtpjitterbuffer:5" gst-launch-1.0 -v \
  udpsrc port=5600 caps="application/x-rtp,media=video,encoding-name=H264,clock-rate=90000" \
  ! rtpjitterbuffer latency=50 do-lost=true \
  ! rtph264depay ! h264parse ! avdec_h264 \
  ! fpsdisplaysink text-overlay=false video-sink=fakesink sync=false \
  2>&1 | tee /tmp/rtp_stats.log

# 分析 jitter/delay：
grep -oP 'avg jitter: \K[0-9]+' /tmp/rtp_stats.log | tail -5
```

> 此方法只量測 RTP 層抖動，完整延遲需加上編碼時間（~10-20ms ultrafast）+ 解碼時間（~5-10ms）。

#### 方法 C：RTP 錄檔分析（事後分析，精度 ~1ms）

> 將 TX 發送端和 RX 接收端各自存檔，事後用 ffprobe 分析每幀 PTS（Presentation Timestamp）。
> **不需要即時觀看，適合 headless 環境與長時間測試。**

**步驟 1：TX 端同時送出 + 本地錄檔（作為 ground truth）**

```bash
# === drone-15 (TX) — 送出 RTP 同時本地錄一份帶時間戳記的檔案 ===
gst-launch-1.0 -v \
  v4l2src device=/dev/video0 \
  ! "image/jpeg,width=1280,height=720,framerate=30/1" \
  ! jpegdec ! videoconvert \
  ! tee name=t \
  t. ! queue \
     ! x264enc tune=zerolatency speed-preset=ultrafast bitrate=2000 \
         key-int-max=30 threads=2 \
         option-string="bframes=0:ref=1:rc-lookahead=0:sync-lookahead=0" \
     ! "video/x-h264,profile=baseline" \
     ! h264parse config-interval=1 \
     ! rtph264pay config-interval=1 pt=96 mtu=1400 \
     ! udpsink host=10.101.129.16 port=5600 sync=false \
  t. ! queue \
     ! x264enc tune=zerolatency speed-preset=ultrafast bitrate=2000 \
         key-int-max=30 threads=2 \
         option-string="bframes=0:ref=1:rc-lookahead=0:sync-lookahead=0" \
     ! "video/x-h264,profile=baseline" \
     ! h264parse \
     ! matroskamux \
     ! filesink location=/tmp/tx_local.mkv
# 跑 30 秒後 Ctrl+C
```

**步驟 2：RX 端錄檔**

```bash
# === drone-16 (RX) — 存檔，保留 RTP 時間戳記 ===
# 方式 1：GStreamer 直接存 H.264 stream
gst-launch-1.0 -v \
  udpsrc port=5600 caps="application/x-rtp,media=video,encoding-name=H264,clock-rate=90000" \
  ! rtpjitterbuffer latency=50 \
  ! rtph264depay ! h264parse \
  ! matroskamux \
  ! filesink location=/tmp/rx_received.mkv
# 跑 30 秒後 Ctrl+C

# 方式 2：ffmpeg 接收 RTP（可用 SDP 描述）
cat > /tmp/stream.sdp << 'EOF'
v=0
m=video 5600 RTP/AVP 96
c=IN IP4 0.0.0.0
a=rtpmap:96 H264/90000
EOF
ffmpeg -protocol_whitelist file,rtp,udp -i /tmp/stream.sdp \
  -c:v copy -t 30 /tmp/rx_received.mkv
```

**步驟 3：分析 — 逐幀 PTS 比對**

```bash
# 查看 TX 錄檔的每幀 PTS（秒）
ffprobe -v quiet -select_streams v:0 -show_entries frame=pkt_pts_time \
  -of csv=p=0 /tmp/tx_local.mkv | head -20

# 查看 RX 錄檔的每幀 PTS
ffprobe -v quiet -select_streams v:0 -show_entries frame=pkt_pts_time \
  -of csv=p=0 /tmp/rx_received.mkv | head -20

# 查看 RX 錄檔整體統計（幀數、平均幀率、duration）
ffprobe -v quiet -select_streams v:0 \
  -show_entries stream=nb_frames,avg_frame_rate,duration \
  /tmp/rx_received.mkv

# 計算幀間隔抖動（frame interval jitter）
ffprobe -v quiet -select_streams v:0 -show_entries frame=pkt_pts_time \
  -of csv=p=0 /tmp/rx_received.mkv \
  | awk 'NR>1{dt=$1-prev; printf "%.1f ms\n", dt*1000} {prev=$1}' \
  | sort -n | uniq -c | sort -rn | head -10
# 理想輸出：大部分幀間隔 ≈ 66.7ms (15fps) 或 33.3ms (30fps)
# 若出現 > 100ms 的間隔 → 丟幀或卡頓
```

**步驟 4：進階 — tcpdump 精確量測 RTP 傳輸延遲（需 NTP 同步）**

```bash
# TX 端抓包（記錄 RTP 發送時間）
sudo tcpdump -i eth0 -w /tmp/tx_rtp.pcap 'udp port 5600' &
# 跑 30 秒後 kill

# RX 端抓包（記錄 RTP 到達時間）
sudo tcpdump -i eth0 -w /tmp/rx_rtp.pcap 'udp port 5600' &
# 跑 30 秒後 kill

# 用 tshark 提取 RTP timestamp + 系統時間
tshark -r /tmp/tx_rtp.pcap -T fields \
  -e frame.time_epoch -e rtp.timestamp -e rtp.seq \
  -Y rtp 2>/dev/null | head -20 > /tmp/tx_times.csv

tshark -r /tmp/rx_rtp.pcap -T fields \
  -e frame.time_epoch -e rtp.timestamp -e rtp.seq \
  -Y rtp 2>/dev/null | head -20 > /tmp/rx_times.csv

# 用相同 rtp.seq 配對 TX/RX 行，frame.time_epoch 差值 = 網路傳輸延遲
# 範例 Python 分析：
python3 << 'PYEOF'
import csv
tx = {}
with open('/tmp/tx_times.csv') as f:
    for line in f:
        parts = line.strip().split('\t')
        if len(parts) == 3:
            epoch, rtp_ts, seq = parts
            tx[seq] = float(epoch)

delays = []
with open('/tmp/rx_times.csv') as f:
    for line in f:
        parts = line.strip().split('\t')
        if len(parts) == 3:
            epoch, rtp_ts, seq = parts
            if seq in tx:
                delay_ms = (float(epoch) - tx[seq]) * 1000
                delays.append(delay_ms)

if delays:
    print(f"Packets matched: {len(delays)}")
    print(f"Avg delay:  {sum(delays)/len(delays):.1f} ms")
    print(f"Min delay:  {min(delays):.1f} ms")
    print(f"Max delay:  {max(delays):.1f} ms")
    print(f"P95 delay:  {sorted(delays)[int(len(delays)*0.95)]:.1f} ms")
else:
    print("No matching packets found")
PYEOF
```

> **方法 C 量測範圍：**
>
> | 分析項目 | 量測內容 | 需 NTP 同步？ |
> |----------|---------|:------------:|
> | ffprobe 幀間隔抖動 | 接收端幀率穩定性、卡頓偵測 | ❌ |
> | ffprobe TX vs RX PTS 比對 | 編碼+傳輸引入的 PTS 偏移 | ❌（相對值） |
> | tcpdump RTP seq 配對 | 精確網路傳輸延遲 (per-packet) | ✅ |

#### 方法 D：視覺對比法（零依賴，精度 ~30ms）

> 最簡單的方法，不需 NTP、不需額外工具。用手機拍攝螢幕與 camera 同時顯示的計時器。

```bash
# 1. 在 drone-15 旁邊放一個顯示毫秒的計時器（手機 app 或網頁碼表）
#    推薦：https://time.is 或任何顯示毫秒的時鐘 app

# 2. TX pipeline 對準計時器（camera 拍攝計時器畫面）

# 3. RX 端開啟 video display

# 4. 用另一支手機同時拍攝：
#    - camera 前方的計時器（真實時間）
#    - RX 螢幕上顯示的計時器畫面（延遲後的時間）

# 5. 檢視手機照片/影片，兩個時間的差值 = 端對端延遲
#    精度受限於手機幀率（30fps ≈ 33ms 精度）
```

#### 方法 E：RTCP RTT 測量（推薦 ✅，精度 ~1ms）

> 使用 GStreamer rtpbin 實現雙向 RTCP 通信，通過 RTCP RR 中的 LSR/DLSR 計算精確 RTT。
> **不需要 NTP 同步**（RTT 是相對測量）。

**TX 端 (drone-10) - 發送 RTP + RTCP SR:**
```bash
gst-launch-1.0 -v rtpbin name=rtpbin latency=50 \
  filesrc location=/tmp/test_720p_3min.mp4 ! decodebin ! \
  videoconvert ! x264enc tune=zerolatency speed-preset=ultrafast bitrate=2000 ! \
  h264parse ! rtph264pay ! rtpbin.send_rtp_sink_0 \
  rtpbin.send_rtp_src_0 ! udpsink host=10.101.129.16 port=5000 \
  rtpbin.send_rtcp_src_0 ! udpsink host=10.101.129.16 port=5001 sync=false async=false \
  udpsrc port=5005 ! rtpbin.recv_rtcp_sink_0
```

**RX 端 (drone-16) - 接收 RTP + 發送 RTCP RR:**
```bash
gst-launch-1.0 -v rtpbin name=rtpbin latency=50 \
  udpsrc port=5000 caps='application/x-rtp,media=video,clock-rate=90000,encoding-name=H264' ! \
  rtpbin.recv_rtp_sink_0 rtpbin. ! rtph264depay ! h264parse ! avdec_h264 ! \
  videoconvert ! fpsdisplaysink sync=false \
  udpsrc port=5001 ! rtpbin.recv_rtcp_sink_0 \
  rtpbin.send_rtcp_src_0 ! udpsink host=10.101.129.10 port=5005 sync=false async=false
```

**使用 bat0 mesh:**
- TX 發送到 RX: `host=10.0.0.16`
- RX 發送到 TX: `host=10.0.0.87`

**Python RTT 計算:**
```python
# RTT = (Receive Time - LSR) - DLSR
# LSR = NTP timestamp when RX received the last SR from TX
# DLSR = Delay from RX receiving SR to RX sending this RR (in 1/65536 seconds)
import socket, struct, time

sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
sock.bind(('0.0.0.0', 5005))

while True:
    data, addr = sock.recvfrom(2048)
    recv_time = time.time()
    
    # Parse RR packet
    lsr = struct.unpack('>I', data[24:28])[0]  # Last SR timestamp
    dlsr = struct.unpack('>I', data[28:32])[0]  # Delay since last SR
    
    # Convert to seconds
    dlsr_sec = dlsr / 65536.0
    
    # RTT estimate (simplified)
    rtt_ms = dlsr_sec * 2 * 1000  # One-way * 2
    print(f"RTT estimate: {rtt_ms:.1f} ms")
```

> **量測範圍：**
>
> | 分析項目 | 量測內容 | 需 NTP 同步？ |
> |----------|---------|:------------:|
> | RTCP RTT | 網路往返延遲 (TX→RX→TX) | ❌ |
> | RTCP jitter | 網路抖動 | ❌ |
> | DLSR | RX 處理延遲 | ❌ |

#### 延遲量測對比表（每個 test case 填寫）

| Test | Link | 方案 | 方法 | TX 時間 | RX 時間 | 延遲 (ms) | 備註 |
|------|------|------|------|---------|---------|-----------|------|
| 1.1 | Eth | x264enc 720p | A/B/C/D/E | | | | Ethernet baseline |
| 1.5 | Eth | MJPEG 直傳 | A/B/C/D/E | | | | 延遲下限 baseline |
| 2.1 | bat0 | x264enc 720p | A/B/C/D/E | | | | mesh 延遲 |
| 2.2 | bat0 | x264enc 1080p | A/B/C/D/E | | | | |
| - | - | - | - | - | - | **Δ bat0-Eth** | **mesh 額外延遲** |

> **關鍵比較**：
> - `Δ_encoding = Test 1.1 延遲 - Test 1.5 延遲` → x264enc 編碼額外延遲
> - `Δ_mesh = Test 2.1 延遲 - Test 1.1 延遲` → bat0 mesh 網路額外延遲
> - `Δ_total = Test 2.1 延遲 - Test 1.5 延遲` → 編碼 + mesh 的總額外延遲

### 3.8 網路延遲 baseline（ping RTT）

> 在視訊延遲量測前，先記錄純網路 RTT 作為延遲下限參考。

```bash
# Ethernet RTT
ping -c 20 -i 0.2 10.101.129.16 | tail -1
# 記錄 avg RTT，預期 < 1ms

# bat0 mesh RTT
ping -c 20 -i 0.2 10.0.0.16 | tail -1
# 記錄 avg RTT，預期 ~2-10ms

# 記錄表
# | Link     | avg RTT | min RTT | max RTT | 備註 |
# |----------|---------|---------|---------|------|
# | Ethernet |    ms   |    ms   |    ms   |      |
# | bat0     |    ms   |    ms   |    ms   |      |
```

---

## 4. Phase 1：Ethernet Baseline（排除無線變數）

### Test 1.0: Ethernet 頻寬基準

```bash
# drone-16 (server)
iperf3 -s -B 10.101.129.16

# drone-15 (client)
iperf3 -c 10.101.129.16 -t 10
```

| 量測 | 期望值 |
|------|--------|
| Throughput | > 90 Mbps |
| Jitter | < 1ms |

---

### C920 + RPi 5 編碼方案總覽（依壓縮率排序）

> RPi 5 無硬體 H.264 編碼器，C920 新版僅輸出 YUYV/MJPEG。
> **Mesh 頻寬有限，高壓縮方案優先。**

| 優先 | 方案 | 路徑 | TX CPU | 頻寬需求 | 延遲 | 適用場景 |
|:----:|------|------|--------|---------|------|---------|
| ★1 | **x264enc (H.264)** | C920 MJPEG→jpegdec→x264enc→UDP | ~45-70% | **最低 2-4 Mbps** | 低 | **mesh 首選** |
| ★2 | **MPEG-4 (mp4v)** | C920 MJPEG→jpegdec→avenc_mpeg4→UDP | ~30-50% | 中 3-6 Mbps | 低 | x264 CPU 過高時的備案 |
| ★3 | **VLC RTSP (mp4v)** | cvlc→transcode mp4v→RTSP | ~30-50% | 中 3-6 Mbps | 中 | 快速驗證/你熟悉的方式 |
| 4 | **MJPEG 直傳** | C920→rtpjpegpay→UDP | ~2% | ⚠️ 高 15-50 Mbps | 最低 | 僅 Ethernet 參考 |
| 5 | **H.264 直出** | C920 舊版→直接送出 | ~2% | 低 2-4 Mbps | 中 | 僅舊版 C920 |

---

### Test 1.1: ★ x264enc — 720p over Ethernet (使用測試影片)

> **壓縮效率最高，頻寬最低**，mesh 部署的主力方案。先在 Ethernet 上驗證 CPU/溫度/延遲基準。
> **使用測試影片檔案** 替代 camera，避免硬體編碼問題。

**前置：生成測試影片**
```bash
# 生成 720p 30fps 3分鐘測試影片
ffmpeg -f lavfi -i testsrc=duration=180:size=1280x720:rate=30 \
  -c:v libx264 -pix_fmt yuv420p -crf 23 -y /tmp/test_720p_3min.mp4

# 傳送到 TX 端
scp /tmp/test_720p_3min.mp4 drone-10:/tmp/
```

```bash
# === drone-16 (RX) — 先啟動 ===
gst-launch-1.0 -v \
  udpsrc port=5600 caps="application/x-rtp,media=video,encoding-name=H264,clock-rate=90000" \
  ! rtpjitterbuffer latency=50 \
  ! rtph264depay \
  ! h264parse \
  ! avdec_h264 \
  ! videoconvert \
  ! fpsdisplaysink text-overlay=true video-sink=autovideosink sync=false
```

```bash
# === drone-10 (TX) — 使用測試影片 720p ===
gst-launch-1.0 -v \
  filesrc location=/tmp/test_720p_3min.mp4 \
  ! decodebin \
  ! videoconvert \
  ! x264enc \
      tune=zerolatency \
      speed-preset=ultrafast \
      bitrate=2000 \
      key-int-max=30 \
      threads=2 \
      option-string="bframes=0:ref=1:rc-lookahead=0:sync-lookahead=0" \
  ! "video/x-h264,profile=baseline" \
  ! h264parse config-interval=1 \
  ! rtph264pay config-interval=1 pt=96 mtu=1400 \
  ! udpsink host=10.101.129.16 port=5600 sync=false
```

**x264enc 參數說明：**

| 參數 | 值 | 目的 |
|------|----|------|
| `tune=zerolatency` | - | 消除 B-frame 緩衝、關閉 lookahead，每幀立即輸出 |
| `speed-preset=ultrafast` | - | 關閉 CABAC、多參考幀，最大化降低 CPU |
| `threads=2/3` | - | 720p 用 2，1080p 用 3；避免四核全佔導致排程抖動 |
| `bframes=0, ref=1` | - | 零 B-frame + 單一參考幀，最小化延遲與 CPU |

**量測：**
```bash
# drone-10 (TX) — 另開 terminal
watch -n 2 'cat /sys/class/thermal/thermal_zone0/temp'   # 溫度
htop                                                       # CPU per-core
nload eth0                                                 # bitrate
```

| 量測項目 | 期望值 | ⚠️ 紅線 |
|----------|--------|---------|
| CPU% (TX) | 43-50% | > 85% → 降規格 |
| Bitrate (TX) | ~2 Mbps | - |
| 溫度 | < 70°C | > 80°C → 降頻 |
| 延遲 | < 200ms | > 500ms |
| RX FPS | ≥ 28 fps | < 20 fps |

---

### Test 1.2: ★ x264enc — 1080p over Ethernet (使用測試影片)

> **前置：生成 1080p 測試影片**
```bash
ffmpeg -f lavfi -i testsrc=duration=180:size=1920x1080:rate=30 \
  -c:v libx264 -pix_fmt yuv420p -crf 23 -y /tmp/test_1080p_3min.mp4
scp /tmp/test_1080p_3min.mp4 drone-10:/tmp/
```

```bash
# === drone-16 (RX) — 同 Test 1.1 ===

# === drone-10 (TX) — 使用測試影片 1080p ===
gst-launch-1.0 -v \
  filesrc location=/tmp/test_1080p_3min.mp4 \
  ! decodebin \
  ! videoconvert \
  ! x264enc \
      tune=zerolatency \
      speed-preset=ultrafast \
      bitrate=4000 \
      key-int-max=30 \
      threads=3 \
      option-string="bframes=0:ref=1:rc-lookahead=0:sync-lookahead=0" \
  ! "video/x-h264,profile=baseline" \
  ! h264parse config-interval=1 \
  ! rtph264pay config-interval=1 pt=96 mtu=1400 \
  ! udpsink host=10.101.129.16 port=5600 sync=false
```

| 量測項目 | 期望值 | ⚠️ 紅線 |
|----------|--------|---------|
| CPU% (TX) | 62-75% | > 85% → 降回 720p |
| Bitrate (TX) | ~4 Mbps | - |
| 溫度 | < 75°C | > 80°C → 降頻 |
| 延遲 | < 300ms | > 500ms |
| RX FPS | ≥ 25 fps | < 20 fps |

> 若 CPU > 85% 或溫度 > 78°C → 嘗試 1080p@15fps：

```bash
# 1080p@15fps fallback
gst-launch-1.0 -v \
  filesrc location=/tmp/test_1080p_3min.mp4 \
  ! decodebin \
  ! videoconvert \
  ! x264enc tune=zerolatency speed-preset=ultrafast bitrate=2500 \
      key-int-max=15 threads=2 \
      option-string="bframes=0:ref=1:rc-lookahead=0:sync-lookahead=0" \
  ! "video/x-h264,profile=baseline" \
  ! h264parse config-interval=1 \
  ! rtph264pay config-interval=1 pt=96 mtu=1400 \
  ! udpsink host=10.101.129.16 port=5600 sync=false
```

---

### Test 1.3: MPEG-4 — 720p/1080p over Ethernet（x264 CPU 過高時的備案）

> 與你用過的 VLC `vcodec=mp4v` 相同編碼器。
> MPEG-4 演算法較簡單，**CPU 比 x264enc 低 ~20-30%**，代價是同 bitrate 下壓縮效率稍差。

```bash
# === drone-16 (RX) ===
gst-launch-1.0 -v \
  udpsrc port=5600 caps="application/x-rtp,media=video,encoding-name=MP4V-ES,clock-rate=90000" \
  ! rtpmp4vdepay \
  ! avdec_mpeg4 \
  ! videoconvert \
  ! fpsdisplaysink text-overlay=true video-sink=autovideosink sync=false
```

```bash
# === drone-15 (TX) — 720p ===
gst-launch-1.0 -v \
  v4l2src device=/dev/video0 \
  ! "image/jpeg,width=1280,height=720,framerate=30/1" \
  ! jpegdec ! videoconvert \
  ! avenc_mpeg4 bitrate=2000000 \
  ! rtpmp4vpay mtu=1400 \
  ! udpsink host=10.101.129.16 port=5600 sync=false

# === drone-15 (TX) — 1080p ===
gst-launch-1.0 -v \
  v4l2src device=/dev/video0 \
  ! "image/jpeg,width=1920,height=1080,framerate=30/1" \
  ! jpegdec ! videoconvert \
  ! avenc_mpeg4 bitrate=4000000 \
  ! rtpmp4vpay mtu=1400 \
  ! udpsink host=10.101.129.16 port=5600 sync=false
```

| 量測項目 | 720p | 1080p |
|----------|------|-------|
| CPU% (TX) | ~30-40% | ~45-60% |
| Bitrate | ~2 Mbps | ~4 Mbps |

---

### Test 1.4: VLC RTSP（快速驗證 / 你原本的方式）

```bash
# === drone-15 (TX) — 720p ===
cvlc -vvv v4l2:///dev/video0 \
  --v4l2-width 1280 --v4l2-height 720 --v4l2-fps 30 \
  --sout '#transcode{vcodec=mp4v,vb=2000,fps=30,acodec=none}:rtp{sdp=rtsp://0.0.0.0:8554/stream}'

# === drone-16 (RX) ===
cvlc rtsp://10.101.129.15:8554/stream --network-caching=100
```

> ⚠️ `--network-caching` 預設 1000ms，必須降至 100-200ms。

---

### Test 1.5: MJPEG 直傳 over Ethernet（參考用，不適用 mesh）

> C920 MJPEG 直送，CPU ~2%，但頻寬太大（720p ~15-20 Mbps, 1080p ~30-50 Mbps）。
> **僅作為 Ethernet 上的延遲 baseline 參考，不會帶到 mesh。**

```bash
# === drone-16 (RX) ===
gst-launch-1.0 -v \
  udpsrc port=5600 caps="application/x-rtp,media=video,encoding-name=JPEG,clock-rate=90000" \
  ! rtpjitterbuffer latency=50 \
  ! rtpjpegdepay ! jpegdec ! videoconvert \
  ! fpsdisplaysink text-overlay=true video-sink=autovideosink sync=false

# === drone-15 (TX) — 720p ===
gst-launch-1.0 -v \
  v4l2src device=/dev/video0 \
  ! "image/jpeg,width=1280,height=720,framerate=30/1" \
  ! rtpjpegpay mtu=1400 \
  ! udpsink host=10.101.129.16 port=5600 sync=false

# === drone-15 (TX) — 1080p ===
gst-launch-1.0 -v \
  v4l2src device=/dev/video0 \
  ! "image/jpeg,width=1920,height=1080,framerate=30/1" \
  ! rtpjpegpay mtu=1400 \
  ! udpsink host=10.101.129.16 port=5600 sync=false
```

| 量測項目 | 720p | 1080p |
|----------|------|-------|
| CPU% (TX) | < 5% | < 5% |
| Bitrate | ~15-20 Mbps | ~30-50 Mbps |
| 延遲 | < 100ms | < 150ms |

> 用此測試結果作為「延遲下限」，評估 x264enc/mp4v 額外引入多少編碼延遲。

---

### Test 1.6: C920 舊版 H.264 直出（僅舊版 C920 可用）

> 若 `v4l2-ctl --list-formats` 看到 H264，代表舊版 C920。零 CPU + 低頻寬，最理想。

```bash
v4l2-ctl -d /dev/video0 --list-formats | grep H264
# 若有：
gst-launch-1.0 -v \
  v4l2src device=/dev/video0 \
  ! "video/x-h264,width=1920,height=1080,framerate=30/1" \
  ! h264parse config-interval=1 \
  ! rtph264pay config-interval=1 pt=96 mtu=1400 \
  ! udpsink host=10.101.129.16 port=5600 sync=false
```

---

## 5. Phase 2：Batman Mesh (bat0) — 無線鏈路

> **Phase 2 僅測試高壓縮方案（x264enc / mp4v）。MJPEG 直傳在 mesh 上頻寬不可行。**

### Test 2.0: Mesh 頻寬基準

```bash
# drone-16 (server)
iperf3 -s -B 10.0.0.16

# drone-15 (client) — 跑 30 秒觀察穩定性與波動
iperf3 -c 10.0.0.16 -B 10.0.0.15 -t 30 -i 1

# 同時記錄 mesh 品質
sudo batctl -m bat0 o           # originator table
sudo batctl -m bat0 tp 10.0.0.16   # batman throughput test（如可用）
```

| 量測 | 記錄值 | 判定基準 |
|------|--------|----------|
| Avg throughput | ____ Mbps | ≥ 6 Mbps → 可嘗試 720p |
| Min throughput | ____ Mbps | ≥ 3 Mbps（最差瞬間） |
| Jitter | ____ ms | < 20ms |
| Packet loss | ____ % | < 5% |

> **Bitrate 決策規則**：視訊 target bitrate = iperf3 **min throughput × 60%**
>
> | iperf3 min | 720p x264 bitrate | 1080p 可行性 |
> |-----------|-------------------|-------------|
> | < 3 Mbps | ❌ 不可行 | ❌ |
> | 3-6 Mbps | 1000-1500 kbps | ❌ |
> | 6-10 Mbps | 1500-2000 kbps | 勉強（2500 kbps） |
> | > 10 Mbps | 2000 kbps | ✅ 3000-4000 kbps |

---

### Test 2.1: ★ x264enc — 720p over bat0 (使用測試影片)

> 使用測試影片檔案避免 camera 相容性問題

```bash
# === drone-16 (RX) ===
gst-launch-1.0 -v \
  udpsrc port=5600 caps="application/x-rtp,media=video,encoding-name=H264,clock-rate=90000" \
  ! rtpjitterbuffer latency=100 \
  ! rtph264depay \
  ! h264parse \
  ! avdec_h264 \
  ! videoconvert \
  ! fpsdisplaysink text-overlay=true video-sink=autovideosink sync=false
```

```bash
# === drone-10 (TX) — 使用測試影片 ===
# bitrate 根據 Test 2.0 調整（此處假設 mesh min ~8Mbps → 設 1500kbps）
gst-launch-1.0 -v \
  filesrc location=/tmp/test_720p_3min.mp4 \
  ! decodebin \
  ! videoconvert \
  ! x264enc \
      tune=zerolatency \
      speed-preset=ultrafast \
      bitrate=1500 \
      key-int-max=15 \
      threads=2 \
      option-string="bframes=0:ref=1:rc-lookahead=0:sync-lookahead=0" \
  ! "video/x-h264,profile=baseline" \
  ! h264parse config-interval=1 \
  ! rtph264pay config-interval=1 pt=96 mtu=1200 \
  ! udpsink host=10.0.0.16 port=5600 sync=false
```

**Mesh 專用調整（vs Ethernet）：**

| 參數 | Ethernet 值 | bat0 值 | 原因 |
|------|------------|---------|------|
| `rtpjitterbuffer latency` | 50ms | **100ms** | 吸收無線抖動 |
| `mtu` (rtph264pay) | 1400 | **1200** | batman-adv header ~32B + 可能的 VXLAN 開銷 |
| `key-int-max` | 30 | **15** | 每 0.5s 一個 I-frame，丟包後更快恢復畫面 |
| `bitrate` | 2000 | **1500** | 留餘量給 batman OGM + sdr_client telemetry |

---

### Test 2.2: ★ x264enc — 1080p over bat0 (使用測試影片)

> ⚠️ **僅在 Test 2.0 throughput min > 8 Mbps 時嘗試。**

```bash
# === drone-16 (RX) — 同 Test 2.1 ===

# === drone-10 (TX) — 使用 1080p 測試影片 ===
gst-launch-1.0 -v \
  filesrc location=/tmp/test_1080p_3min.mp4 \
  ! jpegdec \
  ! videoconvert \
  ! x264enc \
      tune=zerolatency \
      speed-preset=ultrafast \
      bitrate=3000 \
      key-int-max=15 \
      threads=3 \
      option-string="bframes=0:ref=1:rc-lookahead=0:sync-lookahead=0" \
  ! "video/x-h264,profile=baseline" \
  ! h264parse config-interval=1 \
  ! rtph264pay config-interval=1 pt=96 mtu=1200 \
  ! udpsink host=10.0.0.16 port=5600 sync=false
```

> 雙重壓力：CPU 軟體編碼 62-75% + mesh 頻寬限制。
> **同時監控溫度**，RPi 5 無風扇 1080p 編碼數分鐘必觸發降頻。

> 若失敗 → 1080p@15fps fallback：

```bash
gst-launch-1.0 -v \
  filesrc location=/tmp/test_1080p_3min.mp4 \
  ! decodebin \
  ! videoconvert \
  ! x264enc tune=zerolatency speed-preset=ultrafast bitrate=2000 \
      key-int-max=15 threads=2 \
      option-string="bframes=0:ref=1:rc-lookahead=0:sync-lookahead=0" \
  ! "video/x-h264,profile=baseline" \
  ! h264parse config-interval=1 \
  ! rtph264pay config-interval=1 pt=96 mtu=1200 \
  ! udpsink host=10.0.0.16 port=5600 sync=false
```

---

### Test 2.3: RTCP RTT 延遲測量 (使用測試影片)

> 使用 GStreamer rtpbin 實現雙向 RTCP 通信，通過 RTCP RR 中的 LSR/DLSR 計算精確 RTT。
> **此測試使用測試影片檔案** 避免 camera 相容性問題。

**前置：生成測試影片（720p 3分鐘）**
```bash
ffmpeg -f lavfi -i testsrc=duration=180:size=1280x720:rate=30 \
  -c:v libx264 -pix_fmt yuv420p -crf 23 -y /tmp/test_720p_3min.mp4

scp /tmp/test_720p_3min.mp4 drone-10:/tmp/
```

**TX 端 (drone-10) - 發送 RTP + RTCP SR + 接收 RTCP RR:**
```bash
gst-launch-1.0 -v rtpbin name=rtpbin latency=50 \
  filesrc location=/tmp/test_720p_3min.mp4 ! decodebin ! \
  videoconvert ! x264enc tune=zerolatency speed-preset=ultrafast bitrate=2000 ! \
  h264parse ! rtph264pay ! rtpbin.send_rtp_sink_0 \
  rtpbin.send_rtp_src_0 ! udpsink host=10.0.0.16 port=5000 \
  rtpbin.send_rtcp_src_0 ! udpsink host=10.0.0.16 port=5001 sync=false async=false \
  udpsrc port=5005 ! rtpbin.recv_rtcp_sink_0
```

**RX 端 (drone-16) - 接收 RTP + 發送 RTCP RR:**
```bash
gst-launch-1.0 -v rtpbin name=rtpbin latency=50 \
  udpsrc port=5000 caps='application/x-rtp,media=video,clock-rate=90000,encoding-name=H264' ! \
  rtpbin.recv_rtp_sink_0 rtpbin. ! rtph264depay ! h264parse ! avdec_h264 ! \
  videoconvert ! fpsdisplaysink sync=false \
  udpsrc port=5001 ! rtpbin.recv_rtcp_sink_0 \
  rtpbin.send_rtcp_src_0 ! udpsink host=10.0.0.87 port=5005 sync=false async=false
```

**Python RTT 計算腳本（在 TX 端執行）:**
```bash
python3 << 'EOF'
import socket, struct, time

sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
sock.bind(('0.0.0.0', 5005))

rtts = []
for i in range(60):  # 收集 60 個樣本
    data, addr = sock.recvfrom(2048)
    recv_time = time.time()
    
    pt = data[1]
    rc = data[0] & 0x1f
    
    if pt == 201 and rc > 0:  # RR with report blocks
        lsr = struct.unpack('>I', data[24:28])[0]
        dlsr = struct.unpack('>I', data[28:32])[0]
        
        # RTT = DLSR * 2 (one-way delay approximation)
        rtt_ms = (dlsr / 65536.0) * 2 * 1000
        rtts.append(rtt_ms)
        print(f"Sample {i+1}: RTT ≈ {rtt_ms:.1f} ms")

sock.close()

if rtts:
    print(f"\n=== Results ({len(rtts)} samples) ===")
    print(f"Avg RTT: {sum(rtts)/len(rtts):.1f} ms")
    print(f"Min: {min(rtts):.1f} ms, Max: {max(rtts):.1f} ms")
EOF
```

**量測項目：**

| 量測項目 | Ethernet | bat0 | 目標 |
|----------|----------|------|------|
| RTT | ___ ms | ___ ms | < 200ms |
| Jitter | ___ ms | ___ ms | < 50ms |
| Packet Loss | ___ % | ___ % | < 1% |

**使用 Ethernet (替代 bat0):**
- TX 發送到 RX: `host=10.101.129.16`
- RX 發送到 TX: `host=10.101.129.10`

---

### Test 2.3: MPEG-4 — 720p over bat0（x264 CPU 過高時的備案）

> 若 Test 2.1 的 x264enc 導致 CPU > 85% 或溫度 > 80°C，改用 mp4v 降低 CPU 負載。
> 代價：同 bitrate 下頻寬需求比 x264 多 ~30-50%。

```bash
# === drone-16 (RX) ===
gst-launch-1.0 -v \
  udpsrc port=5600 caps="application/x-rtp,media=video,encoding-name=MP4V-ES,clock-rate=90000" \
  ! rtpjitterbuffer latency=100 \
  ! rtpmp4vdepay \
  ! avdec_mpeg4 \
  ! videoconvert \
  ! fpsdisplaysink text-overlay=true video-sink=autovideosink sync=false

# === drone-15 (TX) — 720p ===
gst-launch-1.0 -v \
  v4l2src device=/dev/video0 \
  ! "image/jpeg,width=1280,height=720,framerate=30/1" \
  ! jpegdec ! videoconvert \
  ! avenc_mpeg4 bitrate=1500000 \
  ! rtpmp4vpay mtu=1200 \
  ! udpsink host=10.0.0.16 port=5600 sync=false
```

---

## 6. Phase 3：進階驗證（Optional）

### Test 3.1: Ground Station 直收（drone-15 → local）

```bash
# local (RX) — 透過 bat0
gst-launch-1.0 -v \
  udpsrc port=5600 caps="application/x-rtp,media=video,encoding-name=H264,clock-rate=90000" \
  ! rtpjitterbuffer latency=100 \
  ! rtph264depay ! h264parse ! avdec_h264 \
  ! videoconvert ! autovideosink sync=false

# drone-15 (TX) — 改 host=10.0.0.87
```

### Test 3.2: Video + SDR Telemetry 共存

```bash
# 確認 sdr_client telemetry 與 video stream 共存不互搶頻寬
# drone-15: 啟動 sdr_client + video stream
sudo systemctl start sdr-client
# 同時啟動 video TX pipeline

# 監控：
htop                                                  # CPU 全貌
nload bat0                                            # 總頻寬使用
sudo batctl -m bat0 o                                 # mesh 路由穩定性
watch -n 2 'cat /sys/class/thermal/thermal_zone0/temp' # 溫度
```

### Test 3.3: 長時間穩定性（5 分鐘錄製）

```bash
# drone-16 (RX) — 錄製驗證穩定性
gst-launch-1.0 -v \
  udpsrc port=5600 caps="application/x-rtp,media=video,encoding-name=H264,clock-rate=90000" \
  ! rtpjitterbuffer latency=100 \
  ! rtph264depay ! h264parse \
  ! mp4mux ! filesink location=/tmp/test_720p_bat0_5min.mp4

# 5 分鐘後 Ctrl+C，檢查：
ffprobe /tmp/test_720p_bat0_5min.mp4
# 確認：duration ≈ 300s, avg_frame_rate ≈ 30, 無 corruption

# 同時在 TX 端記錄溫度曲線：
while true; do
  echo "$(date +%H:%M:%S) $(cat /sys/class/thermal/thermal_zone0/temp)"
  sleep 5
done | tee /tmp/thermal_log.txt
```

### Test 3.4: Headless RX（無 display 環境）

> 若 drone-16 沒有接螢幕，用 fakesink 驗證 pipeline 穩定性 + 量測：

```bash
# drone-16 (RX) — headless
gst-launch-1.0 -v \
  udpsrc port=5600 caps="application/x-rtp,media=video,encoding-name=H264,clock-rate=90000" \
  ! rtpjitterbuffer latency=100 \
  ! rtph264depay ! h264parse ! avdec_h264 \
  ! fpsdisplaysink text-overlay=false video-sink=fakesink sync=false signal-fps-measurements=true
# FPS 會印在 terminal stdout
```

---

## 7. 量測記錄總表

| Test | Link | Res | FPS | 方案 | Bitrate (target) | Bitrate (actual) | CPU% | Temp °C | Latency | RX FPS | Loss | Pass |
|------|------|-----|-----|------|-------------------|------------------|------|---------|---------|--------|------|------|
| 1.0 | Eth | - | - | iperf3 baseline | - | 938 Mbps | - | - | - | - | - | ✅ |
| **1.1** | **Eth** | **720p** | **~15** | **★ x264enc** | **2000k** | - | **~25** | **49** | - | - | - | ⚠️ |
| **1.2** | **Eth** | **1080p** | **~15** | **★ x264enc** | **4000k** | - | **~25** | **49** | - | - | - | ⚠️ |
| 1.2b | Eth | 1080p | 15 | ★ x264enc | 2500k | - | - | - | - | - | - | |
| 1.3 | Eth | 720p | - | MPEG-4 (mp4v) | 2000k | - | - | 49 | - | - | - | ⚠️ |
| 1.3 | Eth | 1080p | 30 | MPEG-4 (mp4v) | 4000k | - | - | - | - | - | - | |
| 1.4 | Eth | 720p | 30 | VLC RTSP | 2000k | - | - | - | - | - | - | |
| 1.5 | Eth | 720p | - | MJPEG 直傳 | N/A | ~15-20M | <5 | 48 | - | - | - | ⚠️ |
| 1.5 | Eth | 1080p | 30 | MJPEG 直傳 | N/A | - | - | - | - | - | - | |
| 2.0 | bat0 | - | - | iperf3 baseline | - | 6.4 Mbps | - | - | - | - | <1% | ✅ |
| **2.1** | **bat0** | **720p** | **-** | **★ x264enc** | **1500k** | - | - | **48.5** | - | - | - | ⚠️ |
| **2.2** | **bat0** | **1080p** | **30** | **★ x264enc** | **3000k** | - | - | - | - | - | - | |
| 2.2b | bat0 | 1080p | 15 | ★ x264enc | 2000k | - | - | - | - | - | - | |
| 2.3 | bat0 | 720p | 30 | MPEG-4 (mp4v) | 1500k | - | - | - | - | - | - | |

---

## 8. 判定準則

| 等級 | 延遲 | FPS | Packet Loss | 溫度 | 判定 |
|------|-------|-----|-------------|------|------|
| ✅ 優 | < 200ms | ≥ 28 fps | < 1% | < 70°C | 可用於即時遙控 |
| ⚠️ 可 | 200-500ms | ≥ 20 fps | < 5% | 70-80°C | 可用於監控，遙控需注意 |
| ❌ 不可 | > 500ms | < 20 fps | > 5% | > 80°C | 不適合部署，降規格 |

### 降規格決策樹

```
1080p@30fps 失敗？
  ├─ CPU > 85% → 降至 1080p@15fps (Test 1.2b / 2.2b)
  ├─ 溫度 > 80°C → 確認散熱 → 仍不行則降至 720p
  ├─ mesh 頻寬不足 → 降 bitrate 至 2000k → 仍不行降至 720p
  └─ 720p@30fps 仍失敗？
      ├─ 降 bitrate 至 1000k
      ├─ 降 FPS 至 15
      └─ 最終 fallback: 480p@15fps bitrate=800k
```

---

## 9. 故障排除

### Pipeline 啟動失敗

```bash
# camera 基本連通
gst-launch-1.0 v4l2src device=/dev/video0 ! videoconvert ! autovideosink

# 確認 x264enc 存在
gst-inspect-1.0 x264enc

# 若報 "not negotiated" — camera 不支援指定解析度/幀率
# 改用 camera 實際支援的 caps（參考 v4l2-ctl --list-formats-ext 輸出）
```

### 延遲過高（> 500ms）

```bash
# 1. 確認 TX 端 sync=false
# 2. 確認 tune=zerolatency
# 3. 減少 RX jitter buffer（代價：可能花屏）
#    rtpjitterbuffer latency=30
# 4. 檢查是否 camera 本身有內部緩衝：
gst-launch-1.0 v4l2src device=/dev/video0 \
  ! "video/x-raw,width=1280,height=720,framerate=30/1" \
  ! videoconvert ! autovideosink sync=false
#    對比此畫面延遲（camera raw → display）
```

### 溫度過高觸發降頻

```bash
# 確認是否正在降頻
vcgencmd get_throttled
# Bit 1 = arm frequency capped
# Bit 2 = currently throttled

# 即時頻率
cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_cur_freq
# 正常 2.4GHz = 2400000，降頻 = 1500000

# 解法：
# 1. 加裝主動散熱（RPi 5 Active Cooler）
# 2. 降 threads（減少同時活躍核心數）
# 3. 降解析度或幀率
```

### Mesh 上畫面嚴重卡頓

```bash
# 1. 先確認 iperf3 即時頻寬是否足夠
iperf3 -c 10.0.0.16 -t 5 -B 10.0.0.15

# 2. 降 bitrate（設為 iperf min 的 50%）
# 3. 增加 RX jitter buffer
#    rtpjitterbuffer latency=200
# 4. 縮短 I-frame 間隔
#    key-int-max=10（每 0.33 秒一個 I-frame）
# 5. 最終手段：降解析度
#    width=640,height=480
```

---

## 10. 測試執行 Checklist

### 前置
- [ ] 兩台 RPi 5 安裝 GStreamer + iperf3 + htop
- [ ] 確認 camera 支援的格式/解析度/幀率
- [ ] 確認 `x264enc` 可用、`v4l2h264enc` 不可用
- [ ] 確認散熱風扇運作（閒置溫度 < 50°C）
- [ ] Ethernet + bat0 ping 連通

### Phase 1 — Ethernet（驗證 CPU/溫度/延遲基準）
- [ ] **1.0** Ethernet iperf3 baseline
- [ ] **1.1** ★ x264enc 720p → 記錄 CPU / 溫度 / 延遲 / FPS
- [ ] **1.2** ★ x264enc 1080p → 記錄 CPU / 溫度 / 延遲 / FPS
- [ ] **1.2b** (若 1.2 CPU>85%) x264enc 1080p@15fps fallback
- [ ] **1.3** MPEG-4 720p + 1080p → 與 x264enc 比較 CPU
- [ ] **1.4** VLC RTSP 快速驗證
- [ ] **1.5** MJPEG 直傳 → 延遲 baseline 參考
- [ ] **1.6** (若舊版 C920) H.264 直出

### Phase 2 — bat0 Mesh（高壓縮優先）
- [ ] **2.0** bat0 iperf3 baseline（30 秒）→ 決定 bitrate
- [ ] **2.1** ★ x264enc 720p over bat0
- [ ] **2.2** ★ x264enc 1080p over bat0（若 2.0 min > 8 Mbps）
- [ ] **2.2b** (若 2.2 失敗) x264enc 1080p@15fps
- [ ] **2.3** MPEG-4 720p over bat0（若 x264 CPU 過高）

### Phase 3 — 進階（Optional）
- [ ] **3.1** Ground station 直收
- [ ] **3.2** Video + SDR Telemetry 共存
- [ ] **3.3** 5 分鐘長時間穩定性 + 溫度曲線
- [ ] **3.4** Headless RX 驗證
