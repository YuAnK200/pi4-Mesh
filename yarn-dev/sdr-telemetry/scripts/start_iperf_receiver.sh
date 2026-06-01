#!/bin/bash
# Start iperf multicast receiver on drone
# Usage: ./start_iperf_receiver.sh

MCAST_ADDR="224.0.0.1"
PORT=5001

LOGFILE="iperf_mcast_$(date +%Y%m%d_%H%M%S).log"

echo "Starting iperf Multicast Server"
echo "  Multicast: $MCAST_ADDR:$PORT"
echo "  Log file: $LOGFILE"

# Kill existing iperf
pkill iperf 2>/dev/null || true
sleep 1

# Start iperf server - run in foreground for testing
# Use screen or nohup for background
nohup iperf -s -u -B $MCAST_ADDR -p $PORT > "$LOGFILE" 2>&1 &

PID=$!
echo $PID > iperf.pid

sleep 1

# Check if running
if ps -p $PID > /dev/null 2>&1; then
    echo "✓ iperf server started (PID: $PID)"
    echo "  Log: $LOGFILE"
else
    echo "✗ Failed to start iperf"
    exit 1
fi
