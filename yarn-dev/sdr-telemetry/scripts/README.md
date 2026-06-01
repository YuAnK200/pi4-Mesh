# Scripts

## sdr_telemetry_debug.py (recommended)
Real-time ZMQ telemetry monitor for net_rates verification. Subscribes to the `telemetry`
topic and displays per-drone `net_rates` (TX / RX bps), key count, and a PASS/FAIL summary.

Usage: `./sdr_telemetry_debug.py [--endpoint|-e ZMQ_ENDPOINT] [--duration|-d SECONDS] [--json|-j]`

| Flag | Default | Description |
|------|---------|-------------|
| `--endpoint` / `-e` | `tcp://127.0.0.1:5556` | ZMQ PUB endpoint |
| `--duration` / `-d` | 0 (run until Ctrl+C) | Auto-stop after N seconds |
| `--json` / `-j` | off | Dump full raw JSON payload for each message |

Examples:
```bash
# Run on GCS (Docker host mode)
./sdr_telemetry_debug.py

# Run against external gateway
./sdr_telemetry_debug.py -e tcp://10.101.129.155:5556 -d 30

# Quick 10-second check
./sdr_telemetry_debug.py -e tcp://10.101.129.155:5556 -d 10

# Dump raw JSON payloads (general-purpose debugging)
./sdr_telemetry_debug.py -e tcp://10.101.129.155:5556 -d 10 -j
```

Exit code: 0 if all drones report `net_rates`, 1 otherwise.

## zmq_telemetry_debug.sh (deprecated — use sdr_telemetry_debug.py)
Legacy bash wrapper. Functionally replaced by `sdr_telemetry_debug.py`.
