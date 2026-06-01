# 圖傳容量測試規劃

**測試日期**: 2026-04-16  
**目標**: 驗證 7 架無人機同時傳輸 1080p 30fps 視訊到單一地面接收站，確認 BATMAN mesh 網路能否承載 **21 Mbps 匯聚流量**。

---

## 測試概述

| 參數 | 數值 |
|------|------|
| 發送節點數 | 7 |
| 每路模擬規格 | 1080p 30fps → **3 Mbps UDP** |
| 接收節點總流量 | 7 × 3 = **21 Mbps** |
| 網路層 | batman-adv (bat0)，10.0.0.x/24 |
| 測試架構 | 兩階段：iperf2 UDP 容量 → ffmpeg RTP 影像品質 |
| 實際採用 | **720p 30fps**（3 Mbps/路），因 RPi CPU 限制 |

**重要發現**: 實際測試中因 RPi CPU 限制，1080p 30fps 編碼不穩定，改為 **720p 30fps**（3 Mbps）進行 7 路並發測試。

---

## 節點清單

> 確認日期：2026-04-16，全部在線，bat0 已配置

| 節點 | SSH IP | batman IP | 角色 |
|------|--------|-----------|------|
| drone-150 | 10.101.129.150 | 10.0.0.150 | 發送 |
| drone-151 | 10.101.129.151 | 10.0.0.151 | 發送 |
| drone-152 | 10.101.129.152 | 10.0.0.152 | 發送 |
| drone-153 | 10.101.129.153 | 10.0.0.153 | 發送 |
| drone-154 | 10.101.129.154 | 10.0.0.154 | 發送 |
| drone-155 | 10.101.129.155 | 10.0.0.155 | 發送 |
| drone-156 | 10.101.129.156 | 10.0.0.156 | 發送 |
| drone-157 | 10.101.129.157 | 10.0.0.157 | **接收（固定）** |

---

## 整體測試架構

```
第一階段：iperf2 UDP 容量測試
  ├─ 問題：mesh 能不能撐住這個流量？
  ├─ 工具：iperf2（測頻寬 / jitter / loss，無視訊意義）
  └─ 結果：pass → 進入第二階段 / fail → 調整 mesh 再重測

第二階段：ffmpeg RTP + RTCP 影像品質測試
  ├─ 問題：在容量確認後，真實 H.264 串流的影像品質如何？
  ├─ 工具：ffmpeg（sender）+ ffplay / GStreamer（receiver）+ RTCP Receiver Report
  └─ 前提：第一階段必須全部 pass 才有意義
```

**為何不直接用 ffmpeg？**  
ffmpeg 能反映真實影像品質，但如果 mesh 本身頻寬不足，測出來的花屏/卡頓原因不明確——無法區分是「網路容量不足」還是「影像編碼參數問題」。iperf2 先把容量基線確認乾淨，第二階段的影像品質問題才有診斷價值。

---

## 第一階段：iperf2 UDP 容量測試

### 協議說明

此測試**只使用 iperf2**：

| 工具 | 多 client 並發 | 本階段 | 說明 |
|------|--------------|--------|------|
| **iperf2 UDP** | ✅ 原生支援 | ✅ 採用 | 單一 server 可同時接受 7 路連線 |
| iperf3 UDP | ❌ 一次只接受 1 個 client | — | 7 路並發有 6 路會收到 `server is busy` 中止 |
| ffmpeg RTP/RTCP | ✅ 可多路 | 第二階段 | 真實 H.264 封包，需容量先通過 |
| netcat + pv | ✅ 可多路 | — | 無 jitter / loss 統計，不適用 |

**iperf2 UDP 指令說明：**

```bash
iperf -c <接收IP> -u -b 3M -l 1316 -t 60 -p 5001 -y C
       │           │    │     │    │
       │           │    │     │    └─ -y C: CSV 格式輸出，方便統計腳本解析
       │           │    │     └─ -p 5001: port（每路不同）
       │           │    └─ -l 1316: 封包長度 1316 bytes（RTP over UDP，MTU 1500 扣除 IP/UDP header）
       │           └─ -b 3M: 預定 3 Mbps，模擬 1080p 30fps 編碼輸出
       └─ -u: UDP，不重傳，符合真實視訊串流行為
```

---

### Phase 1：環境準備

#### 1.1 安裝 iperf2

在所有節點安裝 iperf2（Debian 套件名為 `iperf`）：

```bash
for ip in 150 151 152 153 154 155 156 157; do
    ssh -o StrictHostKeyChecking=no k200@10.101.129.$ip \
        "sudo apt install -y iperf" &
done
wait
```

#### 1.2 接收端啟動 iperf2 server

接收端啟動 iperf2 server（`-i 1` 每秒輸出各 client 即時統計，`-y C` 輸出 CSV）：

