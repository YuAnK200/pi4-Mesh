# SDR Telemetry Deployment Guide

## 1. IP Plane

### Network Segments

| Network | Subnet | Purpose |
|---------|--------|---------|
| Batman Mesh | 10.0.0.0/24 | Mesh network via batman-adv (all nodes) |
| Ad-hoc Mesh | 192.168.1.0/24 | IBSS direct communication |
| Management | 10.101.129.0/24 | Ethernet/SSH access |

### IP Allocation

| Hostname | Batman IP (10.0.0.x) | Ad-hoc IP (192.168.1.x) | Management IP (10.101.129.x) | WiFi Interface |
|----------|---------------------|--------------------------|------------------------------|----------------------|
| local | 10.0.0.87 | 192.168.1.87 | 10.101.129.87 | wlx00c0cab96bed (IBSS mesh) |
| drone-16 | 10.0.0.16 | 192.168.1.16 | 10.101.129.16 | wlan1 (mesh) |
| drone-10 | 10.0.0.10 | 192.168.1.10 | 10.101.129.10 | wlan0 (mesh) |
| drone-11 | 10.0.0.11 | 192.168.1.11 | 10.101.129.11 | wlan0 (mesh) |
| drone-15 | 10.0.0.15 | 192.168.1.15 | 10.101.129.15 | wlan1 (mesh) |

> **Note**: All nodes use batman-adv mesh via IBSS (ad-hoc) mode on 5GHz.

---

## 2. Architecture

```
┌─────────────────────────────────────────────────────────────────────┐
│                         LOCAL MACHINE (10.0.0.87)                    │
│                                                                     │
│   ┌─────────────┐    ┌─────────────┐    ┌─────────────────────┐   │
│   │   wlx00...  │    │ batman-adv │    │   sdr_server       │   │
│   │ (IBSS mesh)│───►│   (bat0)   │    │ UDP:12345 TCP:5556 │   │
│   └─────────────┘    └─────────────┘    └──────────┬──────────┘   │
│                                                    │                │
│                                             ┌──────┴──────┐        │
│                                             │  backend    │        │
│                                             │ ws://:8765  │        │
│                                             └─────────────┘        │
└─────────────────────────────────────────────────────────────────────┘
            │ bat0 (10.0.0.x)              ▲
            │                    ZMQ        │
            ▼                              │
┌─────────────────────────────────────────────────────────────────────┐
│                      MESH DRONES (10.0.0.x)                         │
│                                                                     │
│   ┌─────────────┐    ┌─────────────┐    ┌─────────────────────┐   │
│   │   wlanX     │    │ batman-adv │    │   sdr_client       │   │
│   │ (IBSS mesh) │───►│   (bat0)   │───►│ (sends to 10.0.0.87)│   │
│   └─────────────┘    └─────────────┘    └─────────────────────┘   │
└─────────────────────────────────────────────────────────────────────┘
```

---

## 3. Deployment Steps

### 3.1 Local Machine Setup (IBSS Mesh + Server)

```bash
# 1. Build sdr_server (if not already built)
cd /home/k200/workspace/yarn/sdr-telemetry
mkdir -p build && cd build
cmake .. && make -j$(nproc)

# 2. Create server config
cat > /tmp/server.json << 'EOF'
{
  "kcp": {
    "mtu": 1200,
    "nodelay": 1,
    "interval_ms": 10,
    "resend": 2,
    "nc": 1,
    "sndwnd": 128,
    "rcvwnd": 128
  },
  "server": {
    "bind_port": 12345,
    "bind_ip": "0.0.0.0"
  },
  "zmq": {
    "pull_endpoint": "tcp://127.0.0.1:5555",
    "pub_endpoint": "tcp://0.0.0.0:5556"
  }
}
EOF

# 3. Setup IBSS mesh (5GHz, channel 149, freq 5745MHz)
INTERFACE="wlx00c0cab96bed"  # your wireless interface
sudo modprobe batman-adv
sudo ip link set $INTERFACE down
sudo iw reg set TW
sudo iw dev $INTERFACE set type ibss
sudo ip link set $INTERFACE up
sudo iw dev $INTERFACE ibss join batman-net 5745 fixed-freq
sudo ip addr add 192.168.1.87/24 dev $INTERFACE
sudo ip addr add 10.0.0.87/24 dev $INTERFACE

# 4. Create bat0 and add interface
sudo ip link add name bat0 type batadv
sudo batctl if add $INTERFACE
sudo ip link set bat0 up
sudo ip addr add 10.0.0.87/24 dev bat0

# 5. Start sdr_server
sudo ./build/bin/sdr_server --config /tmp/server.json &

# 6. Start backend
cd /home/k200/workspace/yarn/sdr-telemetry/deploy/backend
ZMQ_ENDPOINT=tcp://10.0.0.87:5556 ZMQ_CMD_ENDPOINT=tcp://10.0.0.87:5555 python3 backend.py &
```

### 3.2 Drone Setup (All Drones)

All drones use batman-adv mesh via IBSS (ad-hoc) mode on 5GHz.

```bash
# SSH to drone
ssh 10.101.129.x

# Use deploy_all.sh to deploy and start
cd /home/k200/workspace/yarn/sdr-telemetry/scripts

# Deploy to all drones
./deploy_all.sh deploy

# Start services
./deploy_all.sh start

# Or manually (for single drone):
sudo /home/k200/scripts/batman_setup.sh
```

### 3.3 Mesh Drones (drone-10, 11, 15)

