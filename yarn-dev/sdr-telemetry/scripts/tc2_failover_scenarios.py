#!/usr/bin/env python3
"""TC-2 Failover Scenario Test - 3 scenarios on diamond topology.

Topology (diamond):
  A (drone-157) ──→ B (drone-156, primary relay) ──→ C (drone-150)
                └──→ D (drone-155, backup relay)  ──→

Scenarios:
  OGM_BLOCK:   batctl if del wlan0 on B → B exits BATMAN, OGM timeout → failover (~30s)
  HARD_BLOCK:  ip link set wlan0 down on B → link-layer fail, fast failover
  REJOIN:      HARD_BLOCK + clear originator tables on A/C → cold rejoin (TC1-style)

Measurement (C's perspective — eliminates sender-side probe-interval artifact):
  - tcpdump on C's wlan0: BATMAN unicast frames to C, ether src = B_MAC or D_MAC
    → path-level failover_s  = T_first_stable_D_at_C − T_last_B_at_C
    → path-level switchback_s = T_first_stable_B_at_C − T_last_D_at_C
  - UDP receiver on C: logs recv timestamps + seq
    → downtime_s = largest gap in C's receive log (true data-plane outage)

Why NOT measure from A:
  For HARD_BLOCK, BATMAN reacts to link-layer events within milliseconds.
  A sends every 50ms, so T_first_D − T_last_B ≈ 50ms always — just probe-interval
  artifact, not the actual outage duration.

Usage:
  ./tc2_failover_scenarios.py --quick              # 1 run, OGM=1000, all 3 scenes
  ./tc2_failover_scenarios.py                      # 10 runs × 4 OGMs × 3 scenes
  ./tc2_failover_scenarios.py --scene hard_block   # single scene
  ./tc2_failover_scenarios.py --ogm 500 200        # specific OGM values
"""

import subprocess
import time
import csv
import os
import sys
import argparse
from datetime import datetime
from enum import Enum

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

# wlan0 MACs
NODE_B_WLAN_MAC = "2c:cf:67:d6:2d:b1"
NODE_C_WLAN_MAC = "2c:cf:67:d6:2e:a6"  # used as tcpdump dst filter on C's wlan0
NODE_D_WLAN_MAC = "2c:cf:67:d6:2e:93"


# === Scenarios ===
class Scenario(Enum):
    OGM_BLOCK  = "ogm_block"   # batctl if del → BATMAN timeout failover
    HARD_BLOCK = "hard_block"  # wlan0 down → link-layer fast failover
    REJOIN     = "rejoin"      # HARD_BLOCK + originator table flush (TC1-style)


SCENARIO_LABELS = {
    Scenario.OGM_BLOCK:  "Scene1 OGM_BLOCK  (batadv_if del → BATMAN OGM timeout)",
    Scenario.HARD_BLOCK: "Scene2 HARD_BLOCK (wlan0 down → fast link-layer failover)",
    Scenario.REJOIN:     "Scene3 REJOIN     (wlan0 down + originator flush → cold rejoin)",
}

# Disruption wait per scenario (seconds B stays blocked before unblock).
# All three need >= 30s so A's BATMAN times out B and routes via D,
# making the failover → D phase visible at C's wlan0 pcap.
# REJOIN differs from HARD_BLOCK only at unblock time (originator flush),
# not during the disruption period itself.
DISRUPTION_WAIT = {
    Scenario.OGM_BLOCK:  35,  # BATMAN orig_timeout ≈ 30s + margin
    Scenario.HARD_BLOCK: 35,  # organic convergence to D
    Scenario.REJOIN:     35,  # same — need D phase at C before flush + unblock
}

# === Test Parameters ===
UDP_PROBE_PORT        = 9999
UDP_PROBE_INTERVAL_MS = 50
BASELINE_WAIT              = 5   # seconds of stable baseline before block
STABILIZE_AFTER_FAILOVER   = 5   # extra wait after disruption period ends
SWITCHBACK_TIMEOUT         = 0   # disabled: not measuring switchback
STABILIZE_WAIT             = 12  # seconds between runs