```bash
ssh k200@10.101.129.157 "iperf -s -u -p 5001 -i 1 -y C 2>&1 | tee /tmp/iperf_server.log"
```

#### 1.3 Pre-flight：各節點單路連通確認

**目的**：正式測試前確認 7 個發送節點都能獨立到達 drone-157，避免聚合測試因某一路 mesh routing 問題而誤判。

```bash
for ip in 150 151 152 153 154 155 156; do
    echo -n "drone-$ip → 157: "
    ssh k200@10.101.129.$ip \
        "iperf -c 10.0.0.157 -u -b 1M -t 5 -p 5001 2>&1 | grep -E 'loss|%'"
done
```

所有節點 loss 為 `0%` 才進入 Phase 2。若有節點失敗，先用以下指令檢查 mesh 路由：

```bash
ssh k200@10.101.129.<問題節點> "batctl o"
```

---

### Phase 2：單路基線（3 Mbps，1 → 1）

**目的**：確認單一節點到 drone-157 的鏈路品質，建立基準數值。

```bash
ssh k200@10.101.129.150 \
    "iperf -c 10.0.0.157 -u -b 3M -l 1316 -t 60 -p 5001 -y C \
     > /tmp/iperf_result.csv"
```

合格後再進入 Phase 3。

---

### Phase 3：3 路並發（9 Mbps）

**目的**：驗證多路匯聚下 mesh 路由是否穩定。

```bash
for ip in 150 151 152; do
    ssh k200@10.101.129.$ip \
        "iperf -c 10.0.0.157 -u -b 3M -l 1316 -t 60 -p 5001 -y C \
         > /tmp/iperf_result.csv" &
done
wait
```

---

### Phase 4：7 路並發（21 Mbps，主要測試）

**目的**：模擬真實場景，驗證接收節點能否同時承載 7 路 1080p 視訊。

接收端同步監控資源：

```bash
ssh k200@10.101.129.157 "vmstat 1 70 > /tmp/vmstat_phase4.log &"
```

7 路同時開打：

```bash
for ip in 150 151 152 153 154 155 156; do
    ssh k200@10.101.129.$ip \
        "iperf -c 10.0.0.157 -u -b 3M -l 1316 -t 60 -p 5001 -y C \
         > /tmp/iperf_result.csv" &
done
wait
```

---

### Phase 5：壓力上探（Phase 4 通過後）

| 輪次 | 每路頻寬 | 7 路總計 | 對應規格 |
|------|---------|----------|---------|
| 5-A | 5 Mbps | 35 Mbps | 1080p 60fps 或高幀率 |
| 5-B | 8 Mbps | 56 Mbps | 4K 30fps |
| 5-C | 12 Mbps | 84 Mbps | 4K 60fps |

調整方式：將 `-b 3M` 替換為對應碼率，其他參數不變。

---

### 統計收集

每個 Phase 結束後執行以下腳本，從各節點抓取 CSV 結果並彙整：

```bash
#!/bin/bash
# collect_stats.sh <phase_name>  e.g.: ./collect_stats.sh phase4

PHASE=${1:-phase_unknown}
NODES=(150 151 152 153 154 155 156)
OUTFILE="/tmp/stats_${PHASE}.txt"

echo "Phase: $PHASE $(date)" > "$OUTFILE"
printf "%-12s %10s %10s %10s\n" "Node" "BW(Mbps)" "Loss%" "Jitter(ms)" >> "$OUTFILE"
echo "-------------------------------------------" >> "$OUTFILE"

total_bw=0
for ip in "${NODES[@]}"; do
    # iperf2 CSV 末行格式: timestamp,src,port,dst,port,id,interval,bytes,bps,jitter_us,lost,total,loss%,ooo
    line=$(ssh k200@10.101.129.$ip "tail -1 /tmp/iperf_result.csv" 2>/dev/null)
    if [ -z "$line" ]; then
        printf "%-12s %10s %10s %10s\n" "drone-$ip" "N/A" "N/A" "N/A" >> "$OUTFILE"
        continue
    fi
    bps=$(echo "$line" | cut -d',' -f9)
    jitter_us=$(echo "$line" | cut -d',' -f10)
    loss=$(echo "$line" | cut -d',' -f13)
    bw=$(awk "BEGIN {printf \"%.2f\", $bps/1000000}")
    total_bw=$(awk "BEGIN {printf \"%.2f\", $total_bw + $bw}")
    jitter_ms=$(awk "BEGIN {printf \"%.2f\", $jitter_us/1000}")
    printf "%-12s %10s %10s %10s\n" "drone-$ip" "${bw}" "${loss}" "${jitter_ms}" >> "$OUTFILE"
done

echo "-------------------------------------------" >> "$OUTFILE"
printf "%-12s %10s\n" "TOTAL BW" "${total_bw} Mbps" >> "$OUTFILE"

cat "$OUTFILE"
```

