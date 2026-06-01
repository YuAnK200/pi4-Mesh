#!/usr/bin/env python3
"""TC-2 Backup Node Rejoin Test - Diamond topology 157/156/150/155.

Topology (TC ingress rules + netem 40% loss on D already applied):

        B(156) TQ~253
       /              \
  A(157)               C(150)
       \              /
        D(155) TQ~220   ← backup, lower TQ due to 40% netem egress loss

Test sequence per run:
  1. Verify A→C traffic flows via B (wlan0 L2 src on C = B_MAC)
  2. Block B (wlan0 down) → batman should failover to A→D→C
  3. Measure FAILOVER time:
       T_last_B_pkt  = last UDP pkt C receives via B (L2 src = B_MAC)
       T_first_D_pkt = first UDP pkt C receives via D (L2 src = D_MAC)
       failover_s    = T_first_D_pkt - T_last_B_pkt
  4. Wait stabilize_after_failover, then unblock B
  5. Measure PATH_SWITCH_BACK time:
       T_last_D_pkt  = last UDP pkt C receives via D
       T_first_B_pkt = first UDP pkt C receives via B after unblock
       switchback_s  = T_first_B_pkt - T_last_D_pkt

All timestamps from A's wlan0 tcpdump — no clock sync needed.
Key filter: 'not broadcast' on A's wlan0 (promisc) → see L2 dst (B_MAC or D_MAC).
When batman routes via B: A sends frame with dst=B_wlan0_MAC.
When batman routes via D: A sends frame with dst=D_wlan0_MAC.
"""

import subprocess
import time
import csv
import os
import sys
from datetime import datetime

# === Node Configuration ===
DRONES = {
    "drone-157": {"mgmt": "10.101.129.157", "bat": "10.0.0.157"},  # A sender
    "drone-156": {"mgmt": "10.101.129.156", "bat": "10.0.0.156"},  # B primary relay
    "drone-150": {"mgmt": "10.101.129.150", "bat": "10.0.0.150"},  # C receiver
    "drone-155": {"mgmt": "10.101.129.155", "bat": "10.0.0.155"},  # D backup relay
}

NODE_A = "drone-157"
NODE_B = "drone-156"
NODE_C = "drone-150"
NODE_D = "drone-155"

# wlan0 MACs (for tcpdump L2 src filtering on C's wlan0)
NODE_B_WLAN_MAC = "2c:cf:67:d6:2d:b1"  # B's wlan0
NODE_D_WLAN_MAC = "2c:cf:67:d6:2e:93"  # D's wlan0

# === Test Parameters ===
OGM_VALUES = [1000, 700, 500, 200]
RUNS = 10
UDP_PROBE_PORT = 9999
UDP_PROBE_INTERVAL_MS = 50       # 50ms probe, well below min OGM (200ms)
BASELINE_WAIT = 5                # baseline before blocking B
DISRUPTION_WAIT = 8              # keep B blocked, let D path stabilize
STABILIZE_AFTER_FAILOVER = 5    # extra wait after D path confirmed, before unblocking B
SWITCHBACK_TIMEOUT = 30          # max wait for B path to return
STABILIZE_WAIT = 12             # between runs

# === Output ===
OUTPUT_DIR = os.path.dirname(os.path.abspath(__file__))
TIMESTAMP_STR = datetime.now().strftime("%Y%m%d_%H%M%S")
OUTPUT_FILE = os.path.join(OUTPUT_DIR, f"tc2_data_{TIMESTAMP_STR}.csv")
PCAP_DIR = os.path.join(OUTPUT_DIR, f"tc2_pcaps_{TIMESTAMP_STR}")

SSH_USER = "k200"

# === UDP Probe Scripts ===
UDP_SENDER_SCRIPT = r"""
import socket, time, sys
sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
dst = (sys.argv[1], int(sys.argv[2]))
interval = float(sys.argv[3]) / 1000.0
seq = 0
while True:
    ts = time.time()
    sock.sendto(f"{ts:.6f} {seq}".encode(), dst)
    seq += 1
    time.sleep(interval)
"""


