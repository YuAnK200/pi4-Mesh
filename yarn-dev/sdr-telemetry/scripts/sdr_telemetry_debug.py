#!/usr/bin/env python3
"""SDR Telemetry Debug — real-time ZMQ telemetry monitor for net_rates verification."""

import argparse, json, sys, time, zmq

# ── Defaults ──────────────────────────────────────────────────────────────
DEFAULT_ENDPOINT = "tcp://127.0.0.1:5556"
DEFAULT_DURATION = 0  # run until Ctrl+C
TOPIC = "telemetry"


def format_bps(bps):
    if bps >= 1_000_000:
        return f"{bps / 1_000_000:.2f} Mbps"
    if bps >= 1_000:
        return f"{bps / 1_000:.2f} Kbps"
    return f"{bps:.0f} bps"


def make_summary_line(src, nr, rx, tx, n_warn):
    warn = " net_rates MISSING!" if n_warn else ""
    return f"  {src:16s}  {'✓' if nr else '✗':5s}  {format_bps(rx):>12s}  {format_bps(tx):>12s}{warn}"


def run_monitor(endpoint, duration, show_json):
    ctx = zmq.Context()
    sub = ctx.socket(zmq.SUB)
    sub.setsockopt_string(zmq.SUBSCRIBE, TOPIC)
    sub.setsockopt(zmq.RCVTIMEO, 3000)
    sub.connect(endpoint)

    # per-drone state: {source: {rx_list, tx_list, nr_miss_count, nr_hit_count}}
    drones = {}
    count_total = 0
    start = time.time()

    def stop_condition():
        if duration <= 0:
            return False
        return time.time() - start >= duration

    print(f"=== SDR Telemetry Debug ===")
    print(f"  Endpoint:  {endpoint}")
    print(f"  Duration:  {'∞ (Ctrl+C to stop)' if duration <= 0 else f'{duration}s'}")
    print(f"  Topic:     {TOPIC}")
    if show_json:
        print(f"  JSON:      on (raw payload will be shown after each message)")
    print("=" * 50)

    try:
        while not stop_condition():
            try:
                topic = sub.recv_string()
                msg_raw = sub.recv_string()
                msg = json.loads(msg_raw)

                src = msg.get("source", "?")
                payload = msg.get("payload", {})
                keys = sorted(payload.keys())
                nr = payload.get("net_rates", {})
                ns = payload.get("net_stats", {})
                has_nr = "net_rates" in payload
                count_total += 1

                rx_bps = nr.get("rx_bps", 0)
                tx_bps = nr.get("tx_bps", 0)

                if src not in drones:
                    drones[src] = {
                        "rx_list": [],
                        "tx_list": [],
                        "nr_miss": 0,
                        "nr_hit": 0,
                        "first_keys": keys,
                    }
                d = drones[src]
                if has_nr:
                    d["nr_hit"] += 1
                    d["rx_list"].append(rx_bps)
                    d["tx_list"].append(tx_bps)
                else:
                    d["nr_miss"] += 1

                ts = time.strftime("%H:%M:%S")
                nr_str = "nr=✓" if has_nr else "nr=✗"
                keys_str = f"keys={len(keys)}"
                print(
                    f"[{ts}] #{count_total:<5} {src:16s} {nr_str}  "
                    f"TX={format_bps(tx_bps):>12s}  RX={format_bps(rx_bps):>12s}  "
                    f"{keys_str}"
                )

                if show_json:
                    print(f"  RAW JSON:")
                    for line in json.dumps(payload, indent=2).splitlines():
                        print(f"    {line}")

            except zmq.Again:
                if duration > 0:
                    elapsed = time.time() - start
                    remaining = duration - elapsed
                    if remaining > 1:
                        print(f"  (waiting... {remaining:.0f}s left)")
                continue

    except KeyboardInterrupt:
        print("\n(Ctrl+C)")
    finally:
        sub.close()
        ctx.term()

    elapsed = time.time() - start
    print()
    print("=" * 50)
    print(f"SUMMARY  —  {count_total} messages in {elapsed:.1f}s")
    print("=" * 50)
    print(f"{'Source':18s}  {'NR':5s}  {'TX':>12s}  {'RX':>12s}")
    print("-" * 50)

    all_nr = True
    nr_drones = 0
    for src in sorted(drones):
        d = drones[src]
        rx_avg = sum(d["rx_list"]) / len(d["rx_list"]) if d["rx_list"] else 0
        tx_avg = sum(d["tx_list"]) / len(d["tx_list"]) if d["tx_list"] else 0
        miss = d["nr_miss"]
        if miss:
            all_nr = False
        else:
            nr_drones += 1
        warn = " ✗MISSING" if miss else ""
        print(
            f"  {src:16s}  {'✓' if not miss else '✗':5s}  "
            f"{format_bps(tx_avg):>12s}  {format_bps(rx_avg):>12s}{warn}"
        )

    print("-" * 50)
    total_drones = len(drones)
    status_txt = "PASS" if all_nr else "FAIL"
    print(
        f"  Result: {status_txt}  "
        f"{nr_drones}/{total_drones} drones OK  "
        f"({count_total} msgs, {elapsed:.0f}s)"
    )
    return all_nr


# ── Argument parsing ─────────────────────────────────────────────────────


def parse_args():
    parser = argparse.ArgumentParser(
        description="Monitor SDR telemetry ZMQ stream for net_rates verification."
    )
    parser.add_argument(
        "--endpoint",
        "-e",
        default=DEFAULT_ENDPOINT,
        help=f"ZMQ PUB endpoint (default: {DEFAULT_ENDPOINT})",
    )
    parser.add_argument(
        "--duration",
        "-d",
        type=int,
        default=DEFAULT_DURATION,
        help="Auto-stop after N seconds (default: run until Ctrl+C)",
    )
    parser.add_argument(
        "--json",
        "-j",
        action="store_true",
        help="Dump full raw JSON payload for each message",
    )
    return parser.parse_args()


# ── Main ──────────────────────────────────────────────────────────────────


def main():
    args = parse_args()
    ok = run_monitor(args.endpoint, args.duration, args.json)
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
