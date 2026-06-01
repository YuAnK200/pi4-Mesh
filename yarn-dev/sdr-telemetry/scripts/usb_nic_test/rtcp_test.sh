#!/usr/bin/env bash
# rtcp_test.sh - RTCP RTT 測試
set -euo pipefail

TX_IP="10.0.0.87"      # local
RX_IP="10.0.0.16"      # drone-16
RX_MGMT="10.101.129.16"
DURATION="${1:-30}"     # 秒
RESOLUTION="${2:-720p}" # 720p 或 1080p
OUTDIR="${3:-/tmp/rtcp_test_$(date +%Y%m%d_%H%M%S)}"

mkdir -p "$OUTDIR"

case "$RESOLUTION" in
    720p)
        VIDEO="/tmp/test_720p_3min.mp4"
        BITRATE=2000
        ;;
    1080p)
        VIDEO="/tmp/test_1080p_3min.mp4"
        BITRATE=4000
        ;;
    *)
        echo "Unknown resolution: $RESOLUTION"
        exit 1
        ;;
esac

echo "=== RTCP RTT Test: $RESOLUTION ==="
echo "Duration: ${DURATION}s"
echo "TX: $TX_IP → RX: $RX_IP"
echo ""

# 1. 啟動 tshark 捕獲 RTCP
echo "Starting tshark capture..."
sudo tshark -i any -w "$OUTDIR/rtcp.pcap" -a duration:$((DURATION + 10)) 'port 5001' &
TSHARK_PID=$!
sleep 2

# 2. 啟動 RX (drone-16)
echo "Starting RX pipeline on drone-16..."
ssh -o StrictHostKeyChecking=no $RX_MGMT "timeout $((DURATION + 10)) gst-launch-1.0 -e rtpbin name=rtpbin latency=50 \
  udpsrc port=5000 caps='application/x-rtp,media=video,clock-rate=90000,encoding-name=H264' ! \
  rtpbin.recv_rtp_sink_0 rtpbin. ! rtph264depay ! h264parse ! avdec_h264 ! \
  videoconvert ! fakesink sync=false \
  udpsrc port=5001 ! rtpbin.recv_rtcp_sink_0 \
  rtpbin.send_rtcp_src_0 ! udpsink host=$TX_IP port=5001 sync=false async=false" > "$OUTDIR/rx.log" 2>&1 &
RX_PID=$!
sleep 2

# 3. 啟動 TX (local)
echo "Starting TX pipeline..."
timeout $DURATION gst-launch-1.0 -e rtpbin name=rtpbin latency=50 \
  filesrc location=$VIDEO ! decodebin ! videorate ! \
  video/x-raw,framerate=30/1 ! videoconvert ! \
  x264enc tune=zerolatency speed-preset=ultrafast bitrate=$BITRATE ! \
  rtph264pay pt=96 ! rtpbin.send_rtp_sink_0 \
  rtpbin.send_rtp_src_0 ! udpsink host=$RX_IP port=5000 \
  rtpbin.send_rtcp_src_0 ! udpsink host=$RX_IP port=5001 sync=false async=false \
  udpsrc port=5001 ! rtpbin.recv_rtcp_sink_0 > "$OUTDIR/tx.log" 2>&1 &
TX_PID=$!

echo "Running test for ${DURATION}s..."
sleep $DURATION

# 4. 停止
echo "Stopping..."
kill $TX_PID 2>/dev/null || true
kill $RX_PID 2>/dev/null || true
sleep 2
sudo kill $TSHARK_PID 2>/dev/null || true
sleep 1

# 5. 分析 RTCP
echo ""
echo "=== Analyzing RTCP ==="
python3 - "$OUTDIR/rtcp.pcap" "$OUTDIR" "$RESOLUTION" "$DURATION" << 'PYEOF'
import sys
pcap_file = sys.argv[1]
out_dir = sys.argv[2]
resolution = sys.argv[3]
duration = sys.argv[4]
import subprocess
import struct
import csv
from datetime import datetime

# 讀取 RTCP SR 和 RR
sr_times = []
rr_times = []
rr_dlsr = []

# SR (Sender Report, pt=200)
result = subprocess.run(
    ["tshark", "-r", pcap_file, "-Y", "rtcp.pt==200", "-T", "fields", "-e", "frame.time_relative"],
    capture_output=True, text=True
)
if result.returncode == 0:
    for line in result.stdout.strip().split('\n'):
        if line:
            try:
                sr_times.append(float(line))
            except:
                pass

# RR (Receiver Report, pt=201) with DLSR
result = subprocess.run(
    ["tshark", "-r", pcap_file, "-Y", "rtcp.pt==201", "-T", "fields", "-e", "frame.time_relative", "-e", "rtcp.ssrc.dlsr"],
    capture_output=True, text=True
)
if result.returncode == 0:
    for line in result.stdout.strip().split('\n'):
        if line:
            parts = line.split('\t')
            if len(parts) >= 1:
                try:
                    rr_times.append(float(parts[0]))
                    dlsr = float(parts[1]) / 65536.0 if len(parts) > 1 and parts[1] else 0
                    rr_dlsr.append(dlsr)
                except:
                    pass

print(f"SR packets: {len(sr_times)}")
print(f"RR packets: {len(rr_times)}")

if len(sr_times) > 0 and len(rr_times) > 0:
    # 計算 RTT: RTT = (RR_receive_time - SR_send_time) - DLSR
    rtts = []
    samples = []
    
    for i, rr_time in enumerate(rr_times):
        # 找到 RR 之前的最近一個 SR
        prev_sr = [t for t in sr_times if t < rr_time]
        if prev_sr:
            sr_time = prev_sr[-1]
            dlsr = rr_dlsr[i] if i < len(rr_dlsr) else 0
            rtt = (rr_time - sr_time) - dlsr
            if 0 < rtt < 1.0:  # 合理範圍
                rtts.append(rtt * 1000)  # 轉換為 ms
                samples.append({
                    'rr_time': rr_time,
                    'sr_time': sr_time,
                    'dlsr': dlsr,
                    'rtt_ms': rtt * 1000
                })
    
    if rtts:
        avg_rtt = sum(rtts) / len(rtts)
        min_rtt = min(rtts)
        max_rtt = max(rtts)
        
        print(f"\n=== RTCP RTT Results ===")
        print(f"Samples: {len(rtts)}")
        print(f"Avg RTT: {avg_rtt:.2f} ms")
        print(f"Min RTT: {min_rtt:.2f} ms")
        print(f"Max RTT: {max_rtt:.2f} ms")
        
        # 寫入 CSV
        csv_file = pcap_file.replace('.pcap', '_rtt.csv')
        with open(csv_file, 'w', newline='') as f:
            writer = csv.writer(f)
            writer.writerow(['sample', 'rr_time', 'sr_time', 'dlsr', 'rtt_ms'])
            for j, s in enumerate(samples):
                writer.writerow([j+1, s['rr_time'], s['sr_time'], s['dlsr'], s['rtt_ms']])
        print(f"CSV saved: {csv_file}")
    else:
        print("No valid RTT samples")
else:
    print("No RTCP packets captured")
PYEOF
