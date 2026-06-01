#!/bin/bash
# Quick batman-adv throughput measurement between two nodes
# Usage: sudo ./quick_batman_test.sh [server|client] [duration]

DURATION=${2:-10}
PARTNER="10.0.0.16"  # Change based on which node this runs on

if [ "$1" = "server" ]; then
    echo "Starting iperf3 server on $PARTNER..."
    iperf3 -s -B $PARTNER
elif [ "$1" = "client" ]; then
    echo "Running iperf3 client to $PARTNER for ${DURATION}s..."
    iperf3 -c $PARTNER -t $DURATION -P 1
else
    echo "Usage: sudo $0 [server|client] [duration]"
    echo "Run 'server' on one node, 'client' on the other."
fi
