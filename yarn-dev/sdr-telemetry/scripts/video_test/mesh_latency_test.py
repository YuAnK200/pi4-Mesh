#!/usr/bin/env python3
"""
Multi-hop mesh latency test
Tests latency from drone-15 to various hops in the mesh topology:
- 1 hop: 15 -> 11
- 2 hops: 15 -> 11 -> 16  
- 3 hops: 15 -> 11 -> 16 -> 5
- 4 hops: 15 -> 11 -> 16 -> 5 -> 10
"""

import socket
import time
import struct
import sys
import subprocess
import os

NODES = {
    '15': {'eth0': '10.101.129.15', 'bat0': '10.0.0.15'},
    '11': {'eth0': '10.101.129.11', 'bat0': '10.0.0.11'},
    '16': {'eth0': '10.101.129.16', 'bat0': '10.0.0.16'},
    '5':  {'eth0': '10.101.129.5',  'bat0': '10.0.0.5'},
    '10': {'eth0': '10.101.129.10', 'bat0': '10.0.0.10'},
}

PORT = 9000

def start_echo_server(node_id):
    """Start echo server on target node"""
    ip = NODES[node_id]['bat0']
    cmd = f"ssh {ip} 'nohup python3 -c \\"import socket;s=socket.socket(socket.AF_INET,socket.SOCK_DGRAM);s.setsockopt(socket.SOL_SOCKET,socket.SO_REUSEADDR,1);s.bind((chr(48)+chr(46)+chr(48)+chr(46)+chr(48)+chr(46)+chr(48),{PORT}));print(chr(108)+chr(105)+chr(115)+chr(116)+chr(101)+chr(110)+chr(105)+chr(110)+chr(103));[s.sendto(s.recvfrom(1024)[0],s.recvfrom(1024)[1])]' > /tmp/echo_{node_id}.log 2>&1 &'"
    subprocess.run(cmd, shell=True, capture_output=True)
    time.sleep(0.5)

def stop_echo_server(node_id):
    """Stop echo server on target node"""
    ip = NODES[node_id]['bat0']
    subprocess.run(f"ssh {ip} 'pkill -f socket.*{PORT}'", shell=True, capture_output=True)

def test_latency(src_node, dst_node, samples=30):
    """Test UDP latency from src to dst"""
    src_ip = NODES[src_node]['bat0']
    dst_ip = NODES[dst_node]['bat0']
    
    latencies = []
    
    for i in range(samples):
        try:
            sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
            sock.settimeout(3)
            
            ts = time.time()
            msg = struct.pack('!d', ts)
            sock.sendto(msg, (dst_ip, PORT))
            
            data, addr = sock.recvfrom(1024)
            recv_ts = time.time()
            sent_ts = struct.unpack('!d', data)[0]
            
            latency = (recv_ts - sent_ts) * 1000
            latencies.append(latency)
            print(f"  {i}: {latency:.2f} ms")
            
            sock.close()
        except socket.timeout:
            print(f"  {i}: timeout")
        except Exception as e:
            print(f"  {i}: error - {e}")
        
        time.sleep(1)
    
    if latencies:
        avg = sum(latencies) / len(latencies)
        print(f"  Avg: {avg:.2f} ms, Min: {min(latencies):.2f} ms, Max: {max(latencies):.2f} ms")
        return avg, min(latencies), max(latencies)
    return None, None, None

def main():
    src = '15'
    targets = [
        ('11', '1 hop: 15 -> 11'),
        ('16', '2 hops: 15 -> 11 -> 16'),
        ('5', '3 hops: 15 -> 11 -> 16 -> 5'),
        ('10', '4 hops: 15 -> 11 -> 16 -> 5 -> 10'),
    ]
    
    results = []
    
    print(f"=== Multi-hop Mesh Latency Test ===")
    print(f"Source: drone-{src} ({NODES[src]['bat0']})")
    print(f"Testing to: {[t[0] for t in targets]}")
    print()
    
    for target_node, description in targets:
        print(f"\n--- {description} ---")
        print(f"Target: drone-{target_node} ({NODES[target_node]['bat0']})")
        
        start_echo_server(target_node)
        time.sleep(1)
        
        avg, min_lat, max_lat = test_latency(src, target_node, samples=20)
        
        stop_echo_server(target_node)
        
        if avg:
            results.append({
                'hops': description.split()[0],
                'path': description.split(': ')[1],
                'avg': avg,
                'min': min_lat,
                'max': max_lat
            })
    
    print("\n" + "="*50)
    print("=== SUMMARY ===")
    print("="*50)
    print(f"{'Hops':<8} {'Path':<30} {'Avg (ms)':<10} {'Min':<10} {'Max':<10}")
    print("-"*50)
    for r in results:
        print(f"{r['hops']:<8} {r['path']:<30} {r['avg']:<10.2f} {r['min']:<10.2f} {r['max']:<10.2f}")
    
    print("\nTarget: < 200 ms")
    all_pass = all(r['avg'] < 200 for r in results)
    print(f"Result: {'PASS ✓' if all_pass else 'FAIL ✗'}")

if __name__ == '__main__':
    main()
