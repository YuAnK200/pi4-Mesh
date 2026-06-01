# Telemetry Payload Reference

## Message Envelope

```json
{
  "type": "TELEMETRY",
  "id": "",
  "source": "10.0.0.155",
  "target": "",
  "payload": { ... }
}
```

- `source` is injected by the gateway (drone-155) when relaying via ZMQ PUB
- Payload is serialized as `ZSTD_MSGPACK` on the wire between drone and gateway, then re-serialized as JSON for ZMQ downstream

## Payload Fields

| Field | Type | Description |
|-------|------|-------------|
| `drone_id` | string | Drone identifier |
| `role` | string | Batman gateway mode role |
| `mesh_iface` | string | Mesh interface name (e.g. `"bat0"`) |
| `timestamp_ms` | number | Collection epoch millis |
| `net_stats` | object | Cumulative network statistics from `/sys/class/net/<iface>/statistics/*` |
| `net_rates` | object | Computed deltas per second (bits/sec, packets/sec, drops/sec) |
| `wifi_stats` | array | WiFi RSSI per neighbor station (when `iw` is available) |
| `originators` | array | Batman originator table (OGM-based mesh topology) |
| `neighbors` | array | Batman neighbor table (direct links) |
| `trans_global` | array | Batman global translation table |
| `trans_local` | array | Batman local translation table |
| `originators_ok` | bool | Batctl collection succeeded |
| `neighbors_ok` | bool | Batctl collection succeeded |
| `trans_global_ok` | bool | Batctl collection succeeded |
| `trans_local_ok` | bool | Batctl collection succeeded |
| `gps` | object | GPS data from FC telemetry (when bridge active) |
| `battery` | object | Battery data from FC telemetry (when bridge active) |

### net_stats

Cumulative byte/packet counters read from sysfs.

```json
{
  "iface": "bat0",
  "tx_bytes": 15429368,
  "rx_bytes": 8528659179,
  "tx_packets": 222809,
  "rx_packets": 198765,
  "tx_dropped": 5836,
  "rx_dropped": 12,
  "tx_errors": 0,
  "rx_errors": 0
}
```

### net_rates

Computed deltas between consecutive samples, in **bits per second** (not bytes/sec).

```json
{
  "tx_bps": 99322880,
  "rx_bps": 102900000,
  "tx_pps": 100.0,
  "rx_pps": 98.5,
  "tx_drop_rate": 0.5,
  "rx_drop_rate": 0.0
}
```

Rate formula (`net_stats_collector.cpp:58-59`):

```
tx_bps = (current.tx_bytes - prev.tx_bytes) / dt_s * 8.0
rx_bps = (current.rx_bytes - prev.rx_bytes) / dt_s * 8.0
```

- `dt_s` = `steady_clock` delta in seconds
- `* 8` converts bytes/sec → bits/sec

### originators

Batman originator table (one entry per known mesh node).

```json
{
  "orig": "xx:xx:xx:xx:xx:xx",
  "next_hop": "yy:yy:yy:yy:yy:yy",
  "hard_ifname": "wlan2",
  "hard_ifindex": 5,
  "last_seen_ms": 1234,
  "tq": 200,
  "throughput": 5000,
  "best": true
}
```

### neighbors

Batman direct neighbors (one entry per link).

```json
{
  "neigh": "xx:xx:xx:xx:xx:xx",
  "hard_ifname": "wlan2",
  "hard_ifindex": 5,
  "last_seen_ms": 1234,
  "throughput": 5000
}
```

### wifi_stats

Per-neighbor WiFi signal info (collected via `iw`).

```json
[
  {
    "mac": "xx:xx:xx:xx:xx:xx",
    "signal_dbm": -40,
    "tx_bitrate": "960.7 MBit/s 80MHz HE-MCS 9 HE-NSS 2",
    "rx_packets": 1000,
    "tx_failed": 0
  }
]
```

### gps / battery

From FC telemetry bridge (JSON over UDP, merged with reserved-key protection).

```json
"gps": { "latitude": 24.7765, "longitude": 121.0422, "altitude": 110.1 }
"battery": { "voltage": 13.5, "current": -1.0 }
```

## net_rates Evidence

Captured from drone-155 during 100 Mbps iperf3 traffic:

```
net_rates: { rx_bps: 102880000, tx_bps: 7420 }
net_stats: { tx_bytes: 25341652, rx_bytes: 8706979759 }
```

- `rx_bps ≈ 102.9 Mbps` confirms bits/sec (100 Mbps traffic + ~3% UDP/IP encapsulation overhead)
- Formula matches C++ implementation: `(rx_bytes_delta / dt_s) * 8`

## Monitoring

Use `scripts/sdr_telemetry_debug.py` to subscribe and inspect live payloads:

```bash
# On GCS with ZMQ bridge, or directly on drone-155
./scripts/sdr_telemetry_debug.py -d 10
```