def ssh(mgmt_ip, cmd, timeout=30):
    r = subprocess.run(
        ["ssh", "-o", "ConnectTimeout=5", "-o", "StrictHostKeyChecking=no",
         f"{SSH_USER}@{mgmt_ip}", cmd],
        capture_output=True, text=True, timeout=timeout,
    )
    return r.returncode, r.stdout + r.stderr


def scp_from(mgmt_ip, remote_path, local_path):
    subprocess.run(
        ["scp", "-o", "StrictHostKeyChecking=no",
         f"{SSH_USER}@{mgmt_ip}:{remote_path}", local_path],
        capture_output=True, timeout=20,
    )


def log(msg):
    ts = datetime.now().strftime("%H:%M:%S.%f")[:-3]
    print(f"[{ts}] {msg}", flush=True)


# === OGM Control ===
def set_ogm(ogm_ms):
    for info in DRONES.values():
        ssh(info["mgmt"], f"sudo batctl -m bat0 it {ogm_ms}")
    time.sleep(0.5)


def verify_ogm():
    vals = {}
    for name, info in DRONES.items():
        _, out = ssh(info["mgmt"], "sudo batctl -m bat0 it")
        for line in out.strip().split("\n"):
            if line.strip().isdigit():
                vals[name] = int(line.strip())
                break
    return vals


# === Traceroute ===
def bat_traceroute():
    _, out = ssh(DRONES[NODE_A]["mgmt"],
                 f"sudo batctl -m bat0 traceroute {DRONES[NODE_C]['bat']}",
                 timeout=15)
    return out.strip()


# === Cleanup ===
def full_cleanup():
    for node in [NODE_A, NODE_C]:
        ssh(DRONES[node]["mgmt"],
            "sudo pkill -f 'python3 /tmp/udp_' 2>/dev/null; "
            "sudo pkill -9 tcpdump 2>/dev/null; "
            "sudo ip link set wlan0 promisc off 2>/dev/null; "
            "rm -f /tmp/tc2_*.pcap /tmp/udp_recv_tc2_*.log 2>/dev/null; true")
    block_unblock_b(block=False)
    time.sleep(1)


# === Block/Unblock B ===
def block_unblock_b(block: bool):
    mgmt = DRONES[NODE_B]["mgmt"]
    if block:
        ssh(mgmt,
            "sudo batctl -m bat0 if del wlan0 2>/dev/null || true; "
            "sudo iw dev wlan0 ibss leave 2>/dev/null || true; "
            "sudo ip link set wlan0 down 2>/dev/null || true")
    else:
        ssh(mgmt,
            "sudo ip link set wlan0 up; "
            "sleep 0.5; "
            "sudo iw dev wlan0 ibss join batman-net 5745 fixed-freq 2>/dev/null || true; "
            "sleep 0.3; "
            "sudo batctl -m bat0 if add wlan0 2>/dev/null || true")


# === UDP Sender on A ===
def start_udp_sender():
    dst_ip = DRONES[NODE_C]["bat"]
    ssh(DRONES[NODE_A]["mgmt"],
        f"nohup python3 /tmp/udp_sender.py {dst_ip} {UDP_PROBE_PORT} "
        f"{UDP_PROBE_INTERVAL_MS} > /dev/null 2>&1 &")
    time.sleep(0.3)


def stop_udp_sender():
    ssh(DRONES[NODE_A]["mgmt"],
        "sudo pkill -f 'python3 /tmp/udp_sender' 2>/dev/null; true")


# === tcpdump on A's wlan0: capture batman unicast frames with L2 dst info ===
def start_tcpdump_a(run_label):
    """Capture batman unicast frames on A's wlan0 (promisc).
    L2 dst MAC tells us which nexthop A chose:
      dst = B_MAC → routing via B
      dst = D_MAC → routing via D
    """
    mgmt = DRONES[NODE_A]["mgmt"]
    pcap = f"/tmp/tc2_{run_label}_wlan0.pcap"
    # Filter: batman unicast frames (ethertype 0x4305, type byte 0x40)
    # where inner dst MAC is C's wlan0 MAC (2c:cf:67:d6:2e:a6).
    # Ethernet payload starts at offset 14; batman type byte at ether[14];
    # inner dst MAC at ether[18..23].
    C_MAC_FILTER = (
        "ether proto 0x4305 and ether[14:1]==0x40 "
        "and ether[18:4]==0x2ccf67d6 and ether[22:2]==0x2ea6"
    )
    ssh(mgmt,
        f"sudo ip link set wlan0 promisc on; "
        f"sudo pkill -9 tcpdump 2>/dev/null; rm -f {pcap}; "
        f"nohup sudo tcpdump -i wlan0 -n -e -w {pcap} --time-stamp-precision=micro "
        f"'{C_MAC_FILTER}' > /dev/null 2>&1 &")
    time.sleep(0.5)
    return pcap


