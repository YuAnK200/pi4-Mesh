#!/usr/bin/env python3
"""
ZMQ SUB → QuestDB writer + SQL verification.

Subscribes to ZMQ (real Gateway or test_publish.py), writes N messages
to QuestDB via ILP, then queries to verify data arrived.

Usage:
  python3 test_write_questdb.py \\
    --zmq tcp://127.0.0.1:5556 \\
    --questdb-host localhost \\
    --count 10
"""

import argparse
import json
import time
import urllib.request
import urllib.parse

import zmq
from questdb.ingress import Sender, TimestampNanos


def process_telemetry(sender: Sender, msg_json: str) -> int:
    """Parse telemetry and write to QuestDB. Returns number of points written."""
    msg = json.loads(msg_json)
    payload = msg.get("payload", {})
    source_ip = msg.get("source", "unknown")
    mesh_iface = payload.get("mesh_iface", "")
    ts_ms = payload.get("timestamp_ms", int(time.time() * 1000))
    ts_nanos = TimestampNanos(ts_ms * 1_000_000)
    points = 0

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

    sender.row(
        "drone_status",
        symbols={
            "source_ip": source_ip,
            "mesh_iface": mesh_iface,
        },
        columns={
            "originators_ok": payload.get("originators_ok", False),
            "neighbors_ok": payload.get("neighbors_ok", False),
            "originator_count": len(payload.get("originators", [])),
            "neighbor_count": len(payload.get("neighbors", [])),
        },
        at=ts_nanos,
    )
    points += 1

    return points


def query_questdb(host: str, sql: str) -> str:
    """Execute SQL query via QuestDB REST API and return response body."""
    url = f"http://{host}:9000/exec?query={urllib.parse.quote(sql)}"
    req = urllib.request.Request(url)
    with urllib.request.urlopen(req, timeout=10) as resp:
        return resp.read().decode()


def main():
    parser = argparse.ArgumentParser(description="ZMQ SUB → QuestDB writer + verifier")
    parser.add_argument("--zmq", default="tcp://127.0.0.1:5556", help="ZMQ PUB endpoint")
    parser.add_argument("--questdb-host", default="localhost", help="QuestDB host")
    parser.add_argument("--questdb-ilp-port", type=int, default=9009, help="QuestDB ILP port")
    parser.add_argument("--count", type=int, default=10, help="Messages to consume")
    args = parser.parse_args()

    # ZMQ SUB
    ctx = zmq.Context()
    sub = ctx.socket(zmq.SUB)
    sub.connect(args.zmq)
    sub.setsockopt_string(zmq.SUBSCRIBE, "telemetry")
    print(f"[Test] Connected to ZMQ: {args.zmq}")

    # QuestDB ILP
    with Sender(args.questdb_host, args.questdb_ilp_port) as sender:
        print(f"[Test] Connected to QuestDB ILP: {args.questdb_host}:{args.questdb_ilp_port}")

        received = 0
        total_points = 0
        while received < args.count:
            topic = sub.recv_string()
            payload = sub.recv_string()
            n = process_telemetry(sender, payload)
            sender.flush()
            received += 1
            total_points += n
            source = json.loads(payload).get("source", "?")
            print(f"  [{received}/{args.count}] source={source} → {n} points")

    sub.close()
    ctx.term()

    print(f"\n[Test] Done. Wrote {total_points} points from {received} messages.")
    print("[Test] Waiting 2s for QuestDB to commit...")
    time.sleep(2)

    # Verify via SQL
    print("\n[Test] === Verification ===")

    queries = [
        ("batman_originators", "SELECT count() FROM batman_originators"),
        ("batman_neighbors", "SELECT count() FROM batman_neighbors"),
        ("drone_status", "SELECT count() FROM drone_status"),
    ]

    all_pass = True
    for table_name, sql in queries:
        try:
            result = query_questdb(args.questdb_host, sql)
            data = json.loads(result)
            count = data.get("dataset", [[0]])[0][0]
            status = "✅" if count > 0 else "❌"
            if count == 0:
                all_pass = False
            print(f"  {status} {table_name}: {count} rows")
        except Exception as e:
            print(f"  ❌ {table_name}: query failed — {e}")
            all_pass = False

    # Sample data
    print("\n[Test] === Sample Data (batman_originators, last 5 rows) ===")
    try:
        result = query_questdb(
            args.questdb_host,
            "SELECT source_ip, orig_address, tq, throughput, timestamp "
            "FROM batman_originators ORDER BY timestamp DESC LIMIT 5",
        )
        data = json.loads(result)
        cols = [c["name"] for c in data.get("columns", [])]
        print(f"  {' | '.join(cols)}")
        print(f"  {'-+-'.join('-' * len(c) for c in cols)}")
        for row in data.get("dataset", []):
            print(f"  {' | '.join(str(v) for v in row)}")
    except Exception as e:
        print(f"  Could not fetch sample: {e}")

    print()
    if all_pass:
        print("[Test] ✅ ALL PASS — data successfully stored in QuestDB")
    else:
        print("[Test] ❌ FAIL — some tables have no data")


if __name__ == "__main__":
    main()
