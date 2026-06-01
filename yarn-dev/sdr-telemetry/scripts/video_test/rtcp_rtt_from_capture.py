#!/usr/bin/env python3
"""
RTCP RTT Calculator using tshark capture

Usage:
 1. Start capture on TX: sudo tshark -i any -w /tmp/rtcp.pcap 'port 5001'
 2. Run TX and RX pipelines
 3. Stop capture
 4. Run: python3 rtcp_rtt_from_capture.py <pcap_file> <tx_ip> <rx_ip> [output_csv]
 
Example:
 python3 rtcp_rtt_from_capture.py /tmp/rtcp.pcap 10.0.0.10 10.0.0.16 /tmp/rtcp_rtt.csv
"""

import subprocess
import sys
import csv
from datetime import datetime

def calculate_rtt(pcap_file, tx_ip, rx_ip, csv_file=None):
    print(f"Calculating RTT: TX={tx_ip}, RX={rx_ip}")
    
    result_rr = subprocess.run(
        ['sudo', 'tshark', '-r', pcap_file,
         '-Y', f'ip.src=={rx_ip} && rtcp.pt==201',
         '-T', 'fields', '-e', 'frame.time_relative', '-e', 'rtcp.ssrc.dlsr'],
        capture_output=True, text=True
    )
    
    result_sr = subprocess.run(
        ['sudo', 'tshark', '-r', pcap_file,
         '-Y', f'ip.src=={tx_ip} && rtcp.pt==200',
         '-T', 'fields', '-e', 'frame.time_relative'],
        capture_output=True, text=True
    )
    
    sr_times = [float(line.split('\t')[0]) for line in result_sr.stdout.strip().split('\n') if line]
    
    print("RTT Calculations:")
    print("="*60)
    
    rtt_data = []
    sample_num = 0
    
    for line in result_rr.stdout.strip().split('\n'):
        if not line:
            continue
        parts = line.split('\t')
        if len(parts) >= 2:
            rr_time = float(parts[0])
            dlsr = int(parts[1])
            dlsr_sec = dlsr / 65536.0
            
            sr_time = None
            for sr in sr_times:
                if sr < rr_time:
                    sr_time = sr
                else:
                    break
            
            if sr_time is not None:
                rtt = (rr_time - sr_time) - dlsr_sec
                rtt_ms = rtt * 1000
                sample_num += 1
                
                rtt_data.append({
                    'sample': sample_num,
                    'rr_time': rr_time,
                    'sr_time': sr_time,
                    'dlsr_sec': dlsr_sec,
                    'rtt_ms': rtt_ms
                })
                
                print(f"Sample {sample_num}: RR at {rr_time:.3f}s, SR at {sr_time:.3f}s, DLSR={dlsr_sec:.3f}s")
                print(f"  RTT = ({rr_time:.3f} - {sr_time:.3f}) - {dlsr_sec:.3f} = {rtt_ms:.2f}ms")
    
    print("="*60)
    
    if rtt_data:
        rtt_values = [d['rtt_ms'] for d in rtt_data]
        avg_rtt = sum(rtt_values) / len(rtt_values)
        min_rtt = min(rtt_values)
        max_rtt = max(rtt_values)
        
        print(f"Average RTT: {avg_rtt:.2f}ms")
        print(f"Min RTT: {min_rtt:.2f}ms")
        print(f"Max RTT: {max_rtt:.2f}ms")
        print(f"Sample count: {len(rtt_values)}")
        
        if csv_file:
            with open(csv_file, 'w', newline='') as f:
                writer = csv.writer(f)
                writer.writerow(['sample', 'rr_time_sec', 'sr_time_sec', 'dlsr_sec', 'rtt_ms', 'tx_ip', 'rx_ip', 'timestamp'])
                for d in rtt_data:
                    writer.writerow([d['sample'], d['rr_time'], d['sr_time'], d['dlsr_sec'], d['rtt_ms'], tx_ip, rx_ip, datetime.now().isoformat()])
            print(f"CSV saved: {csv_file}")
        
        return avg_rtt, min_rtt, max_rtt, len(rtt_values)
    else:
        print("No RTT data found!")
        return None, None, None, 0

if __name__ == '__main__':
    if len(sys.argv) < 4:
        print("Usage: python3 rtcp_rtt_from_capture.py <pcap_file> <tx_ip> <rx_ip> [output_csv]")
        print("Example: python3 rtcp_rtt_from_capture.py /tmp/rtcp.pcap 10.0.0.10 10.0.0.16 /tmp/rtcp_rtt.csv")
        sys.exit(1)
    
    pcap_file = sys.argv[1]
    tx_ip = sys.argv[2]
    rx_ip = sys.argv[3]
    csv_file = sys.argv[4] if len(sys.argv) > 4 else None
    
    calculate_rtt(pcap_file, tx_ip, rx_ip, csv_file)