def stop_tcpdump_a(remote_pcap, run_label):
    mgmt = DRONES[NODE_A]["mgmt"]
    ssh(mgmt, "sudo pkill -2 tcpdump 2>/dev/null; sleep 0.5; sudo ip link set wlan0 promisc off")
    time.sleep(1)
    os.makedirs(PCAP_DIR, exist_ok=True)
    local_pcap = os.path.join(PCAP_DIR, f"tc2_{run_label}_wlan0.pcap")
    scp_from(mgmt, remote_pcap, local_pcap)
    return local_pcap


def parse_wlan0_pcap(local_pcap):
    """Parse A's wlan0 pcap. Returns list of (timestamp, via) tuples.
    via = 'B' | 'D' | 'other'
    Looks at L2 dst MAC to determine which nexthop A sent to.
    """
    try:
        r = subprocess.run(
            ["tcpdump", "-r", local_pcap, "-tt", "-n", "-e",
             "--time-stamp-precision=micro"],
            capture_output=True, text=True, timeout=30,
        )
        entries = []
        for line in r.stdout.strip().split("\n"):
            if not line.strip():
                continue
            try:
                ts = float(line.strip().split()[0])
            except (ValueError, IndexError):
                continue
            # tcpdump -e format: "ts SRC > DST, ethertype ..."
            # We check L2 dst (after '>') for B or D MAC
            if f"> {NODE_B_WLAN_MAC}" in line:
                via = "B"
            elif f"> {NODE_D_WLAN_MAC}" in line:
                via = "D"
            else:
                via = "other"
            entries.append((ts, via))
        return entries
    except Exception:
        return []


def compute_metrics(entries, t_block, t_unblock):
    """Compute failover_s and switchback_s from A's wlan0 packet trace.

    Clock-sync-free approach: detect MAC transitions directly from pcap.
    The pcap only contains batman unicast frames from A heading to C,
    so the L2 dst (B_MAC or D_MAC) tells us which path A was using.

    Expected pattern in pcap:
      [B B B B ...] failover gap [D D D D ...] switchback [B B B B ...]

    failover_s   = T_first_stable_D - T_last_B  (B→D transition)
    switchback_s = T_first_stable_B - T_last_D  (D→B transition, after D phase)

    Stable = 5 consecutive same-MAC frames within 1s (avoids transient frames).
    """
    CONFIRM_N = 5
    CONFIRM_WINDOW_S = 1.0

    result = {
        "T_last_B_before_block": None,
        "T_first_D_after_block": None,
        "T_last_D_before_unblock": None,
        "T_first_B_after_unblock": None,
        "failover_s": None,
        "switchback_s": None,
        "baseline_via": None,
    }

    if len(entries) < CONFIRM_N:
        return result

    # --- Baseline: dominant path in first 20 frames ---
    first_20 = entries[:20]
    b0 = sum(1 for e in first_20 if e[1] == "B")
    d0 = sum(1 for e in first_20 if e[1] == "D")
    result["baseline_via"] = "B" if b0 >= d0 else "D"

    def first_stable(seq, mac, start_idx=0):
        """Find index of first stable run of `mac` starting from start_idx."""
        for i in range(start_idx, len(seq) - CONFIRM_N + 1):
            window = seq[i:i + CONFIRM_N]
            if all(e[1] == mac for e in window):
                if window[-1][0] - window[0][0] < CONFIRM_WINDOW_S:
                    return i
        return None

    def last_stable_end(seq, mac, end_idx):
        """Find last index where a stable run of `mac` ends before end_idx."""
        last = None
        for i in range(0, min(end_idx, len(seq) - CONFIRM_N + 1)):
            window = seq[i:i + CONFIRM_N]
            if all(e[1] == mac for e in window):
                if window[-1][0] - window[0][0] < CONFIRM_WINDOW_S:
                    last = i + CONFIRM_N - 1
        return last

    # --- Failover: find B→D transition ---
    # First find end of stable B phase
    b_end_idx = None
    for i in range(len(entries) - 1, -1, -1):
        if entries[i][1] == "B":
            # Check if this is part of a stable B block
            block_start = max(0, i - CONFIRM_N + 1)
            window = entries[block_start:i + 1]
            if len(window) >= CONFIRM_N and all(e[1] == "B" for e in window[-CONFIRM_N:]):
                if window[-1][0] - window[-CONFIRM_N][0] < CONFIRM_WINDOW_S:
                    b_end_idx = i
                    break
            # Otherwise keep looking
            b_end_idx = i
            break

    # Simpler: find the last B frame before the first sustained D block
    d_stable_idx = first_stable(entries, "D")
    if d_stable_idx is not None:
        result["T_first_D_after_block"] = entries[d_stable_idx][0]
        # Last B before this D block
        b_before_d = [i for i in range(d_stable_idx) if entries[i][1] == "B"]
        if b_before_d:
            result["T_last_B_before_block"] = entries[b_before_d[-1]][0]
            result["failover_s"] = (result["T_first_D_after_block"]
                                    - result["T_last_B_before_block"])

    # --- Switchback: find D→B transition after D phase ---
    if d_stable_idx is not None:
        # Find first stable B block AFTER the D phase
        b_stable_idx = first_stable(entries, "B", start_idx=d_stable_idx + CONFIRM_N)
        if b_stable_idx is not None:
            result["T_first_B_after_unblock"] = entries[b_stable_idx][0]
            # Last D before this B block
            d_before_b = [i for i in range(b_stable_idx) if entries[i][1] == "D"]
            if d_before_b:
                result["T_last_D_before_unblock"] = entries[d_before_b[-1]][0]
                result["switchback_s"] = (result["T_first_B_after_unblock"]
                                          - result["T_last_D_before_unblock"])

    return result


