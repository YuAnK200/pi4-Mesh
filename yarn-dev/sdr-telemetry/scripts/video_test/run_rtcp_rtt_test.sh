#!/bin/bash
#
# RTCP RTT Test Script for Phase 2
# Usage: ./run_rtcp_rtt_test.sh <rx_drone> [duration_sec] [rounds]
#
# TX is always drone-15
# Example: ./run_rtcp_rtt_test.sh 16 60 10

set -e

RX_DRONE=$1
DURATION=${2:-60}
ROUNDS=${3:-1}

if [ -z "$RX_DRONE" ]; then
    echo "Usage: $0 <rx_drone> [duration_sec] [rounds]"
    echo "Example: $0 16 60 10"
    echo "  rx_drone: 10, 11, 16, 5"
    exit 1
fi

TX_DRONE=15

MGMT_BASE="10.101.129"
TX_IP="${MGMT_BASE}.${TX_DRONE}"
RX_IP="${MGMT_BASE}.${RX_DRONE}"

MESH_BASE="10.0.0"
TX_MESH="${MESH_BASE}.${TX_DRONE}"
RX_MESH="${MESH_BASE}.${RX_DRONE}"

RESULTS_DIR="/tmp/rtcp_rtt_${TX_DRONE}_${RX_DRONE}_$(date +%Y%m%d_%H%M%S)"
mkdir -p ${RESULTS_DIR}

echo "=========================================="
echo "RTCP RTT Test: drone-${TX_DRONE} (TX) -> drone-${RX_DRONE} (RX)"
echo "TX IP (mgmt): ${TX_IP}"
echo "RX IP (mgmt): ${RX_IP}"
echo "TX Mesh: ${TX_MESH}"
echo "RX Mesh: ${RX_MESH}"
echo "Duration: ${DURATION}s per round"
echo "Rounds: ${ROUNDS}"
echo "Results: ${RESULTS_DIR}"
echo "=========================================="

echo "[1/6] Checking connectivity to TX (${TX_IP})..."
ssh -o ConnectTimeout=5 ${TX_IP} "echo 'TX OK'" || { echo "TX not reachable"; exit 1; }

echo "[2/6] Checking connectivity to RX (${RX_IP})..."
ssh -o ConnectTimeout=5 ${RX_IP} "echo 'RX OK'" || { echo "RX not reachable"; exit 1; }

echo "[3/6] Ensuring test video exists on TX..."
ssh ${TX_IP} "ls -la /tmp/test_720p_3min.mp4" || { echo "Test video not found on TX"; exit 1; }

TOTAL_AVG=0
TOTAL_MIN=0
TOTAL_MAX=0
TOTAL_SAMPLES=0
ROUND_PASS=0

