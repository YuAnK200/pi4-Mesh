#!/usr/bin/env python3
"""
Frame Loss Reanalysis with proper sequence wrap handling.
Splits sequence stream at wrap points, calculates loss per segment.
Outputs CSV for plotting.
"""

import subprocess
import sys
import os
import glob
import csv


def extract_sequences(pcap_file, rx_ip=None):
    """Extract RTP sequence numbers and timestamps from pcap, optionally filtering by dst IP."""
    display_filter = "rtp"
    if rx_ip:
        display_filter = f"rtp && ip.dst=={rx_ip}"

    result = subprocess.run(
        [
            "tshark",
            "-r",
            pcap_file,
            "-d",
            "udp.port==5000,rtp",
            "-Y",
            display_filter,
            "-T",
            "fields",
            "-e",
            "frame.time_relative",
            "-e",
            "rtp.seq",
            "-e",
            "rtp.timestamp",
        ],
        capture_output=True,
        text=True,
    )

    packets = []
    for line in result.stdout.strip().split("\n"):
        if not line:
            continue
        parts = line.split("\t")
        if len(parts) >= 3:
            try:
                t = float(parts[0])
                seq = int(parts[1])
                ts = int(parts[2])
                packets.append((t, seq, ts))
            except ValueError:
                continue
    return packets


def analyze_with_wrap_detection(packets):
    """
    Detect wraps by looking for large backward jumps in sequence.
    A wrap occurs when seq drops by > 60000 (near 65536).
    Split into segments and calculate loss per segment.
    """
    if len(packets) < 2:
        return None

    # Sort by arrival time to detect wrap points in order
    packets.sort(key=lambda x: x[0])

    # Detect wrap points
    segments = []
    current_start = 0

    for i in range(1, len(packets)):
        prev_seq = packets[i - 1][1]
        curr_seq = packets[i][1]
        jump = curr_seq - prev_seq

        # A wrap: sequence drops by more than 60000
        if jump < -60000:
            segments.append((current_start, i))
            current_start = i

    # Last segment
    segments.append((current_start, len(packets)))

    # Calculate loss per segment
    total_received = 0
    total_expected = 0
    total_lost = 0
    segment_results = []

    for seg_start, seg_end in segments:
        seg_seqs = [packets[i][1] for i in range(seg_start, seg_end)]
        seg_min = min(seg_seqs)
        seg_max = max(seg_seqs)
        seg_received = len(seg_seqs)
        seg_expected = seg_max - seg_min + 1
        seg_lost = max(0, seg_expected - seg_received)

        total_received += seg_received
        total_expected += seg_expected
        total_lost += seg_lost

        seg_loss_rate = (seg_lost / seg_expected * 100) if seg_expected > 0 else 0
        segment_results.append(
            {
                "min_seq": seg_min,
                "max_seq": seg_max,
                "received": seg_received,
                "expected": seg_expected,
                "lost": seg_lost,
                "loss_rate": seg_loss_rate,
            }
        )

    overall_loss = (total_lost / total_expected * 100) if total_expected > 0 else 0

    # Calculate jitter from timestamps
    ts_list = [(p[0], p[2]) for p in packets]
    jitter_values = []
    for i in range(1, len(ts_list)):
        dt = ts_list[i][0] - ts_list[i - 1][0]
        dts = (ts_list[i][1] - ts_list[i - 1][1]) / 90000.0
        jitter_values.append(abs(dt - dts) * 1000)

    avg_jitter = sum(jitter_values) / len(jitter_values) if jitter_values else 0
    max_jitter = max(jitter_values) if jitter_values else 0

    # Duration
    duration = packets[-1][0] - packets[0][0]

    return {
        "duration": duration,
        "total_received": total_received,
        "total_expected": total_expected,
        "total_lost": total_lost,
        "loss_rate": overall_loss,
        "segments": len(segments),
        "segment_details": segment_results,
        "avg_jitter_ms": avg_jitter,
        "max_jitter_ms": max_jitter,
    }


def analyze_pcap(pcap_file, rx_ip=None):
    """Analyze a single pcap file."""
    basename = os.path.basename(pcap_file)
    packets = extract_sequences(pcap_file, rx_ip=rx_ip)

    if not packets:
        print(f"  {basename}: No RTP packets found")
        return None

    result = analyze_with_wrap_detection(packets)
    if result:
        result["file"] = basename
        wrap_str = (
            f", {result['segments']} segment(s)" if result["segments"] > 1 else ""
        )
        print(
            f"  {basename}: "
            f"{result['total_received']} pkts, "
            f"loss={result['loss_rate']:.4f}%, "
            f"jitter_avg={result['avg_jitter_ms']:.2f}ms, "
            f"jitter_max={result['max_jitter_ms']:.2f}ms"
            f"{wrap_str}"
        )
    return result