# === Output ===
OUTPUT_DIR   = os.path.dirname(os.path.abspath(__file__))
TIMESTAMP_STR = datetime.now().strftime("%Y%m%d_%H%M%S")
OUTPUT_FILE  = os.path.join(OUTPUT_DIR, f"tc2_scenarios_{TIMESTAMP_STR}.csv")
PCAP_DIR     = os.path.join(OUTPUT_DIR, f"tc2_scenarios_pcaps_{TIMESTAMP_STR}")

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

# Writes: "<recv_ts> <send_ts> <seq>\n" — matches parse_recv_log format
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


# ─────────────────────────── SSH helpers ───────────────────────────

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


# ─────────────────────────── OGM Control ───────────────────────────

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


# ─────────────────────────── Traceroute ───────────────────────────

def bat_traceroute():
    _, out = ssh(
        DRONES[NODE_A]["mgmt"],
        f"sudo batctl -m bat0 traceroute {DRONES[NODE_C]['bat']}",
        timeout=15,
    )
    return out.strip()


# ─────────────────────────── Originator table flush (TC1-style) ───────────────────────────

def clear_originator_tables():
    """Force A and C to forget all BATMAN routes: del + re-add wlan0 in parallel.
    Used by REJOIN scenario before unblocking B — gives B a clean slate to rejoin.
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


# ─────────────────────────── Cleanup ───────────────────────────

def full_cleanup():
    for node in [NODE_A, NODE_C]:
        ssh(
            DRONES[node]["mgmt"],
            "sudo pkill -f 'python3 /tmp/udp_' 2>/dev/null; "
            "sudo pkill -9 tcpdump 2>/dev/null; "
            "sudo ip link set wlan0 promisc off 2>/dev/null; "
            "rm -f /tmp/tc2_*.pcap /tmp/udp_recv_tc2_*.log 2>/dev/null; true",
        )
    unblock_all_relays()
    time.sleep(1)


def unblock_all_relays():
    """Full wlan0 recovery for both relay nodes regardless of scenario."""
    restore_cmd = (
        "sudo ip link set wlan0 up 2>/dev/null || true; "
        "sleep 0.5; "
        "sudo iw dev wlan0 ibss join batman-net 5745 fixed-freq 2>/dev/null || true; "
        "sleep 0.3; "
        "sudo batctl -m bat0 if add wlan0 2>/dev/null || true"
    )
    for relay in [NODE_B, NODE_D]:
        ssh(DRONES[relay]["mgmt"], restore_cmd)


# ─────────────────────────── Block / Unblock relay (dynamic) ─────────────

def block_relay(relay_node, scenario):
    """Block whichever relay is the current primary."""
    mgmt = DRONES[relay_node]["mgmt"]
    if scenario == Scenario.OGM_BLOCK:
        ssh(mgmt, "sudo batctl -m bat0 if del wlan0 2>/dev/null || true")
    elif scenario in (Scenario.HARD_BLOCK, Scenario.REJOIN):
        ssh(
            mgmt,
            "sudo batctl -m bat0 if del wlan0 2>/dev/null || true; "
            "sudo iw dev wlan0 ibss leave 2>/dev/null || true; "
            "sudo ip link set wlan0 down 2>/dev/null || true",
        )


def unblock_relay(relay_node, scenario):
    """Restore whichever relay was blocked."""
    mgmt = DRONES[relay_node]["mgmt"]
    if scenario == Scenario.OGM_BLOCK:
        ssh(mgmt, "sudo batctl -m bat0 if add wlan0 2>/dev/null || true")
    elif scenario in (Scenario.HARD_BLOCK, Scenario.REJOIN):
        ssh(
            mgmt,
            "sudo ip link set wlan0 up; "
            "sleep 0.5; "
            "sudo iw dev wlan0 ibss join batman-net 5745 fixed-freq 2>/dev/null || true; "
            "sleep 0.3; "
            "sudo batctl -m bat0 if add wlan0 2>/dev/null || true",
        )


# ─────────────────────────── Nexthop check ───────────────────────────

def get_current_nexthop_for_c():
    """Return 'B', 'D', or 'unknown' — checks A's best route to C (MAC suffix 2e:a6)."""
    _, out = ssh(DRONES[NODE_A]["mgmt"], "sudo batctl -m bat0 o 2>/dev/null")
    for line in out.strip().split("\n"):
        stripped = line.strip()
        if not stripped.startswith("*"):
            continue
        if "2e:a6" not in stripped:
            continue
        parts = stripped.lstrip("* ").split()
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


