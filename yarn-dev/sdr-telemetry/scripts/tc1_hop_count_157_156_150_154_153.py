#!/usr/bin/env python3
"""TC-1 Extended: Hop Count Impact on Rejoin Time — B-fail / D-takeover variant.

Chain topology (TC rules already applied):
  A(157) → B(156) → 150 → 154 → 153

B = drone-156: blocked (wlan0 down) to simulate relay failure.
D = drone-155: brought online AFTER B is blocked, taking over B's relay position.
               D starts the test offline (wlan0 down / not in batman).

Sequence per run:
  1. Baseline traffic flows through B.
  2. Block B  (T1) — all downstream flows disrupted.
  3. [--clear] A + destinations clear originator tables (cold rejoin).
  4. Bring D online (T2) — D joins IBSS and batman, replacing B as relay.
  5. Measure how long each flow takes to recover through D.

Three parallel UDP flows from A(157):
  Flow hop2: 157 → 150   (2 hops: A→D→150)
  Flow hop3: 157 → 154   (3 hops: A→D→150→154)
  Flow hop4: 157 → 153   (4 hops: A→D→150→154→153)

Two rejoin modes:
  --clear    (default) A + all destinations do batctl if del/add before D comes up.
                       Simulates cold rejoin (all nodes forget stale routes).
  --no-clear           Nodes keep their originator tables (warm rejoin).

Measurement (each destination's own clock — no cross-node sync needed):
  T_first_ogm_from_D : first D OGM seen at 150's wlan0 after D comes online
                       (150 is D's direct downstream neighbor → earliest detection)
  T_first_recv_hopN  : first UDP packet received at hopN destination after gap
  total_rejoin_s     = T_first_recv - T2_online  (end-to-end recovery latency)
  convergence_s      = T_first_recv - T_first_ogm_from_D
                       (routing propagation delay per hop after D's first OGM)

Expected: convergence_s grows with hop count (same reasoning as original TC-1).

Usage:
  ./tc1_hop_count_157_156_150_154_153.py                      # clear, full
  ./tc1_hop_count_157_156_150_154_153.py --no-clear           # no-clear, full
  ./tc1_hop_count_157_156_150_154_153.py --quick              # clear, 1 run OGM=1000
  ./tc1_hop_count_157_156_150_154_153.py --no-clear --quick   # no-clear, 1 run
  ./tc1_hop_count_157_156_150_154_153.py --ogm 500 200 --runs 5
"""

import subprocess
import time
import csv
import os
import sys
import argparse
from datetime import datetime

# ── Node configuration ────────────────────────────────────────────────────────

DRONES = {
    "drone-157": {"mgmt": "10.101.129.157", "bat": "10.0.0.157"},  # A sender
    "drone-156": {"mgmt": "10.101.129.156", "bat": "10.0.0.156"},  # B relay (blocked at T1)
    "drone-155": {"mgmt": "10.101.129.155", "bat": "10.0.0.155"},  # D relay (comes online at T2)
    "drone-150": {"mgmt": "10.101.129.150", "bat": "10.0.0.150"},  # 2-hop dest
    "drone-154": {"mgmt": "10.101.129.154", "bat": "10.0.0.154"},  # 3-hop dest
    "drone-153": {"mgmt": "10.101.129.153", "bat": "10.0.0.153"},  # 4-hop dest
}

NODE_A = "drone-157"
NODE_B = "drone-156"
NODE_D = "drone-155"

# D's wlan0 MAC — for capturing D's OGM at 150 (D's direct downstream neighbor)
NODE_D_WLAN_MAC = "2c:cf:67:d6:2e:93"

# Flows: 3 parallel UDP streams, each to a different hop destination
FLOWS = [
    {"label": "hop2", "hops": 2, "node": "drone-150", "port": 9991},
    {"label": "hop3", "hops": 3, "node": "drone-154", "port": 9992},
    {"label": "hop4", "hops": 4, "node": "drone-153", "port": 9993},
]

