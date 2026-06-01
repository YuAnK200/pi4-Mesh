#!/bin/bash
#
# Quick mesh bandwidth test between drone-5 and drone-16
# 20/40/80 MHz channel 36 (5180 MHz)
# Uses mesh0 interface with IPv4
#

set -e

# IP mapping (mesh0)
DRONE5_IP="10.0.100.5"
DRONE16_IP="10.0.100.16"

# Determine local role
LOCAL_IP=$(ip -4 addr show mesh0 2>/dev/null | awk '/inet / {print $2}' | cut -d/ -f1)
case "$LOCAL_IP" in
    $DRONE5_IP) ROLE="drone-5"; PARTNER_IP=$DRONE16_IP ;;
    $DRONE16_IP) ROLE="drone-16"; PARTNER_IP=$DRONE5_IP ;;
    *) echo "Unknown local IP: $LOCAL_IP"; exit 1 ;;
esac

echo "[$ROLE] local_ip=$LOCAL_IP partner=$PARTNER_IP"

DURATION=${1:-15}

# Set bandwidth helper (run on both)
set_bw() {
    local bw=$1
    echo "[$ROLE] Switch mesh to ${bw}MHz..."
    iw dev mesh0 mesh leave 2>/dev/null || true
    sleep 1
    case "$bw" in
        20)  iw dev mesh0 mesh join batman-net freq 5180 ;;
        40)  iw dev mesh0 mesh join batman-net freq 5180 HT40+ ;;
        80)  iw dev mesh0 mesh join batman-net freq 5180 80MHz ;;
        *) echo "Invalid bw: $bw"; exit 1 ;;
    esac
    sleep 4
    # Verify
    local cur=$(iw dev mesh0 info 2>/dev/null | sed -n 's/.*width:[[:space:]]*\([0-9]*\)[[:space:]]*MHz.*/\1/p' | head -1)
    echo "[$ROLE] Current mesh width: ${cur}MHz"
}

if [ "$2" = "parallel" ]; then
    # Master mode: coordinate both nodes
    echo "=== Starting 20/40/80 MHz mesh bandwidth test ==="
    for bw in 20 40 80; do
        echo ""
        echo "--- Testing ${bw}MHz ---"
        
        echo "1. Set bandwidth ${bw}MHz on both..."
        ssh k200@10.101.129.5 "sudo $0 $DURATION set-bw $bw" &
        ssh k200@10.101.129.16 "sudo $0 $DURATION set-bw $bw" &
        wait
        sleep 2
        
        echo "2. Checking peer link..."
        for i in $(seq 1 10); do
            pl5=$(ssh k200@10.101.129.5 "iw dev mesh0 station dump 2>/dev/null | grep 'mesh plink' | awk '{print \$3}' | head -1")
            pl16=$(ssh k200@10.101.129.16 "iw dev mesh0 station dump 2>/dev/null | grep 'mesh plink' | awk '{print \$3}' | head -1")
            echo -n "."
            [ "$pl5" = "ESTAB" ] && [ "$pl16" = "ESTAB" ] && break
            sleep 1
        done
        echo -e "\nPeer link: drone-5=$pl5, drone-16=$pl16"
        
        echo "3. Starting iperf3 server (drone-5)..."
        ssh k200@10.101.129.5 "iperf3 -s -B $DRONE5_IP > /tmp/iperf_svr.log 2>&1 & echo \$! > /tmp/iperf3.pid" 2>/dev/null
        sleep 2
        
        echo "4. Running client (drone-16)..." 
        result=$(ssh k200@10.101.129.16 "iperf3 -c $DRONE5_IP -t $DURATION -P 1 -B $DRONE16_IP 2>&1")
        echo "$result" | sed 's/^\[[^]]*\] *//'
        tcp_bw=$(echo "$result" | sed 's/^\[[^]]*\] *//' | awk '/sender/ {print $5}' | tail -1)
        echo "TCP throughput: ${tcp_bw:-N/A} Mbps"
        
        # Save
        echo "${bw}MHz,TCP,${tcp_bw},Mbps" >> /tmp/mesh_bw_results.csv
    done
    
    echo ""
    echo "=== Test complete ==="
    echo "Results saved to /tmp/mesh_bw_results.csv"
    
else
    # Slave mode
    if [ "$2" = "set-bw" ]; then
        set_bw $3
        exit 0
    fi
    
    # Normal client/server mode
    if [ "$ROLE" = "drone-5" ] && [ "$1" = "server" ]; then
        iperf3 -s -B $LOCAL_IP
    elif [ "$ROLE" = "drone-16" ] && [ "$1" = "client" ]; then
        iperf3 -c $PARTNER_IP -t $DURATION -P 1 -B $LOCAL_IP
    else
        echo "Invalid combination"
        exit 1
    fi
fi
