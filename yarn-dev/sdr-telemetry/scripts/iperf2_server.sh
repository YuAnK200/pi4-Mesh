#!/bin/bash
# 產生帶有時間的日誌檔名
LOGFILE="iperf_mcast_$(date +%Y%m%d_%H%M%S).log"

echo "啟動 iperf Multicast Server，日誌將寫入 $LOGFILE"

# -D 參數讓 iperf 在背景以 Daemon 模式執行，並將輸出導向日誌檔
iperf -s -u -B 224.0.0.1 -i 1 -y C > "$LOGFILE" 2>&1 &

# 記錄 Process ID 以便後續關閉
echo $! > iperf.pid