# Capture D's OGM at drone-150 (D's direct downstream neighbor in the new chain).
# 150 is the first node that will hear D's OGM over the air.
OGM_CAPTURE_NODE = "drone-150"

# ── Test parameters ───────────────────────────────────────────────────────────

OGM_VALUES    = [1000, 700, 500, 200]
RUNS          = 10
UDP_PROBE_INTERVAL_MS  = 50   # 50ms probe, well below min OGM (200ms)
BASELINE_WAIT          = 3    # seconds of traffic before block
DISRUPTION_WAIT        = 5    # seconds B stays blocked
RECOVERY_TIMEOUT       = 15   # max wait for last flow to recover
POST_RECOVERY_WAIT     = 3    # extra wait after recovery for trailing data
STABILIZE_WAIT         = 12   # between runs

# ── Output paths (filled in after args are parsed) ────────────────────────────

OUTPUT_DIR = os.path.dirname(os.path.abspath(__file__))
TIMESTAMP  = datetime.now().strftime("%Y%m%d_%H%M%S")
# OUTPUT_FILE and PCAP_DIR are set in main() after --no-clear is known

SSH_USER = "k200"

# ── Embedded Python scripts deployed via SSH ──────────────────────────────────

UDP_SENDER_SCRIPT = r"""
import socket, time, sys
sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
dst = (sys.argv[1], int(sys.argv[2]))
interval = float(sys.argv[3]) / 1000.0
seq = 0
while True:
    ts = time.time()
    try:
        sock.sendto(f"{ts:.6f} {seq}".encode(), dst)
    except OSError:
        pass  # route temporarily unreachable; keep running so we recover when route restores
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

# ── SSH helpers ───────────────────────────────────────────────────────────────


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
        capture_output=True, timeout=15,
    )


def log(msg):
    ts = datetime.now().strftime("%H:%M:%S.%f")[:-3]
    print(f"[{ts}] {msg}", flush=True)


# ── OGM control ───────────────────────────────────────────────────────────────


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


# ── Block / Unblock B ─────────────────────────────────────────────────────────


def block_b():
    """Bring B's wlan0 down: removes it from batman, leaves IBSS, link down.
    SSH via management (10.101.129.x) stays alive."""
    mgmt = DRONES[NODE_B]["mgmt"]
    ssh(mgmt,
        "sudo batctl -m bat0 if del wlan0 2>/dev/null || true; "
        "sudo iw dev wlan0 ibss leave 2>/dev/null || true; "
        "sudo ip link set wlan0 down 2>/dev/null || true")


def unblock_b():
    """Bring B's wlan0 back: link up, rejoin IBSS, re-add to batman."""
    mgmt = DRONES[NODE_B]["mgmt"]
    ssh(mgmt,
        "sudo ip link set wlan0 up; "
        "sleep 0.5; "
        "sudo iw dev wlan0 ibss join batman-net 5745 fixed-freq 2>/dev/null || true; "
        "sleep 0.3; "
        "sudo batctl -m bat0 if add wlan0 2>/dev/null || true")


def block_d():
    """Bring D's wlan0 down: removes it from batman, leaves IBSS, link down.
    D starts each run offline so it can take over B's relay position on demand."""
    mgmt = DRONES[NODE_D]["mgmt"]
    ssh(mgmt,
        "sudo batctl -m bat0 if del wlan0 2>/dev/null || true; "
        "sudo iw dev wlan0 ibss leave 2>/dev/null || true; "
        "sudo ip link set wlan0 down 2>/dev/null || true")


def unblock_d():
    """Bring D online: link up, join IBSS, add to batman — D takes over B's relay role."""
    mgmt = DRONES[NODE_D]["mgmt"]
    ssh(mgmt,
        "sudo ip link set wlan0 up; "
        "sleep 0.5; "
        "sudo iw dev wlan0 ibss join batman-net 5745 fixed-freq 2>/dev/null || true; "
        "sleep 0.3; "
        "sudo batctl -m bat0 if add wlan0 2>/dev/null || true")


