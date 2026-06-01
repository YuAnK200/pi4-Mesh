# VXLAN setup script for drone-15/16
# Creates VXLAN tunnel to local gateway

# Drone IP configuration
REMOTE_IP="192.168.2.1"
LOCAL_IP="192.168.2.15"
VXLAN_ID="42"
VXLAN_PORT="4789"

# 1. Create VXLAN interface
ip link add vxlan0 type vxlan id $VXLAN_ID remote $REMOTE_IP local $LOCAL_IP dstport $VXLAN_PORT

# 2. Bring up VXLAN interface
ip link set vxlan0 up

# 3. Add VXLAN to batman-adv
batctl if add vxlan0

# 4. Ensure bat0 is up
ip link set bat0 up
