#!/usr/bin/env python3
"""
ZMQ Bridge: Subscribe to Gateway ZMQ PUB → write telemetry to QuestDB via ILP.

Environment variables:
  ZMQ_ENDPOINT     - Gateway ZMQ PUB endpoint (default: tcp://host.docker.internal:5556)
  ZMQ_TOPIC        - ZMQ topic to subscribe (default: telemetry)
  QUESTDB_HOST     - QuestDB hostname (default: questdb)
  QUESTDB_ILP_PORT - QuestDB ILP TCP port (default: 9009)
"""

import json
import os
import signal
import sys
import time

from datetime import datetime, timezone

import zmq
from questdb.ingress import Sender, IngressError, TimestampNanos

# ---------------------------------------------------------------------------
# Configuration from environment
# ---------------------------------------------------------------------------
ZMQ_ENDPOINT     = os.environ.get("ZMQ_ENDPOINT", "tcp://host.docker.internal:5556")
ZMQ_TOPIC        = os.environ.get("ZMQ_TOPIC", "telemetry")
QUESTDB_HOST     = os.environ.get("QUESTDB_HOST", "questdb")
QUESTDB_ILP_PORT = int(os.environ.get("QUESTDB_ILP_PORT", "9009"))

running = True


def signal_handler(sig, frame):
    global running
    print("[Bridge] Shutting down...", flush=True)
    running = False


def process_telemetry(sender: Sender, msg_json: str):
    """Parse telemetry message envelope and write data points to QuestDB."""
    try:
        msg = json.loads(msg_json)
    except json.JSONDecodeError as e:
        print(f"[Bridge] JSON parse error: {e}", flush=True)
        return 0

    payload = msg.get("payload", {})
    source_ip = msg.get("source", "unknown")
    mesh_iface = payload.get("mesh_iface", "")
    ts_ms = payload.get("timestamp_ms", int(time.time() * 1000))
    ts_nanos = TimestampNanos(ts_ms * 1_000_000)
    points = 0

    # batman_originators
    for o in payload.get("originators", []):
        sender.row(
            "batman_originators",
            symbols={
                "source_ip": source_ip,
                "orig_address": o.get("orig_address", ""),
                "neigh_address": o.get("neigh_address", ""),
                "hard_ifname": o.get("hard_ifname", ""),
                "mesh_iface": mesh_iface,
            },
            columns={
                "tq": o.get("tq", 0),
                "throughput": o.get("throughput", 0),
                "last_seen_msecs": o.get("last_seen_msecs", 0),
                "best": o.get("best", False),
            },
            at=ts_nanos,
        )
        points += 1

    # batman_neighbors
    for n in payload.get("neighbors", []):
        sender.row(
            "batman_neighbors",
            symbols={
                "source_ip": source_ip,
                "neigh_address": n.get("neigh_address", ""),
                "hard_ifname": n.get("hard_ifname", ""),
                "mesh_iface": mesh_iface,
            },
            columns={
                "throughput": n.get("throughput", 0),
                "last_seen_msecs": n.get("last_seen_msecs", 0),
            },
            at=ts_nanos,
        )
        points += 1

    # batman_trans_global
    for tg in payload.get("trans_global", []):
        sender.row(
            "batman_trans_global",
            symbols={
                "source_ip": source_ip,
                "tt_address": tg.get("tt_address", ""),
                "orig_address": tg.get("orig_address", ""),
                "mesh_iface": mesh_iface,
            },
            columns={
                "tt_vid": tg.get("tt_vid", 0),
                "tt_ttvn": tg.get("tt_ttvn", 0),
                "tt_crc32": tg.get("tt_crc32", 0),
                "tt_flags": tg.get("tt_flags", 0),
                "best": tg.get("best", False),
            },
            at=ts_nanos,
        )
        points += 1

    # batman_trans_local
    for tl in payload.get("trans_local", []):
        sender.row(
            "batman_trans_local",
            symbols={
                "source_ip": source_ip,
                "tt_address": tl.get("tt_address", ""),
                "mesh_iface": mesh_iface,
            },
            columns={
                "tt_vid": tl.get("tt_vid", 0),
                "tt_crc32": tl.get("tt_crc32", 0),
                "tt_flags": tl.get("tt_flags", 0),
            },
            at=ts_nanos,
        )
        points += 1

    # net_stats
    ns = payload.get("net_stats", {})
    if ns:
        sender.row(
            "net_stats",
            symbols={
                "source_ip": source_ip,
                "iface": ns.get("iface", ""),
            },
            columns={
                "tx_bytes": ns.get("tx_bytes", 0),
                "rx_bytes": ns.get("rx_bytes", 0),
                "tx_packets": ns.get("tx_packets", 0),
                "rx_packets": ns.get("rx_packets", 0),
                "tx_dropped": ns.get("tx_dropped", 0),
                "rx_dropped": ns.get("rx_dropped", 0),
                "tx_errors": ns.get("tx_errors", 0),
                "rx_errors": ns.get("rx_errors", 0),
            },
            at=ts_nanos,
        )
        points += 1

    # wifi_station_stats (RSSI per neighbor)
    for ws in payload.get("wifi_stats", []):
        sender.row(
            "wifi_station_stats",
            symbols={
                "source_ip": source_ip,
                "mac_address": ws.get("mac", ""),
            },
            columns={
                "signal_dbm": ws.get("signal_dbm", 0),
                "tx_bitrate": ws.get("tx_bitrate", ""),
                "rx_packets": ws.get("rx_packets", 0),
                "tx_failed": ws.get("tx_failed", 0),
            },
            at=ts_nanos,
        )
        points += 1

    # drone_status (summary)
    sender.row(
        "drone_status",
        symbols={
            "source_ip": source_ip,
            "mesh_iface": mesh_iface,
        },
        columns={
            "originators_ok": payload.get("originators_ok", False),
            "neighbors_ok": payload.get("neighbors_ok", False),
            "trans_global_ok": payload.get("trans_global_ok", False),
            "trans_local_ok": payload.get("trans_local_ok", False),
            "originator_count": len(payload.get("originators", [])),
            "neighbor_count": len(payload.get("neighbors", [])),
            "net_stats_ok": bool(payload.get("net_stats", {})),
        },
        at=ts_nanos,
    )
    points += 1

    return points


