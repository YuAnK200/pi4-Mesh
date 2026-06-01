---
title: kcp
type: entity
tags: [transport, udp, reliable, protocol, traffic-sim]
sources: [raw/specs/API_REFERENCE.md, raw/plans/20260420_kcp_traffic_sim_plan.md]
updated: 2026-04-20
---

# KCP — Reliable UDP Transport

Fast reliable protocol on top of UDP, used between Gateway and Client.

## Role in System

Transport layer for `⑤ Gateway ↔ Client` communication. Wraps all messages in a JSON envelope.

## Configuration

| Parameter | Default | Description |
|-----------|---------|-------------|
| mtu | 1200 | Maximum transmission unit |
| nodelay | 1 | Disable Nagle |
| interval_ms | 10 | Internal update interval |
| resend | 2 | Fast resend trigger |
| nc | 1 | Disable congestion control |
| sndwnd | 128 | Send window |
| rcvwnd | 128 | Receive window |

## Message Envelope

```json
{"type": <uint8>, "id": "<correlation_id>", "target": "<ip>", "source": "<ip>", "payload": {...}}
```

## Message Types

| Type | Name | Direction |
|------|------|-----------|
| 1 | TELEMETRY | Client → Gateway |
| 2 | CMD_REQUEST | Gateway → Client |
| 3 | CMD_RESPONSE | Client → Gateway |
| 10 | REGISTER | Client → Gateway |
| 11 | REGISTER_ACK | Gateway → Client |

## Traffic Simulation (via CMD)

KCP CMD channel is used as a **control plane** to orchestrate multicast and video traffic generation across drones. The actual traffic (iperf/GStreamer) flows over the mesh network, not through KCP.

### Architecture

```
Gateway --[KCP CMD_REQUEST: shell cmd]--> Drone A
Drone A --[iperf/ffmpeg via mesh]-------> Drone B, C, D...
Drone A --[KCP CMD_RESPONSE: results]--> Gateway
```

### sdr_cli.py API

#### Legacy mode (unchanged)

```bash
python3 sdr_cli.py --target 10.0.0.15 --command "ls -la"
python3 sdr_cli.py --target 10.0.0.15 --command "iperf -c 224.0.0.1 -u -b 500pps -l 1000 -t 30"
```

#### traffic-start

Start traffic generation on a drone.

```bash
# Multicast sender
python3 sdr_cli.py traffic-start --target 10.0.0.15 \
  --type multicast --role sender \
  --mcast-addr 224.0.0.1 --mcast-port 5001 \
  --pps 500 --packet-size 1000 --duration 30

# Multicast receiver
python3 sdr_cli.py traffic-start --target 10.0.0.11 \
  --type multicast --role receiver \
  --mcast-addr 224.0.0.1 --mcast-port 5001 --duration 30

# Video sender (CBR)
python3 sdr_cli.py traffic-start --target 10.0.0.15 \
  --type video --role sender --receiver-ip 10.0.0.11 \
  --resolution 720p --video-type cbr --bitrate-bps 2000000 --duration 180

# Video sender (VBR)
python3 sdr_cli.py traffic-start --target 10.0.0.15 \
  --type video --role sender --receiver-ip 10.0.0.11 \
  --resolution 1080p --video-type vbr --bitrate-bps 10000000 --duration 180

# Video receiver
python3 sdr_cli.py traffic-start --target 10.0.0.11 \
  --type video --role receiver --sender-ip 10.0.0.15
```

| Parameter | Default | Description |
|-----------|---------|-------------|
| --type | (required) | `multicast` or `video` |
| --role | (required) | `sender` or `receiver` |
| --mcast-addr | 224.0.0.1 | Multicast group address |
| --mcast-port | 5001 | Multicast/RTCP port |
| --pps | 500 | Packets per second (multicast) |
| --packet-size | 1000 | Packet size bytes (multicast) |
| --resolution | 720p | Video resolution: `720p` or `1080p` |
| --video-type | cbr | Encoding: `cbr` or `vbr` |
| --bitrate-bps | 2000000 | Video bitrate in bps |
| --receiver-ip | — | Target drone IP (video sender) |
| --sender-ip | — | Source drone IP (video receiver, for RTCP) |
| --duration | 30 | Test duration in seconds |

#### traffic-stats

Query running stats from a drone.

```bash
python3 sdr_cli.py traffic-stats --target 10.0.0.15
```

Returns iperf/GStreamer output and `ifconfig bat0` network counters.

#### traffic-stop

Kill all traffic generators on a drone.

```bash
python3 sdr_cli.py traffic-stop --target 10.0.0.15
```

### Batch Test Script

`scripts/run_traffic_test.sh` orchestrates multi-drone tests:

```bash
# Multicast only
./run_traffic_test.sh --type multicast --pps 500 --packet-size 1000 --duration 30

# Video only
./run_traffic_test.sh --type video --resolution 720p --video-type cbr --duration 180

# Both simultaneously
./run_traffic_test.sh --type both --duration 30
```

Results are saved to `scripts/results/traffic_sim_<type>_<timestamp>/`.

### Shell Commands Generated

| Subcommand | Shell command sent to drone |
|------------|-----------------------------|
| multicast sender | `iperf -c <addr> -u -b <pps>pps -l <size> -t <dur> -p <port> -B <bind_ip>` |
| multicast receiver | `iperf -s -u -B <addr> -p <port>` |
| video sender | `gst-launch-1.0` pipeline: filesrc → x264enc → rtph264pay → udpsink |
| video receiver | `gst-launch-1.0` pipeline: udpsrc → rtph264depay → avdec_h264 → fakesink |
| traffic-stats | `cat /tmp/mcast_*.txt; cat /tmp/video_*.log; ifconfig bat0` |
| traffic-stop | `pkill -9 -f iperf; pkill -9 gst-launch-1.0` |

## Related

- [[telemetry_server]] — the system that uses KCP
- [[20260420_kcp_traffic_sim_plan]] — traffic simulation plan
