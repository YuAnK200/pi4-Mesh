#!/usr/bin/env python3
"""TC-1 Relay Node Rejoin Test - v3 with stop/start + tcpdump monitoring."""

import subprocess
import time
import csv
import os
from datetime import datetime

DRONES = {
    "drone-15": {"mgmt": "10.101.129.15", "bat": "10.0.0.15"},
    "drone-11": {"mgmt": "10.101.129.11", "bat": "10.0.0.11"},
    "drone-16": {"mgmt": "10.101.129.16", "bat": "10.0.0.16"},
}
OGM_VALUES = [200, 500, 700, 1000]
RUNS = 10
OUTPUT_DIR = os.path.dirname(os.path.abspath(__file__))
OUTPUT_FILE = os.path.join(OUTPUT_DIR, "tc1_raw_data_v3.csv")
PCAP_DIR = os.path.join(OUTPUT_DIR, "pcaps")


def ssh(mgmt_ip, cmd, timeout=30):
    r = subprocess.run(
        [
            "ssh",
            "-o",
            "ConnectTimeout=5",
            "-o",
            "StrictHostKeyChecking=no",
            mgmt_ip,
            cmd,
        ],
        capture_output=True,
        text=True,
        timeout=timeout,
    )
    return r.returncode, r.stdout + r.stderr


def set_ogm(ogm_ms):
    for info in DRONES.values():
        ssh(info["mgmt"], f"sudo batctl it {ogm_ms}")


def verify_ogm():
    vals = {}
    for name, info in DRONES.items():
        _, out = ssh(info["mgmt"], "sudo batctl it")
        vals[name] = out.strip()
    return vals


def bat_traceroute(src_mgmt, dst_bat):
    _, out = ssh(src_mgmt, f"sudo batctl tr {dst_bat}", timeout=10)
    return out.strip()


def full_cleanup():
    for info in DRONES.values():
        ssh(
            info["mgmt"],
            "sudo pkill -9 iperf3 2>/dev/null; "
            "pkill -9 ping 2>/dev/null; "
            "pkill -9 iperf3 2>/dev/null; "
            "sudo pkill -9 tcpdump 2>/dev/null; "
            "rm -f /tmp/ping_tc1_*.log /tmp/iperf_tc1_*.log",
        )
    time.sleep(2)


def get_first_ping_after(ping_log, t_after):
    _, out = ssh(DRONES["drone-15"]["mgmt"], f"grep 'bytes from' {ping_log}")
    for line in out.strip().split("\n"):
        if "bytes from" not in line:
            continue
        try:
            ts = float(line.split("]")[0].strip("["))
            if ts > t_after:
                return ts
        except (ValueError, IndexError):
            continue
    return None


def start_tcpdump(ogm_ms, run_num):
    """Start tcpdump on drone-15: bat0 for ICMP/ARP, wlan0 for batman OGM."""
    pcap_bat0 = f"/tmp/tc1_{ogm_ms}_{run_num}_bat0.pcap"
    pcap_wlan0 = f"/tmp/tc1_{ogm_ms}_{run_num}_wlan0.pcap"
    # bat0: ARP + ICMP
    ssh(
        DRONES["drone-15"]["mgmt"],
        f"nohup sudo tcpdump -i bat0 -n -w {pcap_bat0} "
        f"'arp or icmp' "
        f"> /dev/null 2>&1 &",
    )
    # wlan0: batman OGM (ethertype 0x4305)
    ssh(
        DRONES["drone-15"]["mgmt"],
        f"nohup sudo tcpdump -i wlan0 -n -w {pcap_wlan0} "
        f"'ether proto 0x4305 or arp or icmp' "
        f"> /dev/null 2>&1 &",
    )
    return pcap_bat0, pcap_wlan0


def stop_tcpdump(pcap_files):
    """Stop tcpdump on drone-15 and copy pcaps locally."""
    ssh(
        DRONES["drone-15"]["mgmt"],
        "sudo pkill -2 tcpdump 2>/dev/null; sudo pkill -2 tcpdump 2>/dev/null",
    )
    time.sleep(1)
    os.makedirs(PCAP_DIR, exist_ok=True)
    local_files = []
    for pcap_file in pcap_files:
        local_file = os.path.join(PCAP_DIR, os.path.basename(pcap_file))
        subprocess.run(
            [
                "scp",
                "-o",
                "StrictHostKeyChecking=no",
                f"{DRONES['drone-15']['mgmt']}:{pcap_file}",
                local_file,
            ],
            capture_output=True,
            timeout=10,
        )
        local_files.append(local_file)
    return local_files