```bash
# Use deploy_all.sh
cd /home/k200/workspace/yarn/sdr-telemetry/scripts

# Deploy to all drones
./deploy_all.sh deploy

# Start services
./deploy_all.sh start
```

---

## 4. Verification

### 4.1 Check Services on Local

```bash
# Check ports
ss -tlnp | grep -E "12345|5555|5556|8765"

# Output should show:
# 0.0.0.0:5556  - ZMQ PUB
# 127.0.0.1:5555 - ZMQ PULL
# 0.0.0.0:8765   - WebSocket
```

### 4.2 Check Drone-16

```bash
# SSH to drone-16
ssh 192.168.2.16

# Check client connection
tail -20 /tmp/sdr_client.log

# Expected output:
# [Client] Connected to 10.0.0.87:12345
# [Client] Registered OK — ready to stream
# [Client] Sent TELEMETRY (payload bytes: 371)
```

### 4.3 Check Server Received Telemetry

```bash
# On local machine
tail -20 /tmp/sdr_server_local.log

# Expected:
# [Gateway] Drone drone-16 (10.0.0.16) registered, conv=0x...
# [Gateway] TELEMETRY from drone-16 (10.0.0.16), conv=0x..., payload=371B
```

### 4.4 Check Backend

```bash
# Check WebSocket
ss -tlnp | grep 8765

# Check logs
tail -20 /tmp/backend.log

# Expected:
# [backend] Stats: drones=1, ws_clients=0, zmq_rx=N
```

### 4.5 Test ZMQ Directly

```bash
python3 << 'EOF'
import zmq
ctx = zmq.Context()
sub = ctx.socket(zmq.SUB)
sub.connect('tcp://10.0.0.87:5556')
sub.setsockopt_string(zmq.SUBSCRIBE, 'telemetry')
sub.setsockopt(zmq.RCVTIMEO, 5000)
try:
    topic = sub.recv_string()
    msg = sub.recv_string()
    print(f"Topic: {topic}")
    print(f"Message: {msg[:200]}")
except zmq.Again:
    print("Timeout - no telemetry")
EOF
```

---

## 5. Troubleshooting

### Drone-16 Not Reachable

```bash
# Check if wlan2 is connected to AP
ssh 192.168.2.16 "sudo wpa_cli -i wlan2 status"
# Should show: wpa_state=COMPLETED

# Check batman status on drone-16
ssh 192.168.2.16 "sudo batctl -m bat0 o"

# Check vxlan0 status
ssh 192.168.2.16 "sudo ip addr show vxlan0"

# Check bat0 interfaces
ssh 192.168.2.16 "sudo batctl -m bat0 if"

# Check routes on drone-16
ssh 192.168.2.16 "ip route"

# Check routes on local
sudo ip route | grep 10.0.0

# Test ping to local
ssh 192.168.2.16 "ping -c 2 10.0.0.87"
```

### ZMQ Not Receiving

```bash
# Test ZMQ connection
python3 -c "
import zmq
ctx = zmq.Context()
sub = ctx.socket(zmq.SUB)
sub.connect('tcp://10.0.0.87:5556')
sub.setsockopt_string(zmq.SUBSCRIBE, 'telemetry')
sub.setsockopt(zmq.RCVTIMEO, 3000)
try:
    print('Receiving...')
    topic = sub.recv_string()
    print(f'Got: {topic}')
except:
    print('Timeout')
"

# Check server logs
tail -20 /tmp/sdr_server_local.log | grep TELEMETRY
```

### Client Not Connecting to Server

```bash
# On drone-16
ssh 192.168.2.16 "ping -c 2 10.0.0.87"

# Check client logs
ssh 192.168.2.16 "tail -20 /tmp/sdr_client.log"
```

---

## 6. Scripts

### 6. Scripts

#### deploy_all.sh

```bash
cd /home/k200/workspace/yarn/sdr-telemetry/scripts

# Deploy files to all drones
./deploy_all.sh deploy

# Start batman + sdr-client on all drones
./deploy_all.sh start

# Check status
./deploy_all.sh status

# Stop all services
./deploy_all.sh stop

# Clean up
./deploy_all.sh cleanup
```

#### Drone-16 Network Setup Scripts

drone-16 uses a hybrid approach: wlan1 (5GHz mesh) + wlan2 (2.4G STA) + VXLAN tunnel.

**Order of execution:**

1. **batman_setup.sh** - Setup batman-adv on wlan1 (5GHz mesh)
   ```bash
   sudo /home/k200/scripts/batman_setup.sh
   ```

2. **wifi_connect_ap.sh** - Connect to AP via wlan2 (2.4G)
   ```bash
   sudo /home/k200/scripts/wifi_connect_ap.sh wlan2 batman-2g 12345678
   ```

3. **vxlan.sh** - Setup VXLAN tunnel to local gateway
   ```bash
   sudo /home/k200/scripts/vxlan.sh
   sudo batctl if add vxlan0
   sudo ip link set bat0 up
   ```

4. **Cleanup**
   ```bash
   sudo /home/k200/scripts/batman_setup.sh cleanup
   ```

---

## 7. Quick Reference

| Service | Host | Port | Protocol |
|---------|------|------|----------|
| SDR Server | 10.0.0.87 | 12345 | UDP (KCP) |
| ZMQ PUB | 10.0.0.87 | 5556 | TCP |
| ZMQ PULL | 10.0.0.87 | 5555 | TCP |
| WebSocket | 10.0.0.87 | 8765 | WS |
| Batman Mesh | 10.0.0.0/24 | - | IBSS 5GHz |