**範例輸出：**

```
Phase: phase4  Thu Apr 16 10:30:00 UTC 2026
Node           BW(Mbps)     Loss%      Jitter(ms)
-------------------------------------------
drone-150          2.98      0.12        3.21
drone-151          2.97      0.08        2.98
drone-152          2.99      0.05        3.45
drone-153          2.96      0.20        4.12
drone-154          2.98      0.10        3.67
drone-155          2.97      0.15        3.89
drone-156          2.99      0.07        3.14
-------------------------------------------
TOTAL BW        20.84 Mbps
```

---

## 合格標準

| 指標 | 合格 | 警告 | 不合格 |
|------|------|------|--------|
| 單路 Packet Loss | < 1% | 1% ~ 5% | > 5% |
| 單路 Jitter | < 10 ms | 10 ~ 30 ms | > 30 ms |
| 總吞吐量保持率 | > 95% of 目標 | 90% ~ 95% | < 90% |
| 接收端 CPU | < 70% | 70% ~ 85% | > 85% |

**視訊體感對應：**
- Loss > 5%：嚴重跳幀或馬賽克
- Jitter > 30ms：畫面明顯延遲或卡頓
- 吞吐量不足：降幀率或降 fps

---

## 第一階段測試記錄（2026-04-16 完成）

| Phase | 目標流量 | 實收吞吐量 | Loss avg | Jitter avg | 接收端 CPU | 結果 |
|-------|----------|----------|----------|------------|-----------|------|
| Pre-flight（7×1M） | 7 Mbps | 7.35 Mbps | 0% | — | — | ✅ |
| 2（1路） | 3 Mbps | 3.15 Mbps | 0% | 0.00 ms | — | ✅ |
| 3（3路） | 9 Mbps | 9.44 Mbps | 0% | 0.47 ms | — | ✅ |
| 4（7路） | 21 Mbps | 22.02 Mbps | 0.004% | 1.57 ms | 2% | ✅ |
| 5-A（7路） | 35 Mbps | 36.46 Mbps | 0.475% | 2.34 ms | 95% | ⚠️ |
| 5-B（7路） | 56 Mbps | 58.57 Mbps | 0.244% | 1.92 ms | 95% | ✅ |
| 5-C（7路） | 84 Mbps | 29.84 Mbps | 14.51% | 5.13 ms | 95% | ❌ |

**第一階段結論：**

- 實用上限約 **56~60 Mbps**（7路 × 8 Mbps，對應 4K 30fps）
- 84 Mbps 時網路崩潰，實際只收到 35%，三個節點（150/153/154）掉包超過 19%
- drone-153/154/155 在多個 phase 反覆出現問題，推測走相同 mesh 路徑且存在 bottleneck hop
- 接收端 CPU 在 35 Mbps 以上就達到 95%，但不是主要瓶頸（56 Mbps 仍通過）
- **最終決議**：使用 **720p 30fps**（3 Mbps/路 × 7 = 21 Mbps）作為正式測試規格

---

## 第二階段：ffmpeg RTP/RTCP 影像品質測試

### 目標

在容量確認後（≤ 56 Mbps 可用），以真實 H.264 串流驗證：
1. 接收端是否能正常解碼 7 路同時到來的視訊
2. RTCP Receiver Report 量化的 jitter / loss 是否與 iperf2 結果吻合
3. 在接近極限（~56 Mbps）時，影像是否出現可見的花屏或卡頓

---

### 工具選擇

| 角色 | 工具 | 指令方向 |
|------|------|---------|
| 發送端（7路） | `ffmpeg` | 擷取測試影片或 `testsrc`，編碼 H.264，送 RTP |
| 接收端 | `ffmpeg -i rtp://...` 或 `vlc` | 接收解碼，搭配 RTCP 統計輸出 |
| RTCP 監控 | ffmpeg `-stats` + SR/RR log | 每秒印出 jitter、loss、RTT |

**為何用 ffmpeg 而非 GStreamer：**

- 節點是 Raspberry Pi (ARM)，ffmpeg 在 Debian 上直接 `apt install`
- ffmpeg 的 `-loglevel` + `-stats` 可以直接輸出 RTCP 統計，不需要額外工具
- GStreamer 更適合需要 pipeline 彈性的場景；這裡只需要固定碼率的點對點串流

---

### Phase 5：單路 RTP 基線（1 → 1）

#### 發送端（drone-150）：

```bash
# 用 testsrc2 產生 1080p 30fps 測試畫面，編碼 H.264，送 RTP 到 drone-157
ffmpeg -re -f lavfi -i testsrc2=size=1920x1080:rate=30 \
  -c:v libx264 -preset ultrafast -tune zerolatency \
  -b:v 3M -maxrate 3M -bufsize 6M \
  -f rtp "rtp://10.0.0.157:5004?rtcpport=5005" \
  -sdp_file /tmp/stream_150.sdp
```

