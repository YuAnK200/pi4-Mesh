#!/bin/bash
#
# Single Video Streaming Test - 3 minutes per round
# Usage: ./run_video_streaming_single.sh <tx_mgmt> <tx_mesh> <rx_mgmt> <rx_mesh> <video_file> <rounds> <results_dir>

set -e

TX_MGMT=$1
TX_MESH=$2
RX_MGMT=$3
RX_MESH=$4
VIDEO_FILE=$5
ROUNDS=${6:-10}
RESULTS_DIR=$7

if [ -z "$TX_MGMT" ] || [ -z "$RX_MESH" ]; then
    echo "Usage: $0 <tx_mgmt> <tx_mesh> <rx_mgmt> <rx_mesh> <video_file> <rounds> <results_dir>"
    exit 1
fi

mkdir -p ${RESULTS_DIR}

DURATION=180  # 3 minutes

echo "=========================================="
echo "Video Streaming Test: ${TX_MESH} (TX) → ${RX_MESH} (RX)"
echo "Video: ${VIDEO_FILE}"
echo "Duration: ${DURATION}s (3 min) per round"
echo "Rounds: ${ROUNDS}"
echo "Results: ${RESULTS_DIR}"
echo "=========================================="

echo "[1/4] Checking connectivity..."
ssh -o ConnectTimeout=5 ${TX_MGMT} "echo 'TX OK'" || { echo "TX not reachable"; exit 1; }
ssh -o ConnectTimeout=5 ${RX_MGMT} "echo 'RX OK'" || { echo "RX not reachable"; exit 1; }

echo "[2/4] Ensuring test video exists on TX..."
ssh ${TX_MGMT} "ls -la ${VIDEO_FILE}" || { echo "Test video not found: ${VIDEO_FILE}"; exit 1; }

TOTAL_AVG=0
ROUND_PASS=0

for ((round=1; round<=ROUNDS; round++)); do
    echo ""
    echo "=== Round ${round}/${ROUNDS} ==="
    
    PCAP_FILE="/tmp/video_r${round}.pcap"
    CSV_FILE="${RESULTS_DIR}/video_rtt_r${round}.csv"
    
    echo "[3/4] Starting tshark capture on TX (RTP + RTCP)..."
    ssh ${TX_MGMT} "sudo pkill -9 tshark 2>/dev/null; sudo tshark -i any -w ${PCAP_FILE} 'port 5000 or port 5001' > /tmp/tshark.log 2>&1 &"
    sleep 3
    
    echo "Starting RX pipeline..."
    ssh ${RX_MGMT} "pkill -9 gst-launch-1.0 2>/dev/null; sleep 1; \
gst-launch-1.0 -e rtpbin name=rtpbin latency=50 \
  udpsrc port=5000 caps='application/x-rtp,media=video,clock-rate=90000,encoding-name=H264' ! \
  rtpbin.recv_rtp_sink_0 rtpbin. ! rtph264depay ! h264parse ! avdec_h264 ! \
  videoconvert ! fakesink sync=false \
  udpsrc port=5001 ! rtpbin.recv_rtcp_sink_0 \
  rtpbin.send_rtcp_src_0 ! udpsink host=${TX_MESH} port=5001 sync=false async=false > /tmp/rx.log 2>&1 &" &
    
    sleep 2
    
    echo "Starting TX pipeline..."
    ssh ${TX_MGMT} "pkill -9 gst-launch-1.0 2>/dev/null; sleep 1; \
gst-launch-1.0 -e rtpbin name=rtpbin latency=50 \
  filesrc location=${VIDEO_FILE} ! decodebin ! videorate ! \
  video/x-raw,framerate=30/1 ! videoconvert ! \
  x264enc tune=zerolatency speed-preset=ultrafast bitrate=2000 ! \
  rtph264pay pt=96 ! rtpbin.send_rtp_sink_0 \
  rtpbin.send_rtp_src_0 ! udpsink host=${RX_MESH} port=5000 \
  rtpbin.send_rtcp_src_0 ! udpsink host=${RX_MESH} port=5001 sync=false async=false \
  udpsrc port=5001 ! rtpbin.recv_rtcp_sink_0 > /tmp/tx.log 2>&1 &" &
    
    echo "Running for ${DURATION} seconds (3 minutes)..."
    sleep ${DURATION}
    
    echo "Stopping pipelines..."
    ssh ${TX_MGMT} "pkill -9 gst-launch-1.0 2>/dev/null" &
    ssh ${RX_MGMT} "pkill -9 gst-launch-1.0 2>/dev/null" &
    sleep 2
    
    echo "Stopping tshark and copying capture..."
    ssh ${TX_MGMT} "sudo pkill -9 tshark; sudo chmod 666 ${PCAP_FILE} 2>/dev/null || true"
    sleep 1
    scp ${TX_MGMT}:${PCAP_FILE} ${RESULTS_DIR}/video_r${round}.pcap 2>/dev/null || {
        echo "Warning: Failed to copy pcap"
    }
    ssh ${TX_MGMT} "rm -f ${PCAP_FILE}" 2>/dev/null || true
    
    if [ -f "${RESULTS_DIR}/video_r${round}.pcap" ]; then
        echo "Analyzing RTT for round ${round}..."
        python3 /home/k200/workspace/yarn/sdr-telemetry/scripts/video_test/rtcp_rtt_from_capture.py \
            "${RESULTS_DIR}/video_r${round}.pcap" \
            ${TX_MESH} \
            ${RX_MESH} \
            ${CSV_FILE} > ${RESULTS_DIR}/r${round}_output.txt 2>&1 || true
        
        if [ -f "${CSV_FILE}" ]; then
            ROUND_PASS=$((ROUND_PASS + 1))
            
            AVG=$(tail -5 ${RESULTS_DIR}/r${round}_output.txt 2>/dev/null | grep "Average RTT" | awk '{print $3}' | tr -d 'ms')
            MIN=$(tail -5 ${RESULTS_DIR}/r${round}_output.txt 2>/dev/null | grep "Min RTT" | awk '{print $3}' | tr -d 'ms')
            MAX=$(tail -5 ${RESULTS_DIR}/r${round}_output.txt 2>/dev/null | grep "Max RTT" | awk '{print $3}' | tr -d 'ms')
            SAMPLES=$(tail -5 ${RESULTS_DIR}/r${round}_output.txt 2>/dev/null | grep "Sample count" | awk '{print $3}')
            
            echo "Round ${round}: Avg=${AVG}ms Min=${MIN}ms Max=${MAX}ms Samples=${SAMPLES}"
            
            if [ -n "$AVG" ]; then
                TOTAL_AVG=$(echo "$TOTAL_AVG + $AVG" | bc)
            fi
        else
            echo "Round ${round}: FAILED (no CSV)"
        fi
    else
        echo "Round ${round}: FAILED (no capture)"
    fi
    
    sleep 2