# ── Clear originator tables (cold rejoin) ─────────────────────────────────────


def clear_originator_tables():
    """Remove and re-add wlan0 on A and all destination nodes so they start
    from a clean state when B comes back. bat0 IPs are preserved."""
    cmd = (
        "sudo batctl -m bat0 if del wlan0 2>/dev/null || true; "
        "sleep 0.3; "
        "sudo batctl -m bat0 if add wlan0 2>/dev/null || true"
    )
    nodes = [NODE_A] + [f["node"] for f in FLOWS]
    procs = []
    for node in nodes:
        mgmt = DRONES[node]["mgmt"]
        p = subprocess.Popen(
            ["ssh", "-o", "ConnectTimeout=5", "-o", "StrictHostKeyChecking=no",
             f"{SSH_USER}@{mgmt}", cmd],
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        )
        procs.append(p)
    for p in procs:
        p.wait(timeout=10)


# ── Cleanup ───────────────────────────────────────────────────────────────────


def full_cleanup():
    # Kill probes + tcpdump on all relevant nodes
    for node in [NODE_A] + [f["node"] for f in FLOWS] + [OGM_CAPTURE_NODE]:
        ssh(DRONES[node]["mgmt"],
            "sudo pkill -f 'python3 /tmp/udp_' 2>/dev/null; "
            "sudo pkill -9 tcpdump 2>/dev/null; "
            "rm -f /tmp/udp_recv_*.log /tmp/tc1hop_*.pcap 2>/dev/null; true")
    # Restore original state: B back online, D back offline
    unblock_b()
    block_d()
    time.sleep(1)


# ── UDP probes ────────────────────────────────────────────────────────────────


def deploy_udp_scripts():
    """Push sender/receiver scripts to all relevant nodes."""
    ssh(DRONES[NODE_A]["mgmt"],
        f"cat > /tmp/udp_sender.py << 'PYEOF'\n{UDP_SENDER_SCRIPT}\nPYEOF")
    for flow in FLOWS:
        ssh(DRONES[flow["node"]]["mgmt"],
            f"cat > /tmp/udp_receiver.py << 'PYEOF'\n{UDP_RECEIVER_SCRIPT}\nPYEOF")


def start_udp_receivers(run_label):
    """Start a receiver on each destination node. Returns {label: remote_log_path}."""
    logs = {}
    for flow in FLOWS:
        log_path = f"/tmp/udp_recv_{TIMESTAMP}_{run_label}_{flow['label']}.log"
        ssh(DRONES[flow["node"]]["mgmt"],
            f"nohup python3 /tmp/udp_receiver.py {flow['port']} {log_path} "
            f"> /dev/null 2>&1 &")
        logs[flow["label"]] = log_path
    time.sleep(0.5)
    return logs


def start_udp_senders():
    """Start one sender on A per flow destination."""
    for flow in FLOWS:
        dst_ip = DRONES[flow["node"]]["bat"]
        ssh(DRONES[NODE_A]["mgmt"],
            f"nohup python3 /tmp/udp_sender.py {dst_ip} {flow['port']} "
            f"{UDP_PROBE_INTERVAL_MS} > /dev/null 2>&1 &")
    time.sleep(0.5)


def stop_udp_probes():
    ssh(DRONES[NODE_A]["mgmt"],
        "sudo pkill -f 'python3 /tmp/udp_sender' 2>/dev/null; true")
    for flow in FLOWS:
        ssh(DRONES[flow["node"]]["mgmt"],
            "sudo pkill -f 'python3 /tmp/udp_receiver' 2>/dev/null; true")
    time.sleep(0.5)


# ── tcpdump: B's OGM at 150 ───────────────────────────────────────────────────