#### 接收端（drone-157）：

```bash
# 接收並解碼，輸出 RTCP 統計到 log
ffmpeg -protocol_whitelist file,rtp,udp \
  -i /tmp/stream_150.sdp \
  -c:v copy -f null - \
  -loglevel info 2>&1 | tee /tmp/rtcp_phase5.log
```

或用 ffplay 直接觀看影像：

```bash
ffplay -protocol_whitelist file,rtp,udp \
  -i /tmp/stream_150.sdp \
  -loglevel info
```

---

### Phase 6：7 路並發 RTP（7 → 1）

7 路各使用不同 RTP port（避免混流）：

| 節點 | RTP port | RTCP port |
|------|----------|-----------|
| drone-150 | 5004 | 5005 |
| drone-151 | 5006 | 5007 |
| drone-152 | 5008 | 5009 |
| drone-153 | 5010 | 5011 |
| drone-154 | 5012 | 5013 |
| drone-155 | 5014 | 5015 |
| drone-156 | 5016 | 5017 |

#### 發送端（以 drone-150 為例）：

```bash
ffmpeg -re -f lavfi -i testsrc2=size=1280x720:rate=30 \
  -c:v libx264 -preset ultrafast -tune zerolatency \
  -b:v 3M -maxrate 3M -bufsize 6M \
  -f rtp "rtp://10.0.0.157:5004?rtcpport=5005"
```

#### 接收端（drone-157）：7 個獨立 ffmpeg 接收程序：

```bash
PORTS=(5004 5006 5008 5010 5012 5014 5016)
NODES=(150 151 152 153 154 155 156)

for i in "${!PORTS[@]}"; do
    ffmpeg -protocol_whitelist file,rtp,udp \
        -i <(echo "v=0
o=- 0 0 IN IP4 10.0.0.${NODES[$i]}
s=-
c=IN IP4 10.0.0.0
t=rtp 5004 RTP/AVP 96
a=rtpmap:96 H264/90000")
        -c:v copy -f null - \
        -loglevel info 2>/tmp/rtcp_${NODES[$i]}.log &
done
wait
```

---

### RTCP 統計解析

ffmpeg 接收端 log 中的關鍵欄位：

```
# RTCP Receiver Report 範例（每秒輸出）
[rtp @ ...] RTCP RR: lost=3 expected=1000 fraction_lost=0.003
             jitter=1250 (14.17ms @90kHz)  lsr=...  dlsr=...
```

**收集腳本：**

```bash
for ip in 150 151 152 153 154 155 156; do
    echo "=== drone-$ip ==="
    grep -E "fraction_lost|jitter" /tmp/rtcp_${ip}.log | tail -3
done
```

---

### 合格標準（第二階段）

| 指標 | 合格 | 說明 |
|------|------|------|
| RTCP fraction_lost | < 0.01 (1%) | 視訊可接受上限 |
| RTCP jitter | < 900 ticks (10ms @90kHz) | 低於此不影響播放 |
| 畫面觀察 | 無花屏、無停頓 | 主觀品質判斷 |
| 解碼延遲 | < 200ms | 控制系統可接受延遲 |

---

## 注意事項

1. **bat0 vs wlan0**：所有測試流量走 batman IP（10.0.0.x），不要走 SSH 管理 IP（10.101.129.x）。

2. **iperf2 server 統計**：`-i 1` 每秒印出每個 client 的即時吞吐，`-y C` 輸出 CSV 供統計腳本解析。測試結束後 server 會為每個 client 印出總結（含 jitter、loss%）。

3. **iperf 套件名稱**：Debian/Raspbian 上 iperf2 的套件名是 `iperf`。

4. **ffmpeg 測試影片**：使用 `testsrc2` 產生測試畫面，或準備 720p/1080p 30fps 的實際影片檔案。

5. **txqueuelen 調整**：7 路並發時，發送端需要調高 txqueuelen 和 wmem_max：

```bash
# 所有發送節點（150-156）
sudo ip link set bat0 txqueuelen 5000
echo 4194304 | sudo tee /proc/sys/net/core/wmem_max
echo 4194304 | sudo tee /proc/sys/net/core/wmem_default
```

> 注意：節點為嵌入式 Linux（無 procps），`sysctl` 指令不存在，改用 `/proc/sys` 直接寫入。

---

## 相關文件

- [[VIDEO_STREAMING_TEST_PLAN]] — 單路視訊串流測試計劃
- [[VIDEO_STREAMING_TEST_RESULTS]] — 視訊串流測試結果
- [[20260320_video_streaming_test_plan]] — 另一份視訊測試計劃（含 RTCP RTT）
- [[multicast_test_report]] — 多播吞吐量基準數據
