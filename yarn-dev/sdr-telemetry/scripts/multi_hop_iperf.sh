#!/bin/bash
# Simple multi-hop iperf test script
# Usage: ./multi_hop_iperf.sh [hop_count]
# Examples:
#   ./multi_hop_iperf.sh 1    # Test 1 hop (drone-16 -> local)
#   ./multi_hop_iperf.sh 2    # Test 2 hops (drone-5 -> local)
#   ./multi_hop_iperf.sh 3    # Test 3 hops (drone-10 -> local)
#   ./multi_hop_iperf.sh 4    # Test 4 hops (drone-11 -> local)

SERVER="10.0.0.87"
PORT=5001

declare -A DRONES=(
    [1]="10.101.129.16"
    [2]="10.101.129.5"
    [3]="10.101.129.10"
    [4]="10.101.129.11"
)

SIZES=(500 1000 2000)
RATES=(100 250 500 1000)

echo "=== Multi-Hop iPerf Test ==="
echo "Testing hop: $1"
echo ""

HOPS=$1

if [ -z "$HOPS" ]; then
    echo "Usage: $0 <hop_count>"
    echo "  1 = drone-16 -> local"
    echo "  2 = drone-5 -> local"
    echo "  3 = drone-10 -> local"
    echo "  4 = drone-11 -> local"
    exit 1
fi

SOURCE_IP=${DRONES[$HOPS]}
if [ -z "$SOURCE_IP" ]; then
    echo "Invalid hop count: $HOPS"
    exit 1
fi

echo "Source: $SOURCE_IP (hop $HOPS)"
echo ""

# Function to run test
run_test() {
    local size=$1
    local rate=$2
    
    # Calculate bandwidth: rate * size * 8 bits
    local bandwidth=$((rate * size * 8))
    local bw_str="${bandwidth}k"
    
    echo "Testing: size=${size}B, rate=${rate}pps, bw=${bw_str}"
    
    ssh -o StrictHostKeyChecking=no -o ConnectTimeout=10 $SOURCE_IP \
        "iperf -c $SERVER -p $PORT -u -b $bw_str -l $size -t 20 2>&1" | grep -E "^\[ ID\]|seconds"
    
    echo ""
}

# Run tests
echo "=== Test Results ==="
echo "Size | Rate | Bandwidth | Transfer | Jitter | Lost/Total"
echo "-----|------|-----------|----------|--------|------------"

for size in "${SIZES[@]}"; do
    for rate in "${RATES[@]}"; do
        # Skip unrealistic combinations
        if [ $size -eq 500 ] && [ $rate -gt 500 ]; then
            continue
        fi
        if [ $size -eq 2000 ] && [ $rate -lt 250 ]; then
            continue
        fi
        
        bandwidth=$((rate * size * 8))
        bw_str="${bandwidth}k"
        
        result=$(ssh -o StrictHostKeyChecking=no -o ConnectTimeout=30 $SOURCE_IP \
            "iperf -c $SERVER -p $PORT -u -b $bw_str -l $size -t 15 2>&1" | grep "sec")
        
        # Parse result
        transfer=$(echo "$result" | awk '{print $4}')
        bandwidth=$(echo "$result" | awk '{print $5}')
        jitter=$(echo "$result" | awk '{print $7}')
        lost=$(echo "$result" | grep "datagrams" | awk '{print $6}')
        total=$(echo "$result" | grep "datagrams" | awk '{print $8}')
        
        echo "${size}B | ${rate}pps | $bw_str | $transfer | $jitter | $lost/$total"
    done
done

echo ""
echo "=== Ping Latency Test ==="
ping -c 10 $SERVER