def run_single_test(ogm_ms, run_num):
    result = {
        "ogm_ms": ogm_ms,
        "run": run_num,
        "timestamp": datetime.now().isoformat(),
        "ogm_verified": "",
        "bat_tr_before": "",
        "T1_stop": "",
        "T2_start_cmd": "",
        "T_batman_up": "",
        "T3_ping_recovery": "",
        "recovery_s": "",
        "total_rejoin_s": "",
        "pcap_file": "",
    }

    # Full cleanup before each run
    full_cleanup()

    # Verify OGM
    result["ogm_verified"] = str(verify_ogm())

    # Bat traceroute before test
    result["bat_tr_before"] = bat_traceroute(
        DRONES["drone-15"]["mgmt"], DRONES["drone-16"]["bat"]
    )

    # Start tcpdump
    pcap_bat0, pcap_wlan0 = start_tcpdump(ogm_ms, run_num)
    time.sleep(0.5)

    # Start iperf server
    ssh(DRONES["drone-16"]["mgmt"], "iperf3 -s -D")
    time.sleep(0.5)

    # Start ping monitor
    ping_log = f"/tmp/ping_tc1_{ogm_ms}_{run_num}.log"
    ssh(
        DRONES["drone-15"]["mgmt"],
        f"nohup ping -D -O -i 0.5 -W 1 10.0.0.16 > {ping_log} 2>&1 &",
    )

    time.sleep(3)  # Baseline

    # Stop drone-11 (T1)
    t1 = time.time()
    ssh(
        DRONES["drone-11"]["mgmt"],
        "sudo /home/k200/scripts/batman_setup.sh stop",
        timeout=30,
    )
    result["T1_stop"] = f"{t1:.6f}"

    # Wait for disruption
    time.sleep(5)

    # Start drone-11 + set OGM (T2)
    t2_cmd = time.time()
    _, start_out = ssh(
        DRONES["drone-11"]["mgmt"],
        f"sudo /home/k200/scripts/batman_setup.sh start && sudo batctl it {ogm_ms}",
        timeout=30,
    )
    t_batman_up = time.time()
    result["T2_start_cmd"] = f"{t2_cmd:.6f}"
    result["T_batman_up"] = f"{t_batman_up:.6f}"

    # Wait and check ping recovery
    t3 = None
    for _ in range(30):
        time.sleep(1)
        t3 = get_first_ping_after(ping_log, t_batman_up)
        if t3 is not None:
            result["T3_ping_recovery"] = f"{t3:.6f}"
            break

    if t3 is not None:
        result["recovery_s"] = f"{t3 - t_batman_up:.2f}"
        result["total_rejoin_s"] = f"{t3 - t2_cmd:.2f}"
    else:
        result["recovery_s"] = "TIMEOUT"
        result["total_rejoin_s"] = "TIMEOUT"

    # Stop tcpdump and copy pcap
    local_pcaps = stop_tcpdump([pcap_bat0, pcap_wlan0])
    result["pcap_file"] = ";".join(local_pcaps)

    # Cleanup
    full_cleanup()

    return result


def main():
    os.makedirs(PCAP_DIR, exist_ok=True)
    all_results = []

    print(f"TC-1 Relay Node Rejoin Test v3 (stop/start + tcpdump)")
    print(f"Path: drone-15 → drone-11 → drone-16")
    print(f"OGM values: {OGM_VALUES}")
    print(f"Runs per OGM: {RUNS}")
    print(f"Output: {OUTPUT_FILE}")
    print(f"Pcaps: {PCAP_DIR}/")
    print("=" * 60)

    fieldnames = [
        "ogm_ms",
        "run",
        "timestamp",
        "ogm_verified",
        "bat_tr_before",
        "T1_stop",
        "T2_start_cmd",
        "T_batman_up",
        "T3_ping_recovery",
        "recovery_s",
        "total_rejoin_s",
        "pcap_file",
    ]

    for ogm in OGM_VALUES:
        print(f"\n{'=' * 60}")
        print(f"OGM = {ogm} ms")
        print(f"{'=' * 60}")

        set_ogm(ogm)
        time.sleep(2)
        verified = verify_ogm()
        print(f"  OGM verified: {verified}")

        tr = bat_traceroute(DRONES["drone-15"]["mgmt"], DRONES["drone-16"]["bat"])
        print(f"  Traceroute:")
        for line in tr.split("\n"):
            print(f"    {line}")

        for run in range(1, RUNS + 1):
            print(f"  Run {run}/{RUNS}...", end=" ", flush=True)
            result = run_single_test(ogm, run)
            all_results.append(result)
            rec = result["recovery_s"]
            total = result["total_rejoin_s"]
            print(f"recovery={rec}s  total={total}s")

            # Incremental CSV save
            with open(OUTPUT_FILE, "w", newline="") as f:
                writer = csv.DictWriter(f, fieldnames=fieldnames)
                writer.writeheader()
                writer.writerows(all_results)

    # Summary
    print(f"\n{'=' * 60}")
    print("SUMMARY")
    print(f"{'=' * 60}")
    print(f"{'OGM':<6} {'Batman Recovery (s)':<22} {'Total Rejoin (s)':<18} {'n'}")
    print("-" * 55)
    for ogm in OGM_VALUES:
        rec_vals = [
            float(r["recovery_s"])
            for r in all_results
            if r["ogm_ms"] == ogm and r["recovery_s"] not in ("TIMEOUT", "")
        ]
        total_vals = [
            float(r["total_rejoin_s"])
            for r in all_results
            if r["ogm_ms"] == ogm and r["total_rejoin_s"] not in ("TIMEOUT", "")
        ]
        if rec_vals:
            rec_avg = sum(rec_vals) / len(rec_vals)
            total_avg = sum(total_vals) / len(total_vals)
            print(f"{ogm:<6} {rec_avg:<22.2f} {total_avg:<18.2f} {len(rec_vals)}")
        else:
            print(f"{ogm:<6} {'N/A':<22} {'N/A':<18} 0")

    print(f"\nRaw data: {OUTPUT_FILE}")
    print(f"Pcaps:    {PCAP_DIR}/")


if __name__ == "__main__":
    main()