done

echo ""
echo "=========================================="
echo "Summary (${ROUND_PASS}/${ROUNDS} successful rounds)"
echo "=========================================="

if [ $ROUND_PASS -gt 0 ]; then
    AVG_ALL=$(echo "scale=2; $TOTAL_AVG / $ROUND_PASS" | bc)
    
    echo "Average RTT: ${AVG_ALL}ms"
    
    echo ""
    echo "Writing aggregated CSV..."
    {
        echo "round,avg_rtt_ms,min_rtt_ms,max_rtt_ms,samples,tx_ip,rx_ip,video"
        for ((round=1; round<=ROUNDS; round++)); do
            if [ -f "${RESULTS_DIR}/r${round}_output.txt" ]; then
                AVG=$(tail -5 ${RESULTS_DIR}/r${round}_output.txt 2>/dev/null | grep "Average RTT" | awk '{print $3}' | tr -d 'ms')
                MIN=$(tail -5 ${RESULTS_DIR}/r${round}_output.txt 2>/dev/null | grep "Min RTT" | awk '{print $3}' | tr -d 'ms')
                MAX=$(tail -5 ${RESULTS_DIR}/r${round}_output.txt 2>/dev/null | grep "Max RTT" | awk '{print $3}' | tr -d 'ms')
                SAMPLES=$(tail -5 ${RESULTS_DIR}/r${round}_output.txt 2>/dev/null | grep "Sample count" | awk '{print $3}')
                if [ -n "$AVG" ]; then
                    echo "${round},${AVG},${MIN},${MAX},${SAMPLES},${TX_MESH},${RX_MESH},${VIDEO_FILE}"
                fi
            fi
        done
    } > "${RESULTS_DIR}/aggregated.csv"
    
    echo "Aggregated CSV: ${RESULTS_DIR}/aggregated.csv"
fi

echo "=========================================="

if [ $ROUND_PASS -eq $ROUNDS ]; then
    exit 0
else
    exit 1
fi