# ─────────────────────────── UDP Sender / Receiver ───────────────────────────

def start_udp_sender():
    dst_ip = DRONES[NODE_C]["bat"]
    ssh(
        DRONES[NODE_A]["mgmt"],
        f"nohup python3 /tmp/udp_sender.py {dst_ip} {UDP_PROBE_PORT} "
        f"{UDP_PROBE_INTERVAL_MS} > /dev/null 2>&1 &",
    )
    time.sleep(0.3)


def stop_udp_sender():
    ssh(DRONES[NODE_A]["mgmt"],
        "sudo pkill -f 'python3 /tmp/udp_sender' 2>/dev/null; true")


def start_udp_receiver(run_label):
    recv_log = f"/tmp/udp_recv_tc2_{run_label}.log"
    ssh(
        DRONES[NODE_C]["mgmt"],
        f"nohup python3 /tmp/udp_receiver.py {UDP_PROBE_PORT} {recv_log} "
        f"> /dev/null 2>&1 &",
    )
    time.sleep(0.3)
    return recv_log


def stop_udp_receiver():
    ssh(DRONES[NODE_C]["mgmt"],
        "sudo pkill -f 'python3 /tmp/udp_receiver' 2>/dev/null; true")


# ─────────────────────────── tcpdump on C's wlan0 ───────────────────────────

def start_tcpdump_c(run_label):
    """Capture BATMAN unicast frames arriving at C's wlan0.

    Filter: ether proto 0x4305 AND ether dst C_WLAN_MAC
      → only frames the last hop (B or D) forwarded directly to C
    ether src in each frame = B_WLAN_MAC or D_WLAN_MAC → identifies active path.
    """
    mgmt = DRONES[NODE_C]["mgmt"]
    pcap = f"/tmp/tc2_{run_label}_c_wlan0.pcap"
    bat_filter = (
        f"(ether proto 0x4305 or (vlan and ether proto 0x4305)) "
        f"and ether dst {NODE_C_WLAN_MAC}"
    )
    ssh(
        mgmt,
        f"sudo ip link set wlan0 promisc on; "
        f"sudo pkill -9 tcpdump 2>/dev/null; rm -f {pcap}; "
        f"nohup sudo tcpdump -i wlan0 -n -e -w {pcap} --time-stamp-precision=micro "
        f"'{bat_filter}' > /dev/null 2>&1 &",
    )
    time.sleep(0.5)
    return pcap


def stop_tcpdump_c(remote_pcap, run_label):
    mgmt = DRONES[NODE_C]["mgmt"]
    ssh(mgmt,
        "sudo pkill -2 tcpdump 2>/dev/null; sleep 0.5; "
        "sudo ip link set wlan0 promisc off")
    time.sleep(1)
    os.makedirs(PCAP_DIR, exist_ok=True)
    local_pcap = os.path.join(PCAP_DIR, f"tc2_{run_label}_c_wlan0.pcap")
    scp_from(mgmt, remote_pcap, local_pcap)
    return local_pcap


# ─────────────────────────── pcap parsing (C's wlan0) ───────────────────────────