def main():
    signal.signal(signal.SIGINT, signal_handler)
    signal.signal(signal.SIGTERM, signal_handler)

    print(f"[Bridge] ZMQ endpoint: {ZMQ_ENDPOINT}", flush=True)
    print(f"[Bridge] ZMQ topic:    {ZMQ_TOPIC}", flush=True)
    print(f"[Bridge] QuestDB:      {QUESTDB_HOST}:{QUESTDB_ILP_PORT}", flush=True)

    # ZMQ SUB socket
    ctx = zmq.Context()
    sub = ctx.socket(zmq.SUB)
    sub.connect(ZMQ_ENDPOINT)
    sub.setsockopt_string(zmq.SUBSCRIBE, ZMQ_TOPIC)
    sub.setsockopt(zmq.RCVTIMEO, 2000)  # 2s timeout for graceful shutdown
    print(f"[Bridge] Connected to ZMQ, subscribed to '{ZMQ_TOPIC}'", flush=True)

    # QuestDB ILP Sender
    total_messages = 0
    total_points = 0
    last_report = time.time()

    while running:
        try:
            conf = f'tcp::addr={QUESTDB_HOST}:{QUESTDB_ILP_PORT};'
            with Sender.from_conf(conf) as sender:
                print(f"[Bridge] Connected to QuestDB ILP", flush=True)

                while running:
                    try:
                        topic = sub.recv_string()
                        payload = sub.recv_string()
                    except zmq.Again:
                        # recv timeout — check if still running
                        continue

                    n = process_telemetry(sender, payload)
                    sender.flush()
                    total_messages += 1
                    total_points += n

                    # Periodic stats (every 30s)
                    now = time.time()
                    if now - last_report >= 30:
                        print(
                            f"[Bridge] Stats: {total_messages} messages, "
                            f"{total_points} points written",
                            flush=True,
                        )
                        last_report = now

        except IngressError as e:
            print(f"[Bridge] QuestDB connection error: {e}", flush=True)
            print("[Bridge] Reconnecting in 5s...", flush=True)
            time.sleep(5)
        except Exception as e:
            print(f"[Bridge] Unexpected error: {e}", flush=True)
            time.sleep(5)

    print(
        f"[Bridge] Shutdown. Total: {total_messages} messages, "
        f"{total_points} points",
        flush=True,
    )
    sub.close()
    ctx.term()


if __name__ == "__main__":
    main()
