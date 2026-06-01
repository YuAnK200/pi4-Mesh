# KCP Traffic Simulation Extension Plan — v3

## 🎯 目標

透過 KCP 控制通道（現有 CMD），讓 Gateway 指揮多架 Drone 同時發送
**Multicast (iperf)** + **Video Streaming (ffmpeg)** 流量，
收集各節點 tx/rx/loss 統計，驗證 loss < 10%。

## 📐 系統架構

```
┌─────────┐  KCP CMD_REQUEST        ┌─────────┐
│         │  "iperf -c 224.0.0.1 …" │         │
│         │ ──────────────────────→  │ Drone A │──[iperf UDP mcast]──→ Drone B,C,D
│Gateway  │  (現有 shell cmd 通道)   │         │──[ffmpeg UDP video]─→ Drone E
│         │                         │         │
│         │  KCP CMD_RESPONSE       │         │
│         │ ←──────────────────────  │         │
│         │  (iperf stdout 結果)     └─────────┘
│         │
│         │  KCP CMD_REQUEST        ┌─────────┐
│         │  "iperf -s -u -B …"     │         │
│         │ ──────────────────────→  │ Drone B │──[接收 iperf]
│         │  "cat /tmp/iperf_rx.txt" │         │
│         │ ──────────────────────→  │         │──[回傳統計]
│         │  CMD_RESPONSE           │         │
│         │ ←──────────────────────  └─────────┘
└─────────┘

KCP = 控制通道 (Gateway ↔ Drone) — 完全不改
實際流量 = mesh 網路 (Drone ↔ Drone) — iperf/ffmpeg 直接走 mesh
```

## 🔧 修改範圍

### C++ code: 完全不動

- `types.hpp` — 不改
- `message.hpp` — 不改
- `kcp_wrapper.hpp/.cpp` — 不改
- `client/main.cpp` — 不改
- `server/main.cpp` — 不改

### 只改兩個檔案

| File | Change |
|------|--------|
| `scripts/sdr_cli.py` | 新增 traffic 子命令 |
| `docs/wiki/entities/kcp.md` | 新增 traffic simulation 章節 |

---

## 📋 `sdr_cli.py` 修改細節

### 現有介面 — 保持不變

```bash
# 舊用法完全不動
python3 sdr_cli.py --target 10.0.0.15 --command "ls -la"
python3 sdr_cli.py --target 10.0.0.15 --command "iperf -c 224.0.0.1 -u -b 500pps -l 1000 -t 30"
```

### 新增子命令

```bash
# multicast sender
python3 sdr_cli.py traffic-start --target 10.0.0.15 \
  --type multicast --role sender \
  --mcast-addr 224.0.0.1 --mcast-port 5001 \
  --pps 500 --packet-size 1000 --duration 30

# multicast receiver (對多個 drone 同時啟動 receiver)
python3 sdr_cli.py traffic-start --target 10.0.0.11 \
  --type multicast --role receiver \
  --mcast-addr 224.0.0.1 --mcast-port 5001 --duration 30

# video sender (CBR)
python3 sdr_cli.py traffic-start --target 10.0.0.15 \
  --type video --role sender --target-ip 10.0.0.11 \
  --resolution 720p --video-type cbr --duration 180

# video sender (VBR)
python3 sdr_cli.py traffic-start --target 10.0.0.15 \
  --type video --role sender --target-ip 10.0.0.11 \
  --resolution 1080p --video-type vbr --duration 180

# 查詢統計（解析 iperf output 或 /proc/net/dev）
python3 sdr_cli.py traffic-stats --target 10.0.0.15

# 停止
python3 sdr_cli.py traffic-stop --target 10.0.0.15
```

### 實作方式

`traffic-*` 子命令本質是 **shell command 組合器**：

| 子命令 | 實際送出的 shell command |
|--------|------------------------|
| `traffic-start --type multicast --role sender` | `nohup iperf -c 224.0.0.1 -u -b 500pps -l 1000 -t 30 -B 10.0.0.15 > /tmp/mcast_tx.txt 2>&1 &` |
| `traffic-start --type multicast --role receiver` | `pkill -9 -f 'iperf.*-s.*-u'; nohup iperf -s -u -B 224.0.0.1 -p 5001 > /tmp/mcast_rx.txt 2>&1 &` |
| `traffic-start --type video --role sender --video-type cbr` | `nohup ffmpeg -re -i /tmp/test_720p.ts -c copy -f mpegts udp://10.0.0.11:5002 > /tmp/video_tx.log 2>&1 &` |
| `traffic-start --type video --role sender --video-type vbr` | `nohup ffmpeg -re -i /tmp/test_720p.ts -c copy -f mpegts udp://10.0.0.11:5002 > /tmp/video_tx.log 2>&1 &` |
| `traffic-start --type video --role receiver` | `pkill -9 -f 'ffmpeg.*udp'; nohup ffmpeg -i udp://@:5002 -f null - > /tmp/video_rx.log 2>&1 &` |
| `traffic-stats` | `cat /tmp/mcast_rx.txt; cat /tmp/video_rx.log; ifconfig bat0` |
| `traffic-stop` | `pkill -9 -f 'iperf'; pkill -9 -f 'ffmpeg'` |

組合好後，走和 `--command` 完全一樣的路徑：送 ZMQ → Gateway → KCP → Drone 執行。

### 批次操作腳本

另外提供一個 wrapper script 方便同時操控多 drone：

```bash
# scripts/run_traffic_test.sh
# 同時啟動 sender + 多個 receiver，等待完成，收集結果

#!/bin/bash
SENDER="10.0.0.15"
RECEIVERS="10.0.0.11 10.0.0.16 10.0.0.5 10.0.0.10"

# 1. 啟動所有 receiver
for r in $RECEIVERS; do
    python3 sdr_cli.py traffic-start --target $r --type multicast --role receiver &
done

# 2. 啟動 sender
python3 sdr_cli.py traffic-start --target $SENDER --type multicast --role sender

# 3. 等待 sender 完成 (duration)
sleep 30

# 4. 收集所有 receiver 統計
for r in $RECEIVERS; do
    echo "=== Drone $r ==="
    python3 sdr_cli.py traffic-stats --target $r
done

# 5. 停止
for r in $RECEIVERS $SENDER; do
    python3 sdr_cli.py traffic-stop --target $r
done
```

---

## 📊 統計收集方式

| 流量類型 | 收集方法 | 來源 |
|----------|---------|------|
| Multicast sender | iperf sender output → tx throughput, tx packets | `/tmp/mcast_tx.txt` |
| Multicast receiver | iperf receiver output → rx throughput, loss%, jitter | `/tmp/mcast_rx.txt` |
| Video sender | ffmpeg output → frames sent, bitrate | `/tmp/video_tx.log` |
| Video receiver | ffprobe/ffmpeg stats → frames received, dropped | `/tmp/video_rx.log` |
| 網路層統計 | `ifconfig bat0` or `/proc/net/dev` | tx/rx bytes, packets, drops |

---

## ✅ 驗收條件

1. `python3 sdr_cli.py --target X --command Y` 舊用法完全不變
2. `traffic-start` 自動組合 iperf/ffmpeg 指令，透過現有 KCP CMD 送出
3. 可同時啟動 multicast + video 兩種流量（不同 drone 或同一 drone）
4. 可收集各節點的 tx/rx/loss/jitter 統計
5. 文件已更新
6. 不動任何 C++ code

## 🚫 明確排除

- 不新增 C++ struct / class / binary
- 不改 message protocol
- 不改 KCPWrapper
- 不改 client/server main loop