def start_ogm_tcpdump(run_label):
    """Capture D's own OGMs on 150's wlan0 (D's direct downstream neighbor).

    When D forwards another node's OGM it also uses D's ether-src, so we must
    match on the batman orig field (not just ether-src) to get only D's own OGMs.

    batman OGMv1 layout (untagged, ethertype 0x4305):
      eth header = 14 bytes; batman orig = payload bytes 8-13 = frame bytes 22-27
      BPF: ether[22:4] == <first 4 bytes of D MAC>
           ether[26:2] == <last 2 bytes of D MAC>

    D's MAC: NODE_D_WLAN_MAC = 2c:cf:67:d6:2e:93
      → ether[22:4] == 0x2ccf67d6 and ether[26:2] == 0x2e93
    """
    mgmt = DRONES[OGM_CAPTURE_NODE]["mgmt"]
    pcap = f"/tmp/tc1hop_{TIMESTAMP}_{run_label}_ogm_from_d.pcap"
    mac_bytes = NODE_D_WLAN_MAC.replace(":", "")
    orig_hi = f"0x{mac_bytes[:8]}"   # first 4 bytes  e.g. 0x2ccf67d6
    orig_lo = f"0x{mac_bytes[8:]}"   # last  2 bytes  e.g. 0x2e93
    bpf = (f"ether src {NODE_D_WLAN_MAC} and ether proto 0x4305 and "
           f"ether[22:4] == {orig_hi} and ether[26:2] == {orig_lo}")
    ssh(mgmt,
        f"sudo pkill -9 tcpdump 2>/dev/null; rm -f {pcap}; "
        f"nohup sudo tcpdump -i wlan0 -n -w {pcap} --time-stamp-precision=micro "
        f"'{bpf}' "
        f"> /dev/null 2>&1 &")
    time.sleep(0.5)
    return pcap


def stop_ogm_tcpdump(remote_pcap, run_label):
    mgmt = DRONES[OGM_CAPTURE_NODE]["mgmt"]
    ssh(mgmt, "sudo pkill -2 tcpdump 2>/dev/null; sleep 0.5")
    time.sleep(1)
    os.makedirs(PCAP_DIR, exist_ok=True)
    local_pcap = os.path.join(PCAP_DIR, f"tc1hop_{TIMESTAMP}_{run_label}_ogm_from_d.pcap")
    scp_from(mgmt, remote_pcap, local_pcap)
    return local_pcap


# ── Parsing ───────────────────────────────────────────────────────────────────


def parse_ogm_pcap(local_pcap, ogm_ms):
    """Return timestamp of D's first OGM seen at 150.

    D starts every run offline (wlan0 down), so tcpdump at 150 sees zero frames
    from D before it comes online.  The first frame in the pcap IS D's first OGM —
    no gap detection needed.  We just require at least one captured frame and that
    the OGMs look periodic (sanity-check via the second frame if available).
    """
    try:
        r = subprocess.run(
            ["tcpdump", "-r", local_pcap, "-tt", "-n", "-v",
             "--time-stamp-precision=micro"],
            capture_output=True, text=True, timeout=10,
        )
        timestamps = []
        current_ts = None
        for line in r.stdout.split("\n"):
            line = line.strip()
            if not line:
                continue
            # Header line of a new frame: starts with a timestamp float
            parts = line.split()
            try:
                ts = float(parts[0])
                current_ts = ts
            except (ValueError, IndexError):
                pass
            # Accept the frame if it carries batman OGM (0x4305) in any position
            if current_ts is not None and "4305" in line:
                if not timestamps or timestamps[-1] != current_ts:
                    timestamps.append(current_ts)
        if not timestamps:
            return None
        # Sanity check: if a second OGM exists, the interval should be roughly
        # in the right ballpark (0.4× – 4× the configured OGM interval).
        if len(timestamps) >= 2:
            interval = timestamps[1] - timestamps[0]
            expected = ogm_ms / 1000.0
            if not (expected * 0.4 <= interval <= expected * 4):
                return None
        return timestamps[0]
    except Exception:
        return None