def parse_c_wlan0_pcap(local_pcap):
    """Parse C's wlan0 pcap. Returns list of (timestamp, 'B'|'D'|'other').

    In tcpdump -e output the src MAC appears before '>'.
    B_WLAN_MAC as src → packet arrived via primary relay B.
    D_WLAN_MAC as src → packet arrived via backup relay D.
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
            if NODE_B_WLAN_MAC in line:
                via = "B"
            elif NODE_D_WLAN_MAC in line:
                via = "D"
            else:
                via = "other"
            entries.append((ts, via))
        return entries
    except Exception:
        return []


# ─────────────────────────── recv log parsing ───────────────────────────

def parse_recv_log(local_log_path):
    """Parse UDP receiver log on C.

    Log format per line: <recv_ts> <send_ts> <seq>

    Downtime = t_last_recv (last packet before first big gap)
             → t_stable_recv (start of first run of STABLE_RUN consecutive
               packets all with inter-arrival < MIN_GAP_S)

    Using stable-run detection filters out the BATMAN flapping period where
    packets arrive sporadically (150~450ms gaps) while the routing table is
    still oscillating between primary and backup.

    Returns None if no disruption gap >= MIN_GAP_S found.
    """
    MIN_GAP_S  = 0.15  # 3× probe interval — minimum gap to count as disruption
    STABLE_RUN = 5     # consecutive packets with gap < MIN_GAP_S = path stable

    entries = []
    try:
        with open(local_log_path) as f:
            for line in f:
                parts = line.strip().split()
                if len(parts) >= 3:
                    recv_ts = float(parts[0])
                    seq     = int(parts[2])
                    entries.append((recv_ts, seq))
    except (FileNotFoundError, ValueError):
        return None

    if len(entries) < 10:
        return None

    # Step 1: find FIRST gap >= MIN_GAP_S (start of disruption)
    gap_start_idx = None
    for i in range(1, len(entries)):
        if entries[i][0] - entries[i - 1][0] >= MIN_GAP_S:
            gap_start_idx = i - 1
            break

    if gap_start_idx is None:
        return None

    t_last_recv = entries[gap_start_idx][0]

    # Step 2: from gap_start_idx+1 onward, find first run of STABLE_RUN
    # consecutive packets where every inter-arrival < MIN_GAP_S
    t_stable_recv = None
    stable_start  = gap_start_idx + 1
    run_len = 1
    for i in range(gap_start_idx + 2, len(entries)):
        gap = entries[i][0] - entries[i - 1][0]
        if gap < MIN_GAP_S:
            run_len += 1
            if run_len >= STABLE_RUN:
                # stable_start is the index where this run began
                t_stable_recv = entries[stable_start][0]
                break
        else:
            stable_start = i
            run_len = 1

    if t_stable_recv is None:
        # Path never stabilised within the log window
        t_stable_recv = entries[-1][0]

    lost_pkts     = entries[gap_start_idx + 1][1] - entries[gap_start_idx][1] - 1
    total_pkts    = entries[-1][1] - entries[0][1] + 1
    received_pkts = len(entries)

    return {
        "t_last_recv":   t_last_recv,
        "t_first_recv":  t_stable_recv,          # now = start of stable run
        "gap_s":         t_stable_recv - t_last_recv,
        "lost_pkts":     lost_pkts,
        "total_pkts":    total_pkts,
        "received_pkts": received_pkts,
    }


# ─────────────────────────── metrics from C's pcap ───────────────────────────

def compute_metrics(entries, primary="B", backup="D"):
    """Compute failover / switchback from C's wlan0 pcap (path-level timing).

    primary → backup direction is the failover; backup → primary is the switchback.
    CONFIRM_N consecutive same-path frames within CONFIRM_WINDOW_S required
    to declare a stable transition.
    """
    CONFIRM_N        = 5
    CONFIRM_WINDOW_S = 1.0

    # Canonical key names always use P (primary) and S (secondary/backup)
    result = {
        "T_last_P_at_C":   None,
        "T_first_S_at_C":  None,
        "T_last_S_at_C":   None,
        "T_first_P_at_C":  None,
        "failover_s":      None,
        "switchback_s":    None,
        "baseline_via":    None,
        "anomaly":         "",
    }

    if len(entries) < CONFIRM_N:
        result["anomaly"] = "too_few_entries"
        return result

    first_20 = entries[:20]
    p0 = sum(1 for e in first_20 if e[1] == primary)
    s0 = sum(1 for e in first_20 if e[1] == backup)
    if p0 + s0 == 0:
        result["baseline_via"] = "other"
    else:
        result["baseline_via"] = primary if p0 >= s0 else backup

    def first_stable(seq, label, start_idx=0):
        for i in range(start_idx, len(seq) - CONFIRM_N + 1):
            window = seq[i: i + CONFIRM_N]
            if all(e[1] == label for e in window):
                if window[-1][0] - window[0][0] < CONFIRM_WINDOW_S:
                    return i
        return None

    # Failover: primary → backup transition at C
    s_stable_idx = first_stable(entries, backup)
    if s_stable_idx is not None:
        result["T_first_S_at_C"] = entries[s_stable_idx][0]
        p_before_s = [i for i in range(s_stable_idx) if entries[i][1] == primary]
        if p_before_s:
            result["T_last_P_at_C"] = entries[p_before_s[-1]][0]
            result["failover_s"] = max(
                0.0, result["T_first_S_at_C"] - result["T_last_P_at_C"]
            )

        # Switchback: backup → primary transition at C
        p_stable_idx = first_stable(entries, primary, start_idx=s_stable_idx + CONFIRM_N)
        if p_stable_idx is not None:
            result["T_first_P_at_C"] = entries[p_stable_idx][0]
            s_in_phase = [
                i for i in range(s_stable_idx, p_stable_idx) if entries[i][1] == backup
            ]
            if s_in_phase:
                result["T_last_S_at_C"] = entries[s_in_phase[-1]][0]
                result["switchback_s"] = max(
                    0.0, result["T_first_P_at_C"] - result["T_last_S_at_C"]
                )

    if s_stable_idx is None:
        result["anomaly"] = "no_failover_detected"

    return result


# ─────────────────────────── single test run ───────────────────────────

def run_single_test(ogm_ms, scenario, run_num):
    label        = f"{ogm_ms}_{scenario.value}_{run_num}"
    disrupt_wait = DISRUPTION_WAIT[scenario]

    result = {
        "ogm_ms":          ogm_ms,
        "scenario":        scenario.value,
        "run":             run_num,
        "timestamp":       datetime.now().isoformat(),
        "ogm_verified":    "",
        "bat_tr_before":   "",
        "baseline_via":    "",
        "probe_interval_ms": UDP_PROBE_INTERVAL_MS,
        "T_block":         "",
        "T_unblock":       "",
        "T_last_P_at_C":   "",
        "T_first_S_at_C":  "",
        "T_last_S_at_C":   "",
        "T_first_P_at_C":  "",
        "primary_relay":   "",
        "backup_relay":    "",
        "failover_poll_s": "",
        "failover_s":      "",
        "switchback_s":    "",
        "downtime_s":      "",
        "lost_pkts":       "",
        "total_pkts":      "",
        "received_pkts":   "",
        "anomaly":         "",
        "pcap_file":       "",
    }

    full_cleanup()

    result["ogm_verified"] = str(verify_ogm())

    # ── Detect which relay is primary (higher TQ) right now ──
    nh = get_current_nexthop_for_c()
    if nh == "B":
        primary_label  = "B"
        backup_label   = "D"
        primary_node   = NODE_B
    elif nh == "D":
        primary_label  = "D"
        backup_label   = "B"
        primary_node   = NODE_D
    else:
        log(f"  WARNING: nexthop unknown ({nh}), defaulting primary=B")
        primary_label  = "B"
        backup_label   = "D"
        primary_node   = NODE_B

    result["primary_relay"] = primary_label
    result["backup_relay"]  = backup_label
    log(f"  nexthop A→C: {nh}  → primary={primary_label}, backup={backup_label}")

    tr = bat_traceroute()
    result["bat_tr_before"] = tr.replace("\n", " | ")

    # Start tcpdump on C's wlan0 (path identification at receiver)
    remote_pcap = start_tcpdump_c(label)

    # Start UDP receiver on C (data-plane outage measurement)
    recv_log = start_udp_receiver(label)

    # Start UDP sender on A
    start_udp_sender()

    log(f"  baseline ({BASELINE_WAIT}s)...")
    time.sleep(BASELINE_WAIT)

    # === BLOCK primary relay ===
    t_block = time.time()
    log(f"  BLOCK {primary_label} ({primary_node}) via {scenario.value}...")
    block_relay(primary_node, scenario)
    result["T_block"] = f"{t_block:.6f}"

    # For OGM_BLOCK poll until nexthop flips to backup (or timeout)
    if scenario == Scenario.OGM_BLOCK:
        log(f"  polling until A switches nexthop to {backup_label}...")
        t_poll_start = time.time()
        for poll in range(disrupt_wait):
            time.sleep(1)
            nh_now = get_current_nexthop_for_c()
            log(f"    +{poll + 1}s: nexthop={nh_now}")
            if nh_now == backup_label:
                result["failover_poll_s"] = f"{poll + 1}"
                log(f"  nexthop switched to {backup_label} after {poll + 1}s")
                break
        else:
            result["failover_poll_s"] = "TIMEOUT"
            log(f"  WARNING: nexthop still not {backup_label} after disruption wait!")
        time.sleep(STABILIZE_AFTER_FAILOVER)
    else:
        log(f"  disruption wait ({disrupt_wait}s)...")
        time.sleep(disrupt_wait)
        log(f"  stabilize post-disruption ({STABILIZE_AFTER_FAILOVER}s)...")
        time.sleep(STABILIZE_AFTER_FAILOVER)

    # REJOIN only: flush originator tables on A and C before restoring primary
    if scenario == Scenario.REJOIN:
        log("  Clearing originator tables on A and C (cold rejoin)...")
        clear_originator_tables()
        time.sleep(0.5)

    # === UNBLOCK primary relay ===
    t_unblock = time.time()
    log(f"  UNBLOCK {primary_label} ({scenario.value})...")
    unblock_relay(primary_node, scenario)
    result["T_unblock"] = f"{t_unblock:.6f}"

    # Wait for switchback (A's nexthop returns to primary — higher TQ)
    log(f"  waiting for switchback to {primary_label} (max {SWITCHBACK_TIMEOUT}s)...")
    switched_back = False
    for i in range(SWITCHBACK_TIMEOUT):
        time.sleep(1)
        nh = get_current_nexthop_for_c()
        if nh == primary_label:
            log(f"  nexthop back to {primary_label} after {i + 1}s")
            switched_back = True
            break
    if not switched_back:
        log(f"  WARNING: nexthop did not switch back to {primary_label} within timeout")

    time.sleep(3)  # capture a few post-switchback frames

    # Stop probes and tcpdump
    stop_udp_sender()
    stop_udp_receiver()
    local_pcap = stop_tcpdump_c(remote_pcap, label)
    result["pcap_file"] = local_pcap

    # Fetch receiver log from C
    os.makedirs(PCAP_DIR, exist_ok=True)
    local_recv_log = os.path.join(PCAP_DIR, f"udp_recv_tc2_{label}.log")
    scp_from(DRONES[NODE_C]["mgmt"], recv_log, local_recv_log)

    # ── Parse C's wlan0 pcap → path-level failover / switchback ──
    entries = parse_c_wlan0_pcap(local_pcap)
    p_count = sum(1 for e in entries if e[1] == primary_label)
    s_count = sum(1 for e in entries if e[1] == backup_label)
    log(f"  pcap at C: {len(entries)} frames (via_{primary_label}={p_count}, via_{backup_label}={s_count})")

    metrics = compute_metrics(entries, primary=primary_label, backup=backup_label)
    result["baseline_via"] = metrics.get("baseline_via", "") or ""
    result["anomaly"]      = metrics.get("anomaly", "")

    for k in ("T_last_P_at_C", "T_first_S_at_C", "T_last_S_at_C", "T_first_P_at_C"):
        result[k] = f"{metrics[k]:.6f}" if metrics.get(k) else "N/A"

    result["failover_s"]  = (
        f"{metrics['failover_s']:.3f}"  if metrics["failover_s"]  is not None else "TIMEOUT"
    )
    result["switchback_s"] = (
        f"{metrics['switchback_s']:.3f}" if metrics["switchback_s"] is not None else "TIMEOUT"
    )

    # ── Parse C's receiver log → data-plane outage ──
    parsed = parse_recv_log(local_recv_log)
    if parsed:
        result["downtime_s"]    = f"{parsed['gap_s']:.3f}"
        result["lost_pkts"]     = max(0, parsed["lost_pkts"])
        result["total_pkts"]    = parsed["total_pkts"]
        result["received_pkts"] = parsed["received_pkts"]
    else:
        result["downtime_s"] = "NO_GAP"

    full_cleanup()
    return result


# ─────────────────────────── main ───────────────────────────

def main():
    parser = argparse.ArgumentParser(description="TC-2 Failover Scenario Test")
    parser.add_argument("--quick", action="store_true",
                        help="Quick test: 1 run, OGM=1000, all 3 scenes")
    parser.add_argument("--scene", nargs="+",
                        choices=["ogm_block", "hard_block", "rejoin"],
                        help="Scenarios to test (default: all)")
    parser.add_argument("--ogm", nargs="+", type=int,
                        help="OGM intervals to test (default: 1000 700 500 200)")
    parser.add_argument("--runs", type=int, default=None,
                        help="Number of runs per OGM (default: 10 full, 1 quick)")
    args = parser.parse_args()

    if args.quick:
        OGM_VALUES = [1000]
        RUNS = 1
        scenarios = list(Scenario)
    else:
        OGM_VALUES = args.ogm if args.ogm else [1000, 700, 500, 200]
        RUNS = args.runs if args.runs else 10
        scenarios = [Scenario(s) for s in args.scene] if args.scene else list(Scenario)

    os.makedirs(PCAP_DIR, exist_ok=True)

    print("=" * 70)
    print("TC-2 Failover Scenario Test  [C-side measurement]")
    print(f"Mode:      {'QUICK' if args.quick else 'FULL'}")
    print(f"Topology:  A({NODE_A}) → B({NODE_B}) / D({NODE_D}) → C({NODE_C})")
    print(f"OGM:       {OGM_VALUES} ms")
    print(f"Runs:      {RUNS} per (OGM, scenario)")
    print(f"Scenarios: {[s.value for s in scenarios]}")
    print(f"Metric:    failover/switchback at C's wlan0 (ether src = B|D MAC)")
    print(f"           downtime = largest gap in C's UDP receive log")
    print(f"Output:    {OUTPUT_FILE}")
    print("=" * 70)

    # Deploy scripts
    log("Deploying UDP scripts to A and C...")
    ssh(DRONES[NODE_A]["mgmt"],
        f"cat > /tmp/udp_sender.py << 'PYEOF'\n{UDP_SENDER_SCRIPT}\nPYEOF")
    ssh(DRONES[NODE_C]["mgmt"],
        f"cat > /tmp/udp_receiver.py << 'PYEOF'\n{UDP_RECEIVER_SCRIPT}\nPYEOF")

    # Verify connectivity
    log("Verifying A→C connectivity...")
    rc, _ = ssh(DRONES[NODE_A]["mgmt"], f"ping -c2 -W3 {DRONES[NODE_C]['bat']}")
    if rc != 0:
        log("ERROR: A→C not reachable!")
        sys.exit(1)
    log("A→C OK")

    nh = get_current_nexthop_for_c()
    log(f"Initial nexthop A→C: {nh}")

    fieldnames = [
        "ogm_ms", "scenario", "run", "timestamp", "ogm_verified",
        "bat_tr_before", "baseline_via", "primary_relay", "backup_relay",
        "probe_interval_ms", "T_block", "T_unblock",
        "T_last_P_at_C", "T_first_S_at_C", "T_last_S_at_C", "T_first_P_at_C",
        "failover_poll_s", "failover_s", "switchback_s", "downtime_s",
        "lost_pkts", "total_pkts", "received_pkts",
        "anomaly", "pcap_file",
    ]

    all_results = []

    for scenario in scenarios:
        print(f"\n{'=' * 70}")
        print(f"{SCENARIO_LABELS[scenario]}")
        print(f"{'=' * 70}")

        for ogm_ms in OGM_VALUES:
            print(f"\n  --- OGM = {ogm_ms} ms ---")
            set_ogm(ogm_ms)
            time.sleep(2)
            log(f"  OGM verified: {verify_ogm()}")

            for run in range(1, RUNS + 1):
                log(f"  [{scenario.value}] OGM={ogm_ms}ms  Run {run}/{RUNS}")
                try:
                    result = run_single_test(ogm_ms, scenario, run)
                except Exception as e:
                    log(f"  ERROR: {e}")
                    result = {k: "" for k in fieldnames}
                    result.update({
                        "ogm_ms": ogm_ms, "scenario": scenario.value, "run": run,
                        "failover_s": f"ERROR: {e}", "switchback_s": "ERROR",
                        "downtime_s": "ERROR",
                    })

                all_results.append(result)

                fp = result.get("failover_poll_s", "")
                fo = result.get("failover_s", "N/A")
                sb = result.get("switchback_s", "N/A")
                dn = result.get("downtime_s", "N/A")
                an = result.get("anomaly", "")
                an_str = f" ⚠ {an}" if an else ""
                fp_str = f"  poll={fp}s" if fp else ""
                log(f"  ▶ downtime={dn}s{fp_str}  failover={fo}s  switchback={sb}s{an_str}")

                with open(OUTPUT_FILE, "w", newline="") as f:
                    writer = csv.DictWriter(f, fieldnames=fieldnames)
                    writer.writeheader()
                    writer.writerows(all_results)

                log(f"  stabilizing ({STABILIZE_WAIT}s)...")
                time.sleep(STABILIZE_WAIT)

    log("Resetting OGM to 1000ms...")
    set_ogm(1000)

    print(f"\n{'=' * 70}")
    print("SUMMARY")
    print(f"{'=' * 70}\n")

    for scenario in scenarios:
        print(f"  {SCENARIO_LABELS[scenario]}")
        for ogm_ms in OGM_VALUES:
            valid = [
                r for r in all_results
                if r["scenario"] == scenario.value
                and r["ogm_ms"] == ogm_ms
                and str(r.get("failover_s", "")) not in ("TIMEOUT", "ERROR", "", "N/A")
            ]
            if valid:
                fo_vals = [float(r["failover_s"]) for r in valid]
                sb_vals = [
                    float(r["switchback_s"]) for r in valid
                    if str(r.get("switchback_s", "")) not in ("TIMEOUT", "ERROR", "", "N/A")
                ]
                dn_vals = [
                    float(r["downtime_s"]) for r in valid
                    if str(r.get("downtime_s", "")) not in ("NO_GAP", "ERROR", "", "N/A")
                ]
                anomalies = sum(
                    1 for r in all_results
                    if r["scenario"] == scenario.value
                    and r["ogm_ms"] == ogm_ms
                    and r.get("anomaly", "")
                )
                avg_fo = sum(fo_vals) / len(fo_vals)
                avg_sb = sum(sb_vals) / len(sb_vals) if sb_vals else float("nan")
                avg_dn = sum(dn_vals) / len(dn_vals) if dn_vals else float("nan")
                print(
                    f"    OGM={ogm_ms:>4}ms  failover={avg_fo:.3f}s  "
                    f"switchback={avg_sb:.3f}s  downtime={avg_dn:.3f}s  "
                    f"n={len(fo_vals)}  anomalies={anomalies}"
                )
            else:
                print(f"    OGM={ogm_ms:>4}ms  N/A  n=0")
        print()

    print(f"Results: {OUTPUT_FILE}")
    print(f"Pcaps:   {PCAP_DIR}/")
    log("Done!")


if __name__ == "__main__":
    main()
