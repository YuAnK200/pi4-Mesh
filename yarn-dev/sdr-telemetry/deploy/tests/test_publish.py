#!/usr/bin/env python3
"""
Simulate Gateway ZMQ PUB — publish fake batman-adv telemetry data.

Usage:
  python3 test_publish.py --bind tcp://0.0.0.0:5556 --drones 3 --interval 1
"""

import argparse
import json
import random
import time

import zmq


def fake_telemetry(drone_ip: str, drone_id: str) -> dict:
    """Generate a fake telemetry Message envelope (same format as real Gateway)."""
    return {
        "type": 1,  # MessageType::TELEMETRY
        "id": "",
        "target": "",
        "source": drone_ip,
        "payload": {
            "timestamp_ms": int(time.time() * 1000),
            "mesh_iface": "mesh0",
            "originators": [
                {
                    "orig_address": f"aa:bb:cc:dd:ee:{i:02x}",
                    "neigh_address": f"11:22:33:44:55:{i:02x}",
                    "hard_ifname": "wlan0",
                    "hard_ifindex": 3,
                    "last_seen_msecs": random.randint(100, 5000),
                    "tq": random.randint(100, 255),
                    "throughput": random.randint(1000, 50000),
                    "best": i == 0,
                }
                for i in range(random.randint(2, 5))
            ],
            "neighbors": [
                {
                    "neigh_address": f"11:22:33:44:55:{i:02x}",
                    "hard_ifname": "wlan0",
                    "hard_ifindex": 3,
                    "last_seen_msecs": random.randint(100, 2000),
                    "throughput": random.randint(1000, 50000),
                }
                for i in range(random.randint(1, 3))
            ],
            "trans_global": [],
            "trans_local": [],
            "originators_ok": True,
            "neighbors_ok": True,
            "trans_global_ok": True,
            "trans_local_ok": True,
        },
    }


def main():
    parser = argparse.ArgumentParser(description="Fake Gateway ZMQ PUB")
    parser.add_argument(
        "--bind",
        default="tcp://0.0.0.0:5556",
        help="ZMQ PUB bind address (default: tcp://0.0.0.0:5556)",
    )
    parser.add_argument(
        "--interval",
        type=float,
        default=1.0,
        help="Publish interval in seconds (default: 1.0)",
    )
    parser.add_argument(
        "--drones",
        type=int,
        default=3,
        help="Number of simulated drones (default: 3)",
    )
    args = parser.parse_args()

    ctx = zmq.Context()
    pub = ctx.socket(zmq.PUB)
    pub.bind(args.bind)

    print(f"[FakePUB] Bound to {args.bind}")
    print(f"[FakePUB] Simulating {args.drones} drone(s), interval={args.interval}s")
    print(f"[FakePUB] Waiting 1s for subscribers (ZMQ slow joiner)...")
    time.sleep(1)

    seq = 0
    try:
        while True:
            for i in range(args.drones):
                drone_ip = f"10.0.0.{101 + i}"
                drone_id = f"drone-{i + 1:02d}"
                msg = fake_telemetry(drone_ip, drone_id)
                pub.send_string("telemetry", zmq.SNDMORE)
                pub.send_string(json.dumps(msg))
            seq += 1
            n_orig = sum(
                len(fake_telemetry(f"10.0.0.{101+i}", f"drone-{i+1:02d}")["payload"]["originators"])
                for i in range(args.drones)
            )
            print(f"[FakePUB] Batch #{seq} sent ({args.drones} drones)")
            time.sleep(args.interval)
    except KeyboardInterrupt:
        print(f"\n[FakePUB] Stopped after {seq} batches.")
    finally:
        pub.close()
        ctx.term()


if __name__ == "__main__":
    main()