def parse_recv_log(local_log):
    """Parse UDP receiver log. Returns dict with gap info, or None."""
    entries = []
    try:
        with open(local_log) as f:
            for line in f:
                parts = line.strip().split()
                if len(parts) >= 3:
                    entries.append((float(parts[0]), float(parts[1]), int(parts[2])))
    except (FileNotFoundError, ValueError):
        return None
    if len(entries) < 10:
        return None

    max_gap, gap_idx = 0.0, 0
    for i in range(1, len(entries)):
        g = entries[i][0] - entries[i - 1][0]
        if g > max_gap:
            max_gap, gap_idx = g, i - 1

    if max_gap < 1.0:
        return None

    return {
        "t_last_recv":  entries[gap_idx][0],
        "t_first_recv": entries[gap_idx + 1][0],
        "gap_s":        max_gap,
        "lost_pkts":    entries[gap_idx + 1][2] - entries[gap_idx][2] - 1,
        "total_pkts":   entries[-1][2] - entries[0][2] + 1,
        "received_pkts": len(entries),
    }


# ── Traceroute ────────────────────────────────────────────────────────────────


def bat_traceroutes():
    lines = []
    for flow in FLOWS:
        _, out = ssh(DRONES[NODE_A]["mgmt"],
                     f"sudo batctl -m bat0 traceroute {DRONES[flow['node']]['bat']}",
                     timeout=15)
        lines.append(f"{flow['label']}: {out.strip().replace(chr(10), ' | ')}")
    return "  //  ".join(lines)


# ── Single test run ───────────────────────────────────────────────────────────


