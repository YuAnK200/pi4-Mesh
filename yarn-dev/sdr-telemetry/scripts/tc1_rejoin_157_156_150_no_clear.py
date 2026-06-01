#!/usr/bin/env python3
"""TC-1 Relay Node Rejoin Test - 157→156→150 single path topology (NO clear_originator_tables variant).

Topology (TC rules already applied):
  drone-157 (A) ──→ drone-156 (B, relay) ──→ drone-150 (C)

Disruption method:
  TC block/unblock on B's wlan0 (netem loss 100% + ingress drop)
  → blocks all OGMs, simulates mesh disruption without restarting interfaces

Measurement (all timestamps from C's clock — no sync needed):
  - tcpdump on C's wlan0: captures B's OGM packets (ether src B_MAC, proto 0x4305)
  - UDP probe receiver on C: logs received data packets from A
  - T_first_ogm_from_B: C receives B's first OGM after unblock
  - T_first_recv:        C receives first data packet after gap
  - convergence_s = T_first_recv - T_first_ogm_from_B  ← routing convergence time

  C's timeline:
  ─── baseline ─── | T_last_recv | ── gap (TC block) ── | T_first_ogm | ... | T_first_recv | ── recovered ──
                                                     C sees B's OGM       C gets data
                                                     |<─ convergence_s ──>|

Probe interval (50ms) << smallest OGM (200ms), so we can distinguish OGM effects.
"""

import subprocess
import time
import csv
import os
import sys
from datetime import datetime

# === Node Configuration ===
DRONES = {
    "drone-157": {"mgmt": "10.101.129.157", "bat": "10.0.0.157"},  # A (sender)
    "drone-156": {"mgmt": "10.101.129.156", "bat": "10.0.0.156"},  # B (relay)
    "drone-150": {"mgmt": "10.101.129.150", "bat": "10.0.0.150"},  # C (receiver)
}

NODE_A = "drone-157"
NODE_B = "drone-156"  # relay — TC block/unblock on wlan0
NODE_C = "drone-150"

# B's wlan0 MAC — used to filter B's OGM on C's tcpdump
NODE_B_WLAN_MAC = "2c:cf:67:d6:2d:b1"

# === Test Parameters ===
OGM_VALUES = [1000, 700, 500, 200]
RUNS = 10
UDP_PROBE_PORT = 9999
UDP_PROBE_INTERVAL_MS = 50  # 50ms → 20 pkts/sec, well below min OGM (200ms)
BASELINE_WAIT = 3  # seconds of baseline before block
DISRUPTION_WAIT = 5  # seconds to keep TC block active
RECOVERY_TIMEOUT = 10  # max seconds to wait for recovery
POST_RECOVERY_WAIT = 3  # extra seconds after recovery for data
STABILIZE_WAIT = 10  # seconds between runs for mesh to stabilize

# === Output ===
OUTPUT_DIR = os.path.dirname(os.path.abspath(__file__))
TIMESTAMP_STR = datetime.now().strftime("%Y%m%d_%H%M%S")
OUTPUT_FILE = os.path.join(OUTPUT_DIR, f"tc1_data_157_156_150_no_clear_{TIMESTAMP_STR}.csv")
PCAP_DIR = os.path.join(OUTPUT_DIR, f"pcaps_no_clear_{TIMESTAMP_STR}")

SSH_USER = "k200"

# === UDP Probe Scripts (deployed to nodes via SSH) ===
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

UDP_RECEIVER_SCRIPT = r"""
import socket, time, sys
sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
sock.bind(('0.0.0.0', int(sys.argv[1])))
logfile = sys.argv[2]
fd = open(logfile, 'w')
while True:
    data, addr = sock.recvfrom(256)
    recv_ts = time.time()
    fd.write(f"{recv_ts:.6f} {data.decode()}\n")
    fd.flush()
"""


def ssh(mgmt_ip, cmd, timeout=30):
    r = subprocess.run(
        [
            "ssh",
            "-o",
            "ConnectTimeout=5",
            "-o",
            "StrictHostKeyChecking=no",
            f"{SSH_USER}@{mgmt_ip}",
            cmd,
        ],
        capture_output=True,
        text=True,
        timeout=timeout,
    )
    return r.returncode, r.stdout + r.stderr