def get_current_nexthop_for_c():
    """Quick check: what nexthop does A use for C right now?
    originator table line format:
      * <originator_mac>  <last_seen>s  (<TQ>) <nexthop_mac>  [<iface>]
    """
    _, out = ssh(DRONES[NODE_A]["mgmt"], "sudo batctl -m bat0 o 2>/dev/null")
    for line in out.strip().split("\n"):
        # Must be the best-route line (starts with *) and contain C's MAC
        stripped = line.strip()
        if not stripped.startswith("*"):
            continue
        if "2e:a6" not in stripped:
            continue
        # Remove leading '* '
        parts = stripped.lstrip("* ").split()
        # parts: originator, last_seen, (TQ), nexthop, [iface]
        # Find nexthop: it's the token after the (TQ) token
        for i, p in enumerate(parts):
            if p.startswith("(") and p.endswith(")"):
                if i + 1 < len(parts):
                    nexthop = parts[i + 1]
                    if NODE_B_WLAN_MAC in nexthop:
                        return "B"
                    elif NODE_D_WLAN_MAC in nexthop:
                        return "D"
                    return nexthop
    return "unknown"


# === Single Test Run ===
def run_single_test(ogm_ms, run_num):
    run_label = f"{ogm_ms}_{run_num}"

    result = {
        "ogm_ms": ogm_ms,
        "run": run_num,
        "timestamp": datetime.now().isoformat(),
        "ogm_verified": "",
        "bat_tr_before": "",
        "baseline_via": "",
        "probe_interval_ms": UDP_PROBE_INTERVAL_MS,
        "T_block": "",
        "T_unblock": "",
        "T_last_B_before_block": "",
        "T_first_D_after_block": "",
        "T_last_D_before_unblock": "",
        "T_first_B_after_unblock": "",
        "failover_s": "",
        "switchback_s": "",
        "pcap_file": "",
    }

    full_cleanup()

    # Verify OGM
    result["ogm_verified"] = str(verify_ogm())

    # Check nexthop before test
    nh = get_current_nexthop_for_c()
    log(f"  nexthop A→C: {nh}")
    if nh != "B":
        log("  WARNING: A→C not via B before test! Check topology.")

    # Traceroute
    tr = bat_traceroute()
    result["bat_tr_before"] = tr.replace("\n", " | ")
    log(f"  traceroute: {result['bat_tr_before']}")

    # Start tcpdump on A's wlan0 (promisc, captures batman unicast dst MAC)
    remote_pcap = start_tcpdump_a(run_label)
    time.sleep(0.3)

    # Start UDP sender on A
    start_udp_sender()

    log(f"  baseline ({BASELINE_WAIT}s), path should be via B...")
    time.sleep(BASELINE_WAIT)

    # === BLOCK B ===
    t_block = time.time()
    log("  BLOCK B (drone-156)...")
    block_unblock_b(block=True)
    result["T_block"] = f"{t_block:.6f}"

    # Wait for D-path failover + stabilize
    log(f"  disruption wait ({DISRUPTION_WAIT}s)...")
    time.sleep(DISRUPTION_WAIT)

    # Check if D path is active
    log(f"  stabilizing on D path ({STABILIZE_AFTER_FAILOVER}s)...")
    time.sleep(STABILIZE_AFTER_FAILOVER)

    # === UNBLOCK B ===
    t_unblock = time.time()
    log("  UNBLOCK B (drone-156)...")
    block_unblock_b(block=False)
    result["T_unblock"] = f"{t_unblock:.6f}"

    # Wait for switch-back (B should win again due to higher TQ)
    log(f"  waiting for switch-back (max {SWITCHBACK_TIMEOUT}s)...")
    switched_back = False
    for i in range(SWITCHBACK_TIMEOUT):
        time.sleep(1)
        nh = get_current_nexthop_for_c()
        if nh == "B":
            log(f"  nexthop back to B after {i+1}s")
            switched_back = True
            break

    if not switched_back:
        log("  WARNING: nexthop did not switch back to B within timeout")

    # Extra wait for post-switchback traffic
    time.sleep(3)

    # Stop sender + tcpdump
    stop_udp_sender()
    local_pcap = stop_tcpdump_a(remote_pcap, run_label)
    result["pcap_file"] = local_pcap

    # Parse pcap
    entries = parse_wlan0_pcap(local_pcap)
    log(f"  pcap: {len(entries)} UDP pkts "
        f"(B={sum(1 for e in entries if e[1]=='B')}, "
        f"D={sum(1 for e in entries if e[1]=='D')})")

    metrics = compute_metrics(entries, t_block, t_unblock)
    result["baseline_via"] = metrics["baseline_via"] or ""

    for k in ("T_last_B_before_block", "T_first_D_after_block",
              "T_last_D_before_unblock", "T_first_B_after_unblock"):
        result[k] = f"{metrics[k]:.6f}" if metrics[k] else "N/A"

    result["failover_s"] = f"{metrics['failover_s']:.3f}" if metrics["failover_s"] is not None else "TIMEOUT"
    result["switchback_s"] = f"{metrics['switchback_s']:.3f}" if metrics["switchback_s"] is not None else "TIMEOUT"

    full_cleanup()
    return result


