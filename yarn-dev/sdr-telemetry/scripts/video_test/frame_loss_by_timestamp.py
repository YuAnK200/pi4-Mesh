#!/usr/bin/env python3
"""
Frame Loss Analysis using RTP timestamp
RTP timestamp increases at clock rate (90000 Hz for video)
No wrapping issues like sequence numbers
"""

import subprocess
import sys
import os


def analyze_pcap(pcap_file):
    if not os.path.exists(pcap_file):
        print(f"File not found: {pcap_file}")
        return None

    # Get RTP info with timestamp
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
            "rtp.timestamp",
            "-e",
            "rtp.seq",
        ],
        capture_output=True,
        text=True,
    )

    timestamps = []
    seqs = []
    times = []

    for line in result.stdout.strip().split("\n"):
        if not line:
            continue
        parts = line.split("\t")
        if len(parts) >= 3:
            try:
                time = float(parts[0])
                ts = int(parts[1])
                seq = int(parts[2])
                timestamps.append(ts)
                seqs.append(seq)
                times.append(time)
            except:
                continue

    if not timestamps:
        print(f"\n=== {os.path.basename(pcap_file)} ===")
        print("No RTP packets found")
        return None

    # Analyze based on timestamps
    # RTP timestamp units: 1/90000 seconds
    # For 30fps, timestamp increments by 3000 per frame

    timestamps_sorted = sorted(set(timestamps))
    min_ts = min(timestamps_sorted)
    max_ts = max(timestamps_sorted)

    # Expected frames = (max_ts - min_ts) / 3000 (for 30fps)
    # But we can use the actual packet count
    total_packets = len(timestamps)

    # Calculate expected packets based on duration
    duration = max(times) - min(times)
    expected_packets_30fps = duration * 30

    # Loss = expected - received
    # Using actual packet count vs expected based on time
    loss_packets = expected_packets_30fps - total_packets
    loss_rate = (
        (loss_packets / expected_packets_30fps) * 100
        if expected_packets_30fps > 0
        else 0
    )

    print(f"\n=== {os.path.basename(pcap_file)} ===")
    print(f"  Duration: {duration:.2f}s")
    print(f"  Expected @30fps: {expected_packets_30fps:.0f}")
    print(f"  Received packets: {total_packets}")
    print(f"  Lost packets: {loss_packets:.0f}")
    print(f"  Loss rate: {loss_rate:.2f}%")

    # Sequence analysis (without wrap detection)
    seq_sorted = sorted(seqs)
    seq_gaps = []
    for i in range(1, len(seq_sorted)):
        gap = seq_sorted[i] - seq_sorted[i - 1]
        if gap > 1 and gap < 1000:  # Normal gaps (not wrap)
            seq_gaps.append(gap)

    if seq_gaps:
        avg_gap = sum(seq_gaps) / len(seq_gaps)
        print(f"  Avg seq gap: {avg_gap:.2f}")

    # Jitter
    if len(times) > 1:
        time_diffs = [(times[i] - times[i - 1]) * 1000 for i in range(1, len(times))]
        avg_jitter = sum(time_diffs) / len(time_diffs) if time_diffs else 0
        max_jitter = max(time_diffs) if time_diffs else 0
        print(f"  Avg jitter: {avg_jitter:.2f} ms")
        print(f"  Max jitter: {max_jitter:.2f} ms")

    return {
        "duration": duration,
        "expected": expected_packets_30fps,
        "received": total_packets,
        "lost": loss_packets,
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
    print(f"{'=' * 60}")

    results = []

    for pcap in pcap_files:
        result = analyze_pcap(pcap)
        if result:
            results.append(result)

    if results:
        avg_loss = sum(r["loss_rate"] for r in results) / len(results)
        max_loss = max(r["loss_rate"] for r in results)

        print(f"\n=== Summary ===")
        print(f"  Average loss rate: {avg_loss:.2f}%")
        print(f"  Max loss rate: {max_loss:.2f}%")

        print(f"\n=== Per Round ===")
        for i, r in enumerate(results, 1):
            print(
                f"  Round {i}: {r['loss_rate']:.2f}% ({r['received']:.0f}/{r['expected']:.0f})"
            )


if __name__ == "__main__":
    if len(sys.argv) < 2:
        print("Usage: python3 frame_loss_by_timestamp.py <pcap_file_or_directory>")
        sys.exit(1)

    path = sys.argv[1]

    if os.path.isdir(path):
        analyze_directory(path)
    elif os.path.isfile(path):
        analyze_pcap(path)
    else:
        print(f"Path not found: {path}")