def scp_from(mgmt_ip, remote_path, local_path):
    subprocess.run(
        [
            "scp",
            "-o",
            "StrictHostKeyChecking=no",
            f"{SSH_USER}@{mgmt_ip}:{remote_path}",
            local_path,
        ],
        capture_output=True,
        timeout=15,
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
            line = line.strip()
            if line.isdigit():
                vals[name] = int(line)
                break
    return vals


# === Cleanup ===
def full_cleanup():
    for info in DRONES.values():
        ssh(
            info["mgmt"],
            "sudo pkill -f 'python3 /tmp/udp_' 2>/dev/null; "
            "sudo pkill -f 'python3 -c' 2>/dev/null; "
            "sudo pkill -9 tcpdump 2>/dev/null; "
            "rm -f /tmp/udp_recv_*.log /tmp/tc1_*.pcap 2>/dev/null; true",
        )
    # Ensure B's wlan0 TC is clean (remove any leftover block)
    tc_unblock()
    time.sleep(1)


# === Traceroute ===
def bat_traceroute():
    _, out = ssh(
        DRONES[NODE_A]["mgmt"],
        f"sudo batctl -m bat0 traceroute {DRONES[NODE_C]['bat']}",
        timeout=15,
    )
    return out.strip()


# === tcpdump on C (captures B's OGM + data traffic) ===
def start_tcpdump_on_c(ogm_ms, run_num):
    """Start tcpdump on node C:
    - wlan0: B's OGM only (ether src B_MAC and batman ethertype)
    - bat0:  UDP probe traffic (for verification)
    """
    mgmt = DRONES[NODE_C]["mgmt"]
    pcap_ogm = f"/tmp/tc1_{ogm_ms}_{run_num}_ogm_from_b.pcap"
    pcap_data = f"/tmp/tc1_{ogm_ms}_{run_num}_data.pcap"

    # Kill old tcpdump + remove stale pcaps before starting fresh
    ssh(
        mgmt,
        "sudo pkill -9 tcpdump 2>/dev/null; "
        f"sudo rm -f {pcap_ogm} {pcap_data} 2>/dev/null; true",
    )
    time.sleep(0.5)

    # Capture B's OGM on C's wlan0
    ssh(
        mgmt,
        f"nohup sudo tcpdump -i wlan0 -n -w {pcap_ogm} --time-stamp-precision=micro "
        f"'ether src {NODE_B_WLAN_MAC} and ether proto 0x4305' "
        f"> /dev/null 2>&1 &",
    )

    # Capture UDP data on C's bat0
    ssh(
        mgmt,
        f"nohup sudo tcpdump -i bat0 -n -w {pcap_data} --time-stamp-precision=micro "
        f"'udp port {UDP_PROBE_PORT}' "
        f"> /dev/null 2>&1 &",
    )

    return pcap_ogm, pcap_data


def stop_tcpdump_on_c(pcap_files):
    """Stop tcpdump on C and copy pcaps locally."""
    mgmt = DRONES[NODE_C]["mgmt"]
    ssh(
        mgmt,
        "sudo pkill -2 tcpdump 2>/dev/null; sleep 0.5; "
        "sudo pkill -2 tcpdump 2>/dev/null",
    )
    time.sleep(1)
    os.makedirs(PCAP_DIR, exist_ok=True)
    local_files = []
    for pcap_file in pcap_files:
        local_file = os.path.join(PCAP_DIR, os.path.basename(pcap_file))
        scp_from(DRONES[NODE_C]["mgmt"], pcap_file, local_file)
        local_files.append(local_file)
    return local_files


def parse_ogm_pcap(local_pcap, ogm_ms):
    """Parse OGM pcap to find B's first rejoin OGM.

    Finds the largest gap in B's OGM timestamps — that gap is B's
    disruption period. The first OGM after the gap is the rejoin OGM.
    Per-run pcap files ensure no cross-run contamination.
    """
    try:
        r = subprocess.run(
            ["tcpdump", "-r", local_pcap, "-tt", "-n", "--time-stamp-precision=micro"],
            capture_output=True,
            text=True,
            timeout=10,
        )
        if r.returncode != 0:
            return None

        timestamps = []
        for line in r.stdout.strip().split("\n"):
            if not line.strip():
                continue
            try:
                ts = float(line.strip().split()[0])
                timestamps.append(ts)
            except (ValueError, IndexError):
                continue

        if len(timestamps) < 2:
            return timestamps[0] if timestamps else None

        # Find largest gap — separates baseline OGMs from rejoin OGMs
        max_gap = 0.0
        gap_idx = 0
        for i in range(1, len(timestamps)):
            gap = timestamps[i] - timestamps[i - 1]
            if gap > max_gap:
                max_gap = gap
                gap_idx = i

        # Gap must be noticeably larger than the OGM interval
        min_gap_s = ogm_ms / 1000.0 * 2
        if max_gap < min_gap_s:
            return None

        return timestamps[gap_idx]
    except Exception:
        pass
    return None


# === UDP Probe Control ===
def deploy_udp_scripts():
    for node, script, fname in [
        (NODE_A, UDP_SENDER_SCRIPT, "/tmp/udp_sender.py"),
        (NODE_C, UDP_RECEIVER_SCRIPT, "/tmp/udp_receiver.py"),
    ]:
        ssh(DRONES[node]["mgmt"], f"cat > {fname} << 'PYEOF'\n{script}\nPYEOF")


def start_udp_receiver(run_label):
    recv_log = f"/tmp/udp_recv_{run_label}.log"
    ssh(
        DRONES[NODE_C]["mgmt"],
        f"nohup python3 /tmp/udp_receiver.py {UDP_PROBE_PORT} {recv_log} "
        f"> /dev/null 2>&1 &",
    )
    time.sleep(0.5)
    return recv_log


def start_udp_sender():
    dst_ip = DRONES[NODE_C]["bat"]
    ssh(
        DRONES[NODE_A]["mgmt"],
        f"nohup python3 /tmp/udp_sender.py {dst_ip} {UDP_PROBE_PORT} "
        f"{UDP_PROBE_INTERVAL_MS} > /dev/null 2>&1 &",
    )
    time.sleep(0.5)


def stop_udp_probes():
    ssh(
        DRONES[NODE_A]["mgmt"],
        "sudo pkill -f 'python3 /tmp/udp_sender' 2>/dev/null; true",
    )
    ssh(
        DRONES[NODE_C]["mgmt"],
        "sudo pkill -f 'python3 /tmp/udp_receiver' 2>/dev/null; true",
    )
    time.sleep(0.5)


def parse_recv_log(local_log_path):
    """Parse UDP receiver log to find disruption gap.

    Log format: <recv_ts> <send_ts> <seq>
    """
    entries = []
    try:
        with open(local_log_path) as f:
            for line in f:
                parts = line.strip().split()
                if len(parts) >= 3:
                    recv_ts = float(parts[0])
                    send_ts = float(parts[1])
                    seq = int(parts[2])
                    entries.append((recv_ts, send_ts, seq))
    except (FileNotFoundError, ValueError):
        return None

    if len(entries) < 10:
        return None

    # Find the largest gap in receive timestamps
    max_gap = 0.0
    gap_start_idx = 0
    for i in range(1, len(entries)):
        gap = entries[i][0] - entries[i - 1][0]
        if gap > max_gap:
            max_gap = gap
            gap_start_idx = i - 1

    if max_gap < 1.0:
        return None

    t_last_recv = entries[gap_start_idx][0]
    t_first_recv = entries[gap_start_idx + 1][0]

    seq_before = entries[gap_start_idx][2]
    seq_after = entries[gap_start_idx + 1][2]
    lost_pkts = seq_after - seq_before - 1

    total_pkts = entries[-1][2] - entries[0][2] + 1
    received_pkts = len(entries)

    return {
        "t_last_recv": t_last_recv,
        "t_first_recv": t_first_recv,
        "gap_s": max_gap,
        "lost_pkts": lost_pkts,
        "total_pkts": total_pkts,
        "received_pkts": received_pkts,
    }


# === TC Block/Unblock on B's wlan0 ===
def tc_block():
    """Simulate B leaving mesh: remove wlan0 from batman, leave IBSS, bring down.

    - B stops sending OGMs (wlan0 down → no egress)
    - B stops receiving anything (wlan0 down → no ingress)
    - bat0 stays up with its IP assigned
    - SSH to B stays alive (management network 10.101.129.x, not wlan0)
    - Topology TC rules on B's wlan0 are untouched
    """
    mgmt = DRONES[NODE_B]["mgmt"]
    ssh(
        mgmt,
        "sudo batctl -m bat0 if del wlan0 2>/dev/null || true; "
        "sudo iw dev wlan0 ibss leave 2>/dev/null || true; "
        "sudo ip link set wlan0 down 2>/dev/null || true",
    )


def tc_unblock():
    """Simulate B rejoining: bring wlan0 back up, rejoin IBSS, re-add to batman."""
    mgmt = DRONES[NODE_B]["mgmt"]
    ssh(
        mgmt,
        "sudo ip link set wlan0 up; "
        "sleep 0.5; "
        "sudo iw dev wlan0 ibss join batman-net 5745 fixed-freq 2>/dev/null || true; "
        "sleep 0.3; "
        "sudo batctl -m bat0 if add wlan0 2>/dev/null || true",
    )


# === Clear originator tables on A and C ===
def clear_originator_tables():
    """Force A and C to forget all batman routes by removing and re-adding wlan0.

    bat0 IP is preserved — only the originator/neighbor tables are cleared.
    Both nodes are processed in parallel via background SSH.
    """
    cmd = (
        "sudo batctl -m bat0 if del wlan0 2>/dev/null || true; "
        "sleep 0.3; "
        "sudo batctl -m bat0 if add wlan0 2>/dev/null || true"
    )
    procs = []
    for node in [NODE_A, NODE_C]:
        mgmt = DRONES[node]["mgmt"]
        p = subprocess.Popen(
            ["ssh", "-o", "ConnectTimeout=5", "-o", "StrictHostKeyChecking=no",
             f"{SSH_USER}@{mgmt}", cmd],
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        )
        procs.append(p)
    for p in procs:
        p.wait(timeout=10)


# === Single Test Run ===
def run_single_test(ogm_ms, run_num):
    run_label = f"{ogm_ms}_{run_num}"

    result = {
        "ogm_ms": ogm_ms,
        "run": run_num,
        "timestamp": datetime.now().isoformat(),
        "ogm_verified": "",
        "bat_tr_before": "",
        "probe_interval_ms": UDP_PROBE_INTERVAL_MS,
        "T_last_recv": "",
        "T1_block": "",
        "T2_unblock": "",
        "T_first_ogm_from_B": "",
        "T_first_recv": "",
        "downtime_s": "",
        "convergence_s": "",
        "total_rejoin_s": "",
        "lost_pkts": "",
        "total_pkts": "",
        "received_pkts": "",
        "pcap_files": "",
    }

    full_cleanup()

    # Verify OGM
    result["ogm_verified"] = str(verify_ogm())

    # Traceroute before test
    tr = bat_traceroute()
    result["bat_tr_before"] = tr.replace("\n", " | ")
    log(f"  traceroute: {result['bat_tr_before']}")

    # Start tcpdump on C (OGM from B + data traffic)
    pcap_ogm, pcap_data = start_tcpdump_on_c(ogm_ms, run_num)
    time.sleep(0.5)

    # Start UDP probe: receiver on C, sender on A
    recv_log = start_udp_receiver(run_label)
    start_udp_sender()

    log(f"  UDP probe baseline ({BASELINE_WAIT}s)...")
    time.sleep(BASELINE_WAIT)

    # === BLOCK: TC block wlan0 on relay node B ===
    t1 = time.time()
    log("  BLOCK wlan0 on B (drone-156)...")
    tc_block()
    result["T1_block"] = f"{t1:.6f}"

    # Wait for disruption
    log(f"  disruption wait ({DISRUPTION_WAIT}s)...")
    time.sleep(DISRUPTION_WAIT)

    # NO clear_originator_tables here — A/C keep stale batman routes

    # === UNBLOCK: restore wlan0 on relay node B ===
    t2 = time.time()
    log("  UNBLOCK wlan0 on B (drone-156)...")
    tc_unblock()
    result["T2_unblock"] = f"{t2:.6f}"

    # Wait for recovery
    log("  waiting for recovery...")
    recovered = False
    for _ in range(RECOVERY_TIMEOUT):
        time.sleep(1)
        rc, out = ssh(DRONES[NODE_C]["mgmt"], f"tail -1 {recv_log} 2>/dev/null")
        if out.strip():
            parts = out.strip().split()
            if len(parts) >= 1:
                try:
                    latest_ts = float(parts[0])
                    if latest_ts > t2:
                        recovered = True
                        break
                except ValueError:
                    pass

    # Extra wait for post-recovery data
    time.sleep(POST_RECOVERY_WAIT)

    # Stop probes
    stop_udp_probes()
    time.sleep(0.5)

    # Fetch recv log from C
    local_recv_log = os.path.join(PCAP_DIR, f"udp_recv_{run_label}.log")
    os.makedirs(PCAP_DIR, exist_ok=True)
    scp_from(DRONES[NODE_C]["mgmt"], recv_log, local_recv_log)

    # Stop tcpdump on C + fetch pcaps
    local_pcaps = stop_tcpdump_on_c([pcap_ogm, pcap_data])
    result["pcap_files"] = ";".join(local_pcaps)

    # Parse recv log (UDP data)
    parsed = parse_recv_log(local_recv_log)

    if parsed:
        t_last_recv = parsed["t_last_recv"]
        t_first_recv = parsed["t_first_recv"]

        result["T_last_recv"] = f"{t_last_recv:.6f}"
        result["T_first_recv"] = f"{t_first_recv:.6f}"
        result["downtime_s"] = f"{parsed['gap_s']:.3f}"
        result["lost_pkts"] = parsed["lost_pkts"]
        result["total_pkts"] = parsed["total_pkts"]
        result["received_pkts"] = parsed["received_pkts"]

        # Parse OGM pcap: first B OGM after disruption (largest-gap detection)
        t_first_ogm = parse_ogm_pcap(local_pcaps[0], ogm_ms)
        if t_first_ogm:
            result["T_first_ogm_from_B"] = f"{t_first_ogm:.6f}"
            # convergence = C sees B's OGM → C receives data through B
            result["convergence_s"] = f"{t_first_recv - t_first_ogm:.3f}"
        else:
            result["convergence_s"] = "NO_OGM"

        # total_rejoin_s: from unblock to data recovery
        result["total_rejoin_s"] = f"{t_first_recv - t2:.3f}"
    else:
        status = "TIMEOUT" if not recovered else "PARSE_ERROR"
        result["downtime_s"] = status
        result["convergence_s"] = status
        result["total_rejoin_s"] = status

    full_cleanup()
    return result


# === Main ===
def main():
    os.makedirs(PCAP_DIR, exist_ok=True)

    print("=" * 70)
    print("TC-1 Single Path Relay Node Rejoin Test  [NO clear_originator_tables]")
    print(f"Topology:  {NODE_A} (A) → {NODE_B} (B, relay) → {NODE_C} (C)")
    print(f"Probe:     UDP {UDP_PROBE_INTERVAL_MS}ms interval (port {UDP_PROBE_PORT})")
    print(f"OGM:       {OGM_VALUES} ms")
    print(f"Runs:      {RUNS} per OGM")
    print(f"B MAC:     {NODE_B_WLAN_MAC}")
    print(f"Metric:    convergence = T_first_recv - T_first_ogm_from_B (C's clock)")
    print(f"Output:    {OUTPUT_FILE}")
    print(f"Pcaps:     {PCAP_DIR}/")
    print("=" * 70)

    # Deploy scripts
    log("Deploying UDP probe scripts to A and C...")
    deploy_udp_scripts()

    # Verify initial connectivity
    log("Verifying A→C connectivity...")
    rc, _ = ssh(DRONES[NODE_A]["mgmt"], f"ping -c2 -W3 {DRONES[NODE_C]['bat']}")
    if rc != 0:
        log("ERROR: A→C not reachable! Check TC rules and mesh setup.")
        sys.exit(1)
    log("A→C connectivity OK")

    tr = bat_traceroute()
    log(f"Traceroute A→C:\n{tr}")

    fieldnames = [
        "ogm_ms",
        "run",
        "timestamp",
        "ogm_verified",
        "bat_tr_before",
        "probe_interval_ms",
        "T_last_recv",
        "T1_block",
        "T2_unblock",
        "T_first_ogm_from_B",
        "T_first_recv",
        "downtime_s",
        "convergence_s",
        "total_rejoin_s",
        "lost_pkts",
        "total_pkts",
        "received_pkts",
        "pcap_files",
    ]

    all_results = []

    for ogm_ms in OGM_VALUES:
        print(f"\n{'=' * 70}")
        print(f"OGM = {ogm_ms} ms")
        print(f"{'=' * 70}")

        set_ogm(ogm_ms)
        time.sleep(2)
        verified = verify_ogm()
        log(f"OGM verified: {verified}")

        for run in range(1, RUNS + 1):
            log(f"--- OGM={ogm_ms}ms  Run {run}/{RUNS} ---")

            try:
                result = run_single_test(ogm_ms, run)
            except Exception as e:
                log(f"  ERROR: {e}")
                result = {k: "" for k in fieldnames}
                result["ogm_ms"] = ogm_ms
                result["run"] = run
                result["convergence_s"] = f"ERROR: {e}"
                result["total_rejoin_s"] = "ERROR"
                result["downtime_s"] = "ERROR"

            all_results.append(result)

            conv = result["convergence_s"]
            down = result["downtime_s"]
            total = result["total_rejoin_s"]
            lost = result.get("lost_pkts", "?")
            log(
                f"  ▶ convergence={conv}s  downtime={down}s  total={total}s  lost={lost}"
            )

            # Incremental CSV save
            with open(OUTPUT_FILE, "w", newline="") as f:
                writer = csv.DictWriter(f, fieldnames=fieldnames)
                writer.writeheader()
                writer.writerows(all_results)

            # Stabilize
            log(f"  stabilizing ({STABILIZE_WAIT}s)...")
            time.sleep(STABILIZE_WAIT)

    # Reset OGM
    log("Resetting OGM to 1000ms...")
    set_ogm(1000)

    # === Summary ===
    print(f"\n{'=' * 70}")
    print("SUMMARY")
    print(f"{'=' * 70}")
    print(f"Probe interval: {UDP_PROBE_INTERVAL_MS}ms")
    print(f"Metric: convergence = T_first_recv - T_first_ogm_from_B")
    print(f"Variant: NO batctl if del/add on A and C (stale originator tables)")
    print()
    hdr = (
        f"{'OGM(ms)':<10} {'Avg Conv(s)':<14} {'Avg Down(s)':<14} "
        f"{'Avg Total(s)':<15} {'Avg Lost':<12} {'n':<5}"
    )
    print(hdr)
    print("-" * len(hdr))

    for ogm_ms in OGM_VALUES:
        valid = [
            r
            for r in all_results
            if r["ogm_ms"] == ogm_ms
            and str(r["convergence_s"])
            not in ("TIMEOUT", "ERROR", "PARSE_ERROR", "NO_OGM", "")
        ]
        if valid:
            convs = [float(r["convergence_s"]) for r in valid]
            downs = [
                float(r["downtime_s"])
                for r in valid
                if str(r["downtime_s"]) not in ("TIMEOUT", "ERROR", "")
            ]
            totals = [
                float(r["total_rejoin_s"])
                for r in valid
                if str(r["total_rejoin_s"]) not in ("TIMEOUT", "ERROR", "")
            ]
            losts = [
                int(r["lost_pkts"]) for r in valid if str(r["lost_pkts"]).isdigit()
            ]
            n = len(valid)
            avg_down = sum(downs) / len(downs) if downs else 0
            avg_total = sum(totals) / len(totals) if totals else 0
            avg_lost = sum(losts) / len(losts) if losts else 0
            print(
                f"{ogm_ms:<10} "
                f"{sum(convs) / n:<14.3f} "
                f"{avg_down:<14.3f} "
                f"{avg_total:<15.3f} "
                f"{avg_lost:<12.1f} "
                f"{n:<5}"
            )
        else:
            print(f"{ogm_ms:<10} {'N/A':<14} {'N/A':<14} {'N/A':<15} {'N/A':<12} 0")

    print(f"\nResults: {OUTPUT_FILE}")
    print(f"Pcaps:   {PCAP_DIR}/")
    log("Done!")


if __name__ == "__main__":
    main()