def run_single_test(ogm_ms, run_num, do_clear=True):
    label = f"{ogm_ms}_{run_num}"

    result = {
        "mode": "clear" if do_clear else "no_clear",
        "ogm_ms": ogm_ms,
        "run": run_num,
        "timestamp": datetime.now().isoformat(),
        "ogm_verified": "",
        "bat_tr_before": "",
        "probe_interval_ms": UDP_PROBE_INTERVAL_MS,
        "T1_block": "",
        "T2_online": "",
        "T_first_ogm_from_D": "",
        # per-flow columns
        "hop2_t_first_recv": "",
        "hop2_total_rejoin_s": "",
        "hop2_convergence_s": "",
        "hop2_lost_pkts": "",
        "hop3_t_first_recv": "",
        "hop3_total_rejoin_s": "",
        "hop3_convergence_s": "",
        "hop3_lost_pkts": "",
        "hop4_t_first_recv": "",
        "hop4_total_rejoin_s": "",
        "hop4_convergence_s": "",
        "hop4_lost_pkts": "",
        "anomaly": "",
    }

    full_cleanup()

    result["ogm_verified"] = str(verify_ogm())
    result["bat_tr_before"] = bat_traceroutes()

    # Ensure D starts offline before the run
    log("  pre-blocking D (drone-155) to ensure clean start...")
    block_d()
    time.sleep(1)

    # Start OGM capture on 150 (watching for D's first OGM)
    remote_ogm_pcap = start_ogm_tcpdump(label)

    # Start receivers on all 3 destinations
    remote_recv_logs = start_udp_receivers(label)

    # Start senders from A (traffic flows via B initially)
    start_udp_senders()

    log(f"  baseline via B ({BASELINE_WAIT}s)...")
    time.sleep(BASELINE_WAIT)

    # === BLOCK B ===
    t1 = time.time()
    log("  BLOCK B (drone-156 wlan0 down) — all flows disrupted...")
    block_b()
    result["T1_block"] = f"{t1:.6f}"

    log(f"  disruption wait ({DISRUPTION_WAIT}s)...")
    time.sleep(DISRUPTION_WAIT)

    # Clear originator tables on A + all destinations (cold rejoin, if enabled)
    if do_clear:
        log("  clearing originator tables (A + 150 + 154 + 153)...")
        clear_originator_tables()
        time.sleep(0.5)

    # === BRING D ONLINE (D takes over B's relay position) ===
    t2 = time.time()
    log("  BRING D ONLINE (drone-155 joins mesh as relay)...")
    unblock_d()
    result["T2_online"] = f"{t2:.6f}"

    # Poll for last flow (hop4/153) to recover — it takes the longest
    log(f"  waiting for recovery via D (max {RECOVERY_TIMEOUT}s)...")
    last_flow = FLOWS[-1]  # hop4 = drone-153
    recovered = False
    for _ in range(RECOVERY_TIMEOUT):
        time.sleep(1)
        _, out = ssh(DRONES[last_flow["node"]]["mgmt"],
                     f"tail -1 {remote_recv_logs[last_flow['label']]} 2>/dev/null")
        if out.strip():
            try:
                if float(out.strip().split()[0]) > t2:
                    recovered = True
                    break
            except (ValueError, IndexError):
                pass

    if not recovered:
        log("  WARNING: hop4 did not recover within timeout")

    time.sleep(POST_RECOVERY_WAIT)

    # Stop probes + tcpdump
    stop_udp_probes()
    local_ogm_pcap = stop_ogm_tcpdump(remote_ogm_pcap, label)

    # Fetch receiver logs
    os.makedirs(PCAP_DIR, exist_ok=True)
    local_recv_logs = {}
    for flow in FLOWS:
        local_log = os.path.join(PCAP_DIR, f"udp_recv_{TIMESTAMP}_{label}_{flow['label']}.log")
        scp_from(DRONES[flow["node"]]["mgmt"],
                 remote_recv_logs[flow["label"]], local_log)
        local_recv_logs[flow["label"]] = local_log

    # Parse OGM pcap — D starts offline, so first frame in pcap = D's first OGM at 150
    t_first_ogm = parse_ogm_pcap(local_ogm_pcap, ogm_ms)
    if t_first_ogm:
        result["T_first_ogm_from_D"] = f"{t_first_ogm:.6f}"
    else:
        result["T_first_ogm_from_D"] = "NO_OGM"
        result["anomaly"] += "no_ogm_detected;"

    # Parse per-flow receiver logs
    # convergence_s = T_first_recv - T_first_ogm_from_D
    # Both timestamps are on node 150's clock for hop2 (reliable).
    # For hop3/hop4, T_first_recv is on a different node's clock — approximate only.
    # Sanity check: if T_first_ogm is more than 60s before T_first_recv it is stale
    # (copied from a previous test session's pcap).
    CONVERGENCE_MAX_S = 60.0

    for flow in FLOWS:
        fl = flow["label"]
        parsed = parse_recv_log(local_recv_logs[fl])
        if parsed:
            t_first_recv = parsed["t_first_recv"]
            result[f"{fl}_t_first_recv"] = f"{t_first_recv:.6f}"
            result[f"{fl}_total_rejoin_s"] = f"{t_first_recv - t2:.3f}"
            result[f"{fl}_lost_pkts"] = str(parsed["lost_pkts"])
            if t_first_ogm and isinstance(t_first_ogm, float):
                conv = t_first_recv - t_first_ogm
                if abs(conv) > CONVERGENCE_MAX_S:
                    result[f"{fl}_convergence_s"] = "STALE_OGM"
                    result["anomaly"] += f"{fl}_stale_ogm({conv:.0f}s);"
                else:
                    result[f"{fl}_convergence_s"] = f"{conv:.3f}"
            else:
                result[f"{fl}_convergence_s"] = "NO_OGM_D"
        else:
            result[f"{fl}_t_first_recv"] = "TIMEOUT"
            result[f"{fl}_total_rejoin_s"] = "TIMEOUT"
            result[f"{fl}_convergence_s"] = "TIMEOUT"
            result[f"{fl}_lost_pkts"] = ""
            result["anomaly"] += f"{fl}_no_data;"

    full_cleanup()
    return result


# ── Main ──────────────────────────────────────────────────────────────────────


