#!/usr/bin/env python3
"""
Fake Flight-Controller telemetry sender.

Pushes JSON UDP packets at sdr-client's FC telemetry port (default 20000),
emulating what a MAVLink → JSON bridge would produce. Useful for local e2e
testing of the GPS / Battery integration described in
docs/raw/plans/20260506_gps_udp_integration_plan.md.

Usage:
    python3 scripts/fake_fc_sender.py
    python3 scripts/fake_fc_sender.py --target 127.0.0.1:20000 --rate 5

The lat/lon walks slowly so the dashboard shows movement; voltage drains
gradually so battery looks "real".
"""

import argparse
import json
import math
import random
import socket
import sys
import time


def parse_target(s: str) -> tuple[str, int]:
    host, _, port = s.rpartition(":")
    if not host:
        host = "127.0.0.1"
    return host, int(port)


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--target", default="127.0.0.1:20000",
                    help="UDP target host:port (default 127.0.0.1:20000)")
    ap.add_argument("--rate", type=float, default=5.0,
                    help="packets per second (default 5)")
    ap.add_argument("--lat", type=float, default=24.77653)
    ap.add_argument("--lon", type=float, default=121.042512)
    ap.add_argument("--alt", type=float, default=110.2812)
    ap.add_argument("--voltage", type=float, default=16.2)
    args = ap.parse_args()

    host, port = parse_target(args.target)
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    period = 1.0 / max(0.1, args.rate)

    print(f"[fake_fc] sending FC telemetry to {host}:{port} at {args.rate} Hz", flush=True)

    t0 = time.time()
    n = 0
    try:
        while True:
            t = time.time() - t0
            # Slow circular drift around base lat/lon (~30 m radius)
            dlat = math.cos(t * 0.1) * 0.0003
            dlon = math.sin(t * 0.1) * 0.0003
            voltage = max(13.5, args.voltage - t * 0.001)  # ~1 mV / sec drain
            payload = {
                "gps": {
                    "latitude":  args.lat + dlat + random.uniform(-1e-6, 1e-6),
                    "longitude": args.lon + dlon + random.uniform(-1e-6, 1e-6),
                    "altitude":  args.alt + random.uniform(-0.2, 0.2),
                },
                "battery": {
                    "voltage": round(voltage, 6),
                    "current": -1.0,
                },
            }
            sock.sendto(json.dumps(payload).encode("utf-8"), (host, port))
            n += 1
            if n % max(1, int(args.rate)) == 0:
                print(f"[fake_fc] sent {n} packets, latest={payload}", flush=True)
            time.sleep(period)
    except KeyboardInterrupt:
        print(f"\n[fake_fc] stopped after {n} packets", flush=True)
        return 0


if __name__ == "__main__":
    sys.exit(main())
