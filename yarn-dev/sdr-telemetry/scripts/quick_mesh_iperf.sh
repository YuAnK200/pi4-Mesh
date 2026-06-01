#!/bin/bash
# Quick MT7916 mesh bandwidth test for drone-5/drone-16 pair
# Uses mesh0 interface directly (80/40/20 MHz channel 36)
# Run on drone-5 (server) and drone-16 (client)

set -e

MESH_IF="mesh0"
PARTNER_IP="10.0.100.5"   # drone-5 mesh IP (when running on drone-16)
if [ "$(hostname)" = "drone-5" ]; then
    PARTNER_IP="10.0.100.16"  # drone-16 mesh IP
fi

DURATION=15

if [ "$1" = "server" ]; then
    echo "Starting iperf3 server on $(hostname) ($PARTNER_IP)"
    iperf3 -s -B $PARTNER_IP
elif [ "$1" = "client" ]; then
    echo "Running iperf3 client to $PARTNER_IP (${DURATION}s)..."
    iperf3 -c $PARTNER_IP -t $DURATION -P 1
else
    echo "Usage: sudo $0 [server|client]"
    exit 1
fi