for ((round=1; round<=ROUNDS; round++)); do
    echo ""
    echo "=== Round ${round}/${ROUNDS} ==="
    
    PCAP_FILE="/tmp/rtcp_r${round}.pcap"
    CSV_FILE="${RESULTS_DIR}/rtcp_rtt_r${round}.csv"
    
    echo "[4/6] Starting tshark capture on TX (${TX_IP})..."
    ssh ${TX_IP} "sudo pkill -9 tshark 2>/dev/null; sudo tshark -i any -w ${PCAP_FILE} 'port 5001' > /tmp/tshark.log 2>&1 &"
    sleep 3
    
    echo "[4.5/6] Starting RX pipeline on RX (${RX_MESH})..."
    ssh ${RX_IP} "pkill -9 gst-launch-1.0 2>/dev/null; sleep 1; \
gst-launch-1.0 -e rtpbin name=rtpbin latency=50 \
  udpsrc port=5000 caps='application/x-rtp,media=video,clock-rate=90000,encoding-name=H264' ! \
  rtpbin.recv_rtp_sink_0 rtpbin. ! rtph264depay ! h264parse ! avdec_h264 ! \
  videoconvert ! fakesink sync=false \
  udpsrc port=5001 ! rtpbin.recv_rtcp_sink_0 \
  rtpbin.send_rtcp_src_0 ! udpsink host=${TX_MESH} port=5001 sync=false async=false > /tmp/rx.log 2>&1 &" &
    
    sleep 2
    
    echo "[5/6] Starting TX pipeline on TX (${TX_MESH})..."
    ssh ${TX_IP} "pkill -9 gst-launch-1.0 2>/dev/null; sleep 1; \
gst-launch-1.0 -e rtpbin name=rtpbin latency=50 \
  filesrc location=/tmp/test_720p_3min.mp4 ! decodebin ! videorate ! \
  video/x-raw,framerate=30/1 ! videoconvert ! \
  x264enc tune=zerolatency speed-preset=ultrafast bitrate=2000 ! \
  rtph264pay pt=96 ! rtpbin.send_rtp_sink_0 \
  rtpbin.send_rtp_src_0 ! udpsink host=${RX_MESH} port=5000 \
  rtpbin.send_rtcp_src_0 ! udpsink host=${RX_MESH} port=5001 sync=false async=false \
  udpsrc port=5001 ! rtpbin.recv_rtcp_sink_0 > /tmp/tx.log 2>&1 &" &
    
    echo "Running for ${DURATION} seconds..."
    sleep ${DURATION}
    
    echo "Stopping pipelines..."
    ssh ${TX_IP} "pkill -9 gst-launch-1.0 2>/dev/null" &
    ssh ${RX_IP} "pkill -9 gst-launch-1.0 2>/dev/null" &
    sleep 2
    
    echo "Stopping tshark and copying capture..."
    ssh ${TX_IP} "sudo pkill -9 tshark; sudo chmod 666 /tmp/rtcp_r${round}.pcap 2>/dev/null || true"
    sleep 1
    scp ${TX_IP}:/tmp/rtcp_r${round}.pcap ${RESULTS_DIR}/ 2>/dev/null || {
        echo "Warning: Failed to copy pcap, trying to find it..."
        ssh ${TX_IP} "ls -la /tmp/rtcp*.pcap 2>/dev/null || echo 'No pcap found'"
    }
    ssh ${TX_IP} "rm -f /tmp/rtcp_r${round}.pcap" 2>/dev/null || true
    
    if [ -f "${RESULTS_DIR}/rtcp_r${round}.pcap" ]; then
        echo "Analyzing RTT for round ${round}..."
        python3 /home/k200/workspace/yarn/sdr-telemetry/scripts/video_test/rtcp_rtt_from_capture.py \
            "${RESULTS_DIR}/rtcp_r${round}.pcap" \
            ${TX_MESH} \
            ${RX_MESH} \
            ${CSV_FILE} > ${RESULTS_DIR}/r${round}_output.txt 2>&1 || true
        
        if [ -f "${CSV_FILE}" ]; then
            ROUND_PASS=$((ROUND_PASS + 1))
            
            AVG=$(tail -5 ${RESULTS_DIR}/r${round}_output.txt | grep "Average RTT" | awk '{print $3}' | tr -d 'ms')
            MIN=$(tail -5 ${RESULTS_DIR}/r${round}_output.txt | grep "Min RTT" | awk '{print $3}' | tr -d 'ms')
            MAX=$(tail -5 ${RESULTS_DIR}/r${round}_output.txt | grep "Max RTT" | awk '{print $3}' | tr -d 'ms')
            SAMPLES=$(tail -5 ${RESULTS_DIR}/r${round}_output.txt | grep "Sample count" | awk '{print $3}')
            
            echo "Round ${round}: Avg=${AVG}ms Min=${MIN}ms Max=${MAX}ms Samples=${SAMPLES}"
            
            if [ -n "$AVG" ]; then
                TOTAL_AVG=$(echo "$TOTAL_AVG + $AVG" | bc)
                TOTAL_MIN=$(echo "$TOTAL_MIN + $MIN" | bc)
                TOTAL_MAX=$(echo "$TOTAL_MAX + $MAX" | bc)
                TOTAL_SAMPLES=$((TOTAL_SAMPLES + SAMPLES))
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
    MIN_ALL=$(echo "scale=2; $TOTAL_MIN / $ROUND_PASS" | bc)
    MAX_ALL=$(echo "scale=2; $TOTAL_MAX / $ROUND_PASS" | bc)
    
    echo "Average RTT: ${AVG_ALL}ms"
    echo "Avg Min RTT: ${MIN_ALL}ms"
    echo "Avg Max RTT: ${MAX_ALL}ms"
    echo "Total samples: ${TOTAL_SAMPLES}"
    
    echo ""
    echo "Writing aggregated CSV..."
    {
        echo "round,avg_rtt_ms,min_rtt_ms,max_rtt_ms,samples,tx_ip,rx_ip"
        for ((round=1; round<=ROUNDS; round++)); do
            if [ -f "${RESULTS_DIR}/r${round}_output.txt" ]; then
                AVG=$(tail -5 ${RESULTS_DIR}/r${round}_output.txt | grep "Average RTT" | awk '{print $3}' | tr -d 'ms')
                MIN=$(tail -5 ${RESULTS_DIR}/r${round}_output.txt | grep "Min RTT" | awk '{print $3}' | tr -d 'ms')
                MAX=$(tail -5 ${RESULTS_DIR}/r${round}_output.txt | grep "Max RTT" | awk '{print $3}' | tr -d 'ms')
                SAMPLES=$(tail -5 ${RESULTS_DIR}/r${round}_output.txt | grep "Sample count" | awk '{print $3}')
                echo "${round},${AVG},${MIN},${MAX},${SAMPLES},${TX_MESH},${RX_MESH}"
            fi
        done
        echo "avg,${AVG_ALL},${MIN_ALL},${MAX_ALL},${TOTAL_SAMPLES},${TX_MESH},${RX_MESH}"
    } > "${RESULTS_DIR}/aggregated.csv"
    
    echo "Aggregated CSV: ${RESULTS_DIR}/aggregated.csv"
fi

echo ""
echo "All CSVs: ${RESULTS_DIR}/"
ls -la ${RESULTS_DIR}/
echo "=========================================="