# === Main ===
def main():
    os.makedirs(PCAP_DIR, exist_ok=True)

    print("=" * 70)
    print("TC-2 Backup Node Rejoin Test")
    print(f"Topology:  A({NODE_A}) <-> B({NODE_B}) <-> C({NODE_C}) <-> D({NODE_D}) <-> A")
    print(f"Primary:   A→B→C (B has higher TQ)")
    print(f"Backup:    A→D→C (D has 40% netem, lower TQ)")
    print(f"Probe:     UDP {UDP_PROBE_INTERVAL_MS}ms (port {UDP_PROBE_PORT})")
    print(f"OGM:       {OGM_VALUES} ms")
    print(f"Runs:      {RUNS} per OGM")
    print(f"B MAC:     {NODE_B_WLAN_MAC}  D MAC: {NODE_D_WLAN_MAC}")
    print(f"Metric:    failover_s   = T_first_D_dst - T_last_B_dst  (A's wlan0 clock)")
    print(f"           switchback_s = T_first_B_dst - T_last_D_dst  (after B rejoins)")
    print(f"Observe:   promisc tcpdump on A wlan0, L2 dst = B_MAC or D_MAC")
    print(f"Output:    {OUTPUT_FILE}")
    print("=" * 70)

    # Deploy UDP sender script to A
    log("Deploying UDP sender script to A...")
    ssh(DRONES[NODE_A]["mgmt"],
        f"cat > /tmp/udp_sender.py << 'PYEOF'\n{UDP_SENDER_SCRIPT}\nPYEOF")

    # Verify A→C connectivity
    log("Verifying A→C connectivity...")
    rc, _ = ssh(DRONES[NODE_A]["mgmt"],
                f"ping -c2 -W3 {DRONES[NODE_C]['bat']}")
    if rc != 0:
        log("ERROR: A→C not reachable! Check TC rules and mesh.")
        sys.exit(1)
    log("A→C OK")

    nh = get_current_nexthop_for_c()
    log(f"Initial nexthop A→C: {nh} (should be B)")
    tr = bat_traceroute()
    log(f"Traceroute A→C:\n{tr}")

    fieldnames = [
        "ogm_ms", "run", "timestamp", "ogm_verified", "bat_tr_before",
        "baseline_via", "probe_interval_ms",
        "T_block", "T_unblock",
        "T_last_B_before_block", "T_first_D_after_block",
        "T_last_D_before_unblock", "T_first_B_after_unblock",
        "failover_s", "switchback_s", "pcap_file",
    ]

    all_results = []

    for ogm_ms in OGM_VALUES:
        print(f"\n{'=' * 70}")
        print(f"OGM = {ogm_ms} ms")
        print(f"{'=' * 70}")

        set_ogm(ogm_ms)
        time.sleep(2)
        log(f"OGM verified: {verify_ogm()}")

        for run in range(1, RUNS + 1):
            log(f"--- OGM={ogm_ms}ms  Run {run}/{RUNS} ---")
            try:
                result = run_single_test(ogm_ms, run)
            except Exception as e:
                log(f"  ERROR: {e}")
                result = {k: "" for k in fieldnames}
                result.update({"ogm_ms": ogm_ms, "run": run,
                               "failover_s": f"ERROR: {e}",
                               "switchback_s": "ERROR"})

            all_results.append(result)
            log(f"  ▶ failover={result['failover_s']}s  "
                f"switchback={result['switchback_s']}s  "
                f"baseline_via={result['baseline_via']}")

            with open(OUTPUT_FILE, "w", newline="") as f:
                writer = csv.DictWriter(f, fieldnames=fieldnames)
                writer.writeheader()
                writer.writerows(all_results)

            log(f"  stabilizing ({STABILIZE_WAIT}s)...")
            time.sleep(STABILIZE_WAIT)

    # Reset OGM
    log("Resetting OGM to 1000ms...")
    set_ogm(1000)

    # Summary
    print(f"\n{'=' * 70}")
    print("SUMMARY")
    print(f"{'=' * 70}")
    print(f"Metric: failover_s   = T_first_D_pkt - T_last_B_pkt")
    print(f"        switchback_s = T_first_B_pkt - T_last_D_pkt")
    print()
    hdr = f"{'OGM(ms)':<10} {'Avg Failover(s)':<18} {'Avg Switchback(s)':<20} {'n'}"
    print(hdr)
    print("-" * len(hdr))

    for ogm_ms in OGM_VALUES:
        valid = [r for r in all_results
                 if r["ogm_ms"] == ogm_ms
                 and str(r["failover_s"]) not in ("TIMEOUT", "ERROR", "")]
        if valid:
            fo = [float(r["failover_s"]) for r in valid]
            sb_valid = [float(r["switchback_s"]) for r in valid
                        if str(r["switchback_s"]) not in ("TIMEOUT", "ERROR", "")]
            avg_sb = sum(sb_valid) / len(sb_valid) if sb_valid else float("nan")
            print(f"{ogm_ms:<10} {sum(fo)/len(fo):<18.3f} {avg_sb:<20.3f} {len(fo)}")
        else:
            print(f"{ogm_ms:<10} {'N/A':<18} {'N/A':<20} 0")

    print(f"\nResults: {OUTPUT_FILE}")
    print(f"Pcaps:   {PCAP_DIR}/")
    log("Done!")


if __name__ == "__main__":
    main()
