#!/usr/bin/env python3
"""
Frame Loss Analysis from pcap files
Analyzes RTP packet loss using sequence numbers
Handles RTP sequence number wrapping (65536 -> 0)
"""

import subprocess
import sys
import os
from collections import defaultdict


def analyze_pcap(pcap_file):
    if not os.path.exists(pcap_file):
        print(f"File not found: {pcap_file}")
        return None

    # Force RTP parsing on port 5000
    result = subprocess.run(
        [
            "tshark",
            "-r",
            pcap_file,
            "-d",
            "udp.port==5000,rtp",
            "-Y",
            "rtp",
            "-T",
            "fields",
            "-e",
            "frame.time_relative",
            "-e",
            "rtp.seq",
        ],
        capture_output=True,
        text=True,
    )

    seqs = []
    times = []

    for line in result.stdout.strip().split("\n"):
        if not line:
            continue
        parts = line.split("\t")
        if len(parts) >= 2:
            try:
                time = float(parts[0])
                seq = int(parts[1])
                seqs.append((seq, time))
            except:
                continue

    if not seqs:
        print(f"\n=== {os.path.basename(pcap_file)} ===")
        print("No RTP packets found")
        return None

    # Sort by sequence number
    seqs.sort(key=lambda x: x[0])

    # Simple approach: calculate expected based on first and last sequence
    # If there's wrapping, count each wrap as expected packets
    first_seq = seqs[0][0]
    last_seq = seqs[-1][0]

    # Count how many times sequence wraps around
    wraps = 0
    if last_seq < first_seq:
        # Wrapped around
        wraps = 1

    # Total expected = packets received + gaps + wraps
    # But we don't know the actual gaps, so let's assume:
    # If there's wrapping, we expect 65536 per cycle
    # If no wrapping, we expect (last_seq - first_seq + 1)

    if wraps > 0:
        # Wrapped - we expect packets in [first_seq, 65535] and [0, last_seq]
        expected_high = 65536 - first_seq
        expected_low = last_seq + 1
        total_expected = expected_high + expected_low
    else:
        total_expected = last_seq - first_seq + 1

    total_received = len(seqs)
    total_lost = total_expected - total_received

    # Handle negative loss (more packets than expected - shouldn't happen but safety check)
    if total_lost < 0:
        total_lost = 0

    loss_rate = (total_lost / total_expected) * 100 if total_expected else 0

    print(f"\n=== {os.path.basename(pcap_file)} ===")
    print(f"  First seq: {first_seq}, Last seq: {last_seq}")
    print(f"  Total packets: {total_received}")
    print(f"  Total expected: {total_expected}")
    print(f"  Lost packets: {total_lost}")
    print(f"  Loss rate: {loss_rate:.4f}%")

    # Calculate jitter from arrival times
    times = [t for s, t in seqs]
    if len(times) > 1:
        time_diffs = []
        for i in range(1, len(times)):
            diff = times[i] - times[i - 1]
            time_diffs.append(diff * 1000)  # ms

        if time_diffs:
            avg_diff = sum(time_diffs) / len(time_diffs)
            max_diff = max(time_diffs)
            print(f"  Avg frame interval: {avg_diff:.2f} ms")
            print(f"  Max frame interval: {max_diff:.2f} ms")

    return {
        "first_seq": first_seq,
        "last_seq": last_seq,
        "wraps": wraps,
        "total_received": total_received,
        "total_expected": total_expected,
        "total_lost": total_lost,
        "loss_rate": loss_rate,
    }


def analyze_directory(dir_path):
    import glob

    pcap_files = sorted(glob.glob(f"{dir_path}/video_r*.pcap"))

    if not pcap_files:
        print(f"No pcap files found in {dir_path}")
        return

    print(f"\n{'=' * 60}")
    print(f"Analyzing: {dir_path}")
    print(f"Found {len(pcap_files)} pcap files")
    print(f"{'=' * 60}")

    results = []

    for pcap in pcap_files:
        result = analyze_pcap(pcap)
        if result:
            results.append(result)

    if results:
        # Filter out rounds with wrapping (they have false high loss)
        # Real loss should be consistent
        non_wrap_results = [r for r in results if r["wraps"] == 0]

        if non_wrap_results:
            avg_loss = sum(r["loss_rate"] for r in non_wrap_results) / len(
                non_wrap_results
            )
            max_loss = max(r["loss_rate"] for r in non_wrap_results)
            print(f"\n=== Summary (no wrap) ===")
            print(f"  Rounds without wrap: {len(non_wrap_results)}/{len(results)}")
            print(f"  Average loss rate: {avg_loss:.4f}%")
            print(f"  Max loss rate: {max_loss:.4f}%")
        else:
            print(f"\n=== Summary (all wrapped) ===")
            print(f"  All rounds wrapped - loss calculation may be inaccurate")

        # Per-round breakdown
        print(f"\n=== Per Round ===")
        for i, r in enumerate(results, 1):
            wrap_str = " (wrapped)" if r["wraps"] else ""
            print(f"  Round {i}: {r['loss_rate']:.4f}%{wrap_str}")


if __name__ == "__main__":
    if len(sys.argv) < 2:
        print("Usage: python3 frame_loss_analysis.py <pcap_file_or_directory>")
        print("Example: python3 frame_loss_analysis.py /path/to/results/")
        sys.exit(1)

    path = sys.argv[1]

    if os.path.isdir(path):
        analyze_directory(path)
    elif os.path.isfile(path):
        analyze_pcap(path)
    else:
        print(f"Path not found: {path}")