def analyze_directory(dir_path, output_csv=None, rx_ip=None):
    """Analyze all pcap files in a directory."""
    pcap_files = sorted(glob.glob(f"{dir_path}/video_r*.pcap"))
    if not pcap_files:
        print(f"No pcap files found in {dir_path}")
        return []

    ip_str = f" (filter: ip.dst=={rx_ip})" if rx_ip else ""
    print(f"\n{'=' * 60}")
    print(f"Analyzing: {dir_path}{ip_str}")
    print(f"Found {len(pcap_files)} pcap files")
    print(f"{'=' * 60}")

    results = []
    for pcap in pcap_files:
        r = analyze_pcap(pcap, rx_ip=rx_ip)
        if r:
            # Extract round number from filename
            import re

            m = re.search(r"video_r(\d+)\.pcap", os.path.basename(pcap))
            r["round"] = int(m.group(1)) if m else 0
            results.append(r)

    if results:
        avg_loss = sum(r["loss_rate"] for r in results) / len(results)
        max_loss = max(r["loss_rate"] for r in results)
        avg_jitter = sum(r["avg_jitter_ms"] for r in results) / len(results)
        max_jitter = max(r["max_jitter_ms"] for r in results)
        total_recv = sum(r["total_received"] for r in results)

        print(f"\n--- Summary ---")
        print(f"  Rounds: {len(results)}")
        print(f"  Avg loss rate: {avg_loss:.4f}%")
        print(f"  Max loss rate: {max_loss:.4f}%")
        print(f"  Avg jitter: {avg_jitter:.2f} ms")
        print(f"  Max jitter: {max_jitter:.2f} ms")
        print(f"  Total packets received: {total_recv}")

        if output_csv:
            with open(output_csv, "w", newline="") as f:
                writer = csv.writer(f)
                writer.writerow(
                    [
                        "round",
                        "packets_received",
                        "packets_expected",
                        "packets_lost",
                        "loss_rate_pct",
                        "duration_sec",
                        "segments",
                        "avg_jitter_ms",
                        "max_jitter_ms",
                    ]
                )
                for r in results:
                    writer.writerow(
                        [
                            r["round"],
                            r["total_received"],
                            r["total_expected"],
                            r["total_lost"],
                            f"{r['loss_rate']:.4f}",
                            f"{r['duration']:.2f}",
                            r["segments"],
                            f"{r['avg_jitter_ms']:.2f}",
                            f"{r['max_jitter_ms']:.2f}",
                        ]
                    )
            print(f"  CSV saved to: {output_csv}")

    return results


if __name__ == "__main__":
    results_base = os.path.join(os.path.dirname(os.path.abspath(__file__)), "results")

    dirs = [
        ("frame_loss_ethernet", "ethernet", "10.0.0.11"),
        ("frame_loss_mesh_1hop", "mesh_1hop", "10.0.0.11"),
        ("frame_loss_mesh_2hop", "mesh_2hop", "10.0.0.16"),
        ("frame_loss_mesh_3hop", "mesh_3hop", "10.0.0.5"),
        ("frame_loss_mesh_4hop", "mesh_4hop", "10.0.0.10"),
    ]

    all_results = {}

    for dirname, label, rx_ip in dirs:
        dir_path = os.path.join(results_base, dirname)
        if os.path.isdir(dir_path):
            csv_path = os.path.join(dir_path, "frame_loss_reanalysis.csv")
            results = analyze_directory(dir_path, output_csv=csv_path, rx_ip=rx_ip)
            all_results[label] = results
        else:
            print(f"\nDirectory not found: {dir_path}")

    # Generate master summary CSV
    summary_csv = os.path.join(results_base, "frame_loss_summary_all.csv")
    with open(summary_csv, "w", newline="") as f:
        writer = csv.writer(f)
        writer.writerow(
            [
                "topology",
                "hops",
                "round",
                "packets_received",
                "packets_expected",
                "packets_lost",
                "loss_rate_pct",
                "duration_sec",
                "avg_jitter_ms",
                "max_jitter_ms",
            ]
        )
        hop_map = {
            "ethernet": 0,
            "mesh_1hop": 1,
            "mesh_2hop": 2,
            "mesh_3hop": 3,
            "mesh_4hop": 4,
        }
        for label, results in all_results.items():
            hops = hop_map.get(label, -1)
            for r in results:
                writer.writerow(
                    [
                        label,
                        hops,
                        r["round"],
                        r["total_received"],
                        r["total_expected"],
                        r["total_lost"],
                        f"{r['loss_rate']:.4f}",
                        f"{r['duration']:.2f}",
                        f"{r['avg_jitter_ms']:.2f}",
                        f"{r['max_jitter_ms']:.2f}",
                    ]
                )

    print(f"\n{'=' * 60}")
    print(f"Master summary saved to: {summary_csv}")

    # Print final summary table
    print(f"\n{'=' * 60}")
    print("FINAL SUMMARY TABLE")
    print(f"{'=' * 60}")
    print(
        f"{'Topology':<15} {'Hops':>4} {'Avg Loss%':>10} {'Max Loss%':>10} "
        f"{'Avg Jitter':>10} {'Max Jitter':>10} {'Avg Pkts':>10}"
    )
    print("-" * 75)
    for label, results in all_results.items():
        if not results:
            continue
        hops = hop_map.get(label, -1)
        avg_loss = sum(r["loss_rate"] for r in results) / len(results)
        max_loss = max(r["loss_rate"] for r in results)
        avg_jit = sum(r["avg_jitter_ms"] for r in results) / len(results)
        max_jit = max(r["max_jitter_ms"] for r in results)
        avg_pkts = sum(r["total_received"] for r in results) / len(results)
        print(
            f"{label:<15} {hops:>4} {avg_loss:>9.4f}% {max_loss:>9.4f}% "
            f"{avg_jit:>9.2f}ms {max_jit:>9.2f}ms {avg_pkts:>10.0f}"
        )
