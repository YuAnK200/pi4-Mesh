#!/usr/bin/env python3
"""
Frame Loss Analysis - Parse from tshark -x output
"""

import subprocess
import sys
import os
import re
from collections import defaultdict

def analyze_pcap(pcap_file):
    if not os.path.exists(pcap_file):
        print(f"File not found: {pcap_file}")
        return None
    
    # Use tshark -x to get full packet hex
    result = subprocess.run(
        ['tshark', '-r', pcap_file, '-Y', 'udp.port==5000', '-x'],
        capture_output=True, text=True
    )
    
    seq_by_src = []
    times = []
    
    # Parse tshark -x output
    current_time = None
    lines = result.stdout.split('\n')
    
    i = 0
    while i < len(lines):
        line = lines[i].strip()
        
        # Look for frame time
        if 'frame.time_relative' in line:
            parts = line.split()
            if parts:
                try:
                    current_time = float(parts[-1])
                except:
                    pass
        
        # Look for UDP payload data
        # Format: "0010  45 00 00 2a ..." - hex data after UDP header
        if ' 80 60' in line or '80 60' in line:
            # Found potential RTP packet
            if current_time is not None:
                # Extract hex data from current and next few lines
                hex_data = ""
                for j in range(i, min(i+5, len(lines))):
                    parts = lines[j].split()
                    if len(parts) > 1:
                        # Get hex after the offset
                        hex_part = ' '.join(parts[1:])
                        hex_data += hex_part.replace(' ', '')
                
                # Find RTP sequence number in the hex
                # UDP header = 8 bytes = 16 hex chars
                # RTP seq is at offset 2-3 (after version + PT)
                # Looking for pattern: 80 60 XX XX ...
                
                # Find "8060" in the hex
                idx = hex_data.find('8060')
                if idx >= 0 and len(hex_data) >= idx + 20:
                    # Extract sequence number (bytes at offset +2 and +3 from 8060)
                    seq_hex = hex_data[idx+4:idx+8]
                    try:
                        seq = int(seq_hex, 16)
                        seq_by_src.append(seq)
                        times.append(current_time)
                    except:
                        pass
        
        i += 1
    
    if not seq_by_src:
        print(f"\n=== {os.path.basename(pcap_file)} ===")
        print("No RTP packets found")
        return None
    
    seqs = sorted(seq_by_src)
    expected = set(range(min(seqs), max(seqs) + 1))
    received = set(seqs)
    lost = expected - received
    
    loss_rate = (len(lost) / len(expected)) * 100 if expected else 0
    
    print(f"\n=== {os.path.basename(pcap_file)} ===")
    print(f"  Sequence range: {min(seqs)} - {max(seqs)}")
    print(f"  Total packets: {len(seqs)}")
    print(f"  Expected: {len(expected)}")
    print(f"  Lost packets: {len(lost)}")
    print(f"  Loss rate: {loss_rate:.2f}%")
    
    if lost:
        lost_sorted = sorted(lost)
        ranges = []
        start = lost_sorted[0]
        end = lost_sorted[0]
        for s in lost_sorted[1:]:
            if s == end + 1:
                end = s
            else:
                ranges.append((start, end))
                start = s
                end = s
        ranges.append((start, end))
        
        print(f"  Lost ranges: {len(ranges)}")
        if len(ranges) <= 10:
            print(f"  Ranges: {ranges}")
        else:
            print(f"  First 5: {ranges[:5]}")
            print(f"  Last 5: {ranges[-5:]}")
    
    # Calculate jitter from arrival times
    if len(times) > 1:
        time_diffs = []
        for i in range(1, len(times)):
            diff = times[i] - times[i-1]
            time_diffs.append(diff * 1000)  # ms
        
        avg_diff = sum(time_diffs) / len(time_diffs)
        max_diff = max(time_diffs)
        
        print(f"  Avg frame interval: {avg_diff:.2f} ms")
        print(f"  Max frame interval: {max_diff:.2f} ms")
    
    return {
        'seqs': seqs,
        'lost': lost,
        'loss_rate': loss_rate
    }

def analyze_directory(dir_path):
    import glob
    
    pcap_files = sorted(glob.glob(f"{dir_path}/video_r*.pcap"))
    
    if not pcap_files:
        print(f"No pcap files found in {dir_path}")
        return
    
    print(f"\n{'='*60}")
    print(f"Analyzing: {dir_path}")
    print(f"Found {len(pcap_files)} pcap files")
    print(f"{'='*60}")
    
    total_loss = []
    
    for pcap in pcap_files:
        result = analyze_pcap(pcap)
        if result:
            total_loss.append(result['loss_rate'])
    
    if total_loss:
        print(f"\n=== Summary ===")
        print(f"  Average loss rate: {sum(total_loss)/len(total_loss):.2f}%")
        print(f"  Max loss rate: {max(total_loss):.2f}%")

if __name__ == '__main__':
    if len(sys.argv) < 2:
        print("Usage: python3 frame_loss_analysis3.py <pcap_file_or_directory>")
        sys.exit(1)
    
    path = sys.argv[1]
    
    if os.path.isdir(path):
        analyze_directory(path)
    elif os.path.isfile(path):
        analyze_pcap(path)
    else:
        print(f"Path not found: {path}")
