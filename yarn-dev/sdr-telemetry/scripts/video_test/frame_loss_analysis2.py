#!/usr/bin/env python3
"""
Frame Loss Analysis - Manual RTP parsing
"""

import subprocess
import sys
import os
import struct
from collections import defaultdict

def analyze_pcap(pcap_file):
    if not os.path.exists(pcap_file):
        print(f"File not found: {pcap_file}")
        return None
    
    # Use tshark to extract raw packet data
    result = subprocess.run(
        ['tshark', '-r', pcap_file, '-Y', 'udp.port==5000', '-T', 'fields', 
         '-e', 'frame.time_relative', '-e', 'data'],
        capture_output=True, text=True
    )
    
    seq_by_src = defaultdict(list)
    times_by_src = defaultdict(list)
    
    for line in result.stdout.strip().split('\n'):
        if not line:
            continue
        parts = line.split('\t')
        if len(parts) < 2:
            continue
        
        try:
            time = float(parts[0])
            data_hex = parts[1]
            
            # Parse RTP header (skip UDP header - 8 bytes)
            # UDP: src_port(2) + dst_port(2) + length(2) + checksum(2) = 8 bytes
            # RTP: V(2 bits) + P(1 bit) + X(1 bit) + CC(4 bits) = 1 byte
            #      M(1 bit) + PT(7 bits) = 1 byte
            #      Sequence number = 2 bytes
            #      Timestamp = 4 bytes
            #      SSRC = 4 bytes
            
            data_bytes = bytes.fromhex(data_hex)
            
            # Check if it looks like RTP (version = 2)
            if len(data_bytes) < 12:
                continue
            
            rtp_header = data_bytes[8:20]  # Skip UDP, get RTP header
            
            # Check RTP version (bits 14-15 of first byte, should be 2)
            version = (rtp_header[0] >> 6) & 0x03
            if version != 2:
                continue
            
            # Extract sequence number (bytes 2-3)
            seq = struct.unpack('!H', rtp_header[2:4])[0]
            
            # Extract timestamp (bytes 4-7)
            timestamp = struct.unpack('!I', rtp_header[4:8])[0]
            
            seq_by_src['all'].append(seq)
            times_by_src['all'].append((time, timestamp, seq))
            
        except Exception as e:
            continue
    
    if not seq_by_src.get('all'):
        print(f"\n=== {os.path.basename(pcap_file)} ===")
        print("No RTP packets found")
        return None
    
    seqs = sorted(seq_by_src['all'])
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
    
    # Calculate jitter
    times = sorted(times_by_src['all'])
    if len(times) > 1:
        jitter_values = []
        for i in range(1, len(times)):
            time_diff = times[i][0] - times[i-1][0]
            # RTP timestamp units: 90kHz for video
            ts_diff = (times[i][1] - times[i-1][1]) / 90000.0
            jitter_values.append(abs(time_diff - ts_diff) * 1000)  # ms
        
        avg_jitter = sum(jitter_values) / len(jitter_values) if jitter_values else 0
        max_jitter = max(jitter_values) if jitter_values else 0
        
        print(f"  Avg jitter: {avg_jitter:.2f} ms")
        print(f"  Max jitter: {max_jitter:.2f} ms")
    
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
        print("Usage: python3 frame_loss_analysis2.py <pcap_file_or_directory>")
        sys.exit(1)
    
    path = sys.argv[1]
    
    if os.path.isdir(path):
        analyze_directory(path)
    elif os.path.isfile(path):
        analyze_pcap(path)
    else:
        print(f"Path not found: {path}")