def main():
    parser = argparse.ArgumentParser(description="TC-1 Hop Count Impact Test")
    parser.add_argument("--quick", action="store_true",
                        help="Quick: 1 run, OGM=1000 only")
    parser.add_argument("--no-clear", dest="no_clear", action="store_true",
                        help="Skip clear_originator_tables (warm rejoin, stale routes)")
    parser.add_argument("--ogm", nargs="+", type=int,
                        help="OGM values to test (default: 1000 700 500 200)")
    parser.add_argument("--runs", type=int, default=None,
                        help="Runs per OGM (default: 10)")
    args = parser.parse_args()

    do_clear   = not args.no_clear
    mode_tag   = "no_clear" if args.no_clear else "clear"
    ogm_values = [1000] if args.quick else (args.ogm or OGM_VALUES)
    runs       = 1      if args.quick else (args.runs or RUNS)

    output_file = os.path.join(OUTPUT_DIR, f"tc1_hopcount_{mode_tag}_{TIMESTAMP}.csv")
    pcap_dir    = os.path.join(OUTPUT_DIR, f"tc1_hopcount_{mode_tag}_pcaps_{TIMESTAMP}")
    os.makedirs(pcap_dir, exist_ok=True)

    # Make output paths available to run_single_test via module-level names
    global PCAP_DIR, OUTPUT_FILE
    PCAP_DIR    = pcap_dir
    OUTPUT_FILE = output_file

    mode_desc = (
        "cold rejoin (clear_originator_tables on A+destinations)"
        if do_clear else
        "warm rejoin (stale routes kept, no clear_originator_tables)"
    )

    print("=" * 72)
    print("TC-1 Extended: Hop Count Impact on Rejoin Time — B-fail / D-takeover")
    print(f"Topology:  A(157) → B(156) → 150 → 154 → 153  [baseline]")
    print(f"           A(157) → D(11)  → 150 → 154 → 153  [after B blocked]")
    print(f"Flows:     hop2=157→150  hop3=157→154  hop4=157→153")
    print(f"Block:     B(156) wlan0 down at T1; D(11) comes online at T2")
    print(f"Mode:      {mode_desc}")
    print(f"OGM:       {ogm_values} ms")
    print(f"Runs:      {runs} per OGM")
    print(f"Probe:     {UDP_PROBE_INTERVAL_MS}ms UDP interval")
    print(f"Output:    {output_file}")
    print("=" * 72)

    log("Deploying UDP scripts...")
    deploy_udp_scripts()

    # Verify connectivity to all destinations
    log("Verifying A→{150,154,153} connectivity...")
    for flow in FLOWS:
        rc, _ = ssh(DRONES[NODE_A]["mgmt"],
                    f"ping -c2 -W3 {DRONES[flow['node']]['bat']}")
        if rc != 0:
            log(f"ERROR: A→{flow['node']} not reachable!")
            sys.exit(1)
        log(f"  A→{flow['node']} ({flow['label']}) OK")

    log(f"Traceroutes:\n{bat_traceroutes()}")

    fieldnames = [
        "mode", "ogm_ms", "run", "timestamp", "ogm_verified", "bat_tr_before",
        "probe_interval_ms", "T1_block", "T2_online", "T_first_ogm_from_D",
        "hop2_t_first_recv", "hop2_total_rejoin_s", "hop2_convergence_s", "hop2_lost_pkts",
        "hop3_t_first_recv", "hop3_total_rejoin_s", "hop3_convergence_s", "hop3_lost_pkts",
        "hop4_t_first_recv", "hop4_total_rejoin_s", "hop4_convergence_s", "hop4_lost_pkts",
        "anomaly",
    ]

    all_results = []

    for ogm_ms in ogm_values:
        print(f"\n{'=' * 72}")
        print(f"OGM = {ogm_ms} ms")
        print(f"{'=' * 72}")

        set_ogm(ogm_ms)
        time.sleep(2)
        log(f"OGM verified: {verify_ogm()}")

        for run in range(1, runs + 1):
            log(f"--- OGM={ogm_ms}ms  Run {run}/{runs} ---")
            try:
                result = run_single_test(ogm_ms, run, do_clear=do_clear)
            except Exception as e:
                log(f"  ERROR: {e}")
                result = {k: "" for k in fieldnames}
                result.update({"mode": mode_tag, "ogm_ms": ogm_ms, "run": run,
                               "anomaly": f"exception:{e}"})

            all_results.append(result)

            log(f"  ▶ hop2={result['hop2_total_rejoin_s']}s "
                f"hop3={result['hop3_total_rejoin_s']}s "
                f"hop4={result['hop4_total_rejoin_s']}s "
                f"(conv: hop2={result['hop2_convergence_s']}s "
                f"hop3={result['hop3_convergence_s']}s "
                f"hop4={result['hop4_convergence_s']}s)"
                + (f"  ⚠ {result['anomaly']}" if result.get("anomaly") else ""))

            with open(output_file, "w", newline="") as f:
                writer = csv.DictWriter(f, fieldnames=fieldnames)
                writer.writeheader()
                writer.writerows(all_results)

            log(f"  stabilizing ({STABILIZE_WAIT}s)...")
            time.sleep(STABILIZE_WAIT)

    log("Resetting OGM to 1000ms...")
    set_ogm(1000)

    # ── Summary ───────────────────────────────────────────────────────────────
    print(f"\n{'=' * 72}")
    print(f"SUMMARY  [{mode_tag}]  total_rejoin_s = T_first_recv - T2_online (D comes up)")
    print(f"{'=' * 72}")
    hdr = f"{'OGM(ms)':<9} {'hop2(s)':<12} {'hop3(s)':<12} {'hop4(s)':<12} {'n':<5}"
    print(hdr)
    print("-" * len(hdr))

    for ogm_ms in ogm_values:
        rows = [r for r in all_results if r["ogm_ms"] == ogm_ms]
        def avg(key):
            vals = [float(r[key]) for r in rows
                    if str(r.get(key, "")).replace(".", "").replace("-", "").isdigit()]
            return f"{sum(vals)/len(vals):.3f}" if vals else "N/A"
        n_valid = sum(1 for r in rows
                      if str(r.get("hop2_total_rejoin_s", "")).replace(".", "").isdigit())
        print(f"{ogm_ms:<9} {avg('hop2_total_rejoin_s'):<12} "
              f"{avg('hop3_total_rejoin_s'):<12} {avg('hop4_total_rejoin_s'):<12} "
              f"{n_valid:<5}")

    print()
    print(f"SUMMARY  [{mode_tag}]  convergence_s = T_first_recv - T_first_ogm_from_D at 150")
    print(f"{'=' * 72}")
    print(hdr)
    print("-" * len(hdr))

    for ogm_ms in ogm_values:
        rows = [r for r in all_results if r["ogm_ms"] == ogm_ms]
        def avg_conv(key):
            vals = [float(r[key]) for r in rows
                    if str(r.get(key, "")) not in ("NO_OGM", "TIMEOUT", "", "N/A")
                    and str(r.get(key, "")).replace(".", "").replace("-", "").isdigit()]
            return f"{sum(vals)/len(vals):.3f}" if vals else "N/A"
        n_valid = sum(1 for r in rows
                      if str(r.get("hop2_convergence_s", ""))
                      not in ("NO_OGM", "TIMEOUT", "", "N/A"))
        print(f"{ogm_ms:<9} {avg_conv('hop2_convergence_s'):<12} "
              f"{avg_conv('hop3_convergence_s'):<12} {avg_conv('hop4_convergence_s'):<12} "
              f"{n_valid:<5}")

    print(f"\nResults: {output_file}")
    print(f"Pcaps:   {pcap_dir}/")
    log("Done!")


if __name__ == "__main__":
    main()
