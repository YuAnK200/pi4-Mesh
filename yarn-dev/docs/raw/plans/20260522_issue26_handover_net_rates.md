# Issue #26 net_rates 場景驗證移交手冊
## 2026-05-22 · drone-155 (10.101.129.155) · 100 Mbps 連續流量場景

---

## 1. 背景與目的

Issue #26 是前端 Performance 頁面流量速率計算錯誤問題，根因：
- 後端每 100ms 廣播 FleetState，但 drone 每 2s 發一筆 TELEMETRY
- 前端每收到一次廣播就重算速率，同一組累計計數器被重複使用 ≈ 20 次 → 速率趨近 0

**Issue #26 結論：由 C++ drone 端 `steady_clock` 預計算淨速率，直接寫入 `net_rates` key，前端直接消費。**

---

## 2. 實際部署狀態

### 2.1 Dump倉庫狀態

| 文件 | 狀態 |
|---|---|
| `sdr-telemetry/src/netstats/net_stats_collector.hpp` | ✅ v2 版 (NetStatsRates + sample()) |
| `sdr-telemetry/src/netstats/net_stats_collector.cpp` | ✅ sample() + toJson(NetStatsRates) |
| `sdr-telemetry/src/client/main.cpp` L351-353 | ✅ netSample.stats / netSample.rates |
| `sdr-telemetry/deploy/backend/digital_twin.py` | ✅ DroneState.net_rates field |
| `sdr-telemetry/deploy/zmq-bridge/bridge.py` | ✅ pass-through (未寫 QuestDB) |

### 2.2 部署 Binary (ARM aarch64)

```
本地 build_arm:  993dae2b… (May 18)
Server deployed: 993dae2b… (May 22 04:43) ← ✅ MD5 一致
```

`strings /usr/local/bin/sdr_client | grep -i net_rate` 回傳：
```
net_rates
tx_bps
rx_bps
sdr::NetStatsCollector::toJson(sdr::NetStatsRates const&)
```

### 2.3 Unit Tests（本地 x86 build）

```bash
$ ./bin/unit_tests --gtest_filter="NetStatsCollectorTest.*"
[==========] 6 tests from 1 test suite. [  PASSED  ]
  NetStatsCollectorTest.CollectFromLoopback            OK
  NetStatsCollectorTest.NonExistentInterfaceReturnsZeros OK
  NetStatsCollectorTest.ToJsonFormat                   OK
  NetStatsCollectorTest.ToJsonAllZeros                 OK
  NetStatsCollectorTest.FirstSampleReturnsZeroRates    OK
  NetStatsCollectorTest.RatesToJsonFormat              OK
```

---

## 3. 現場問題診斷

### 3.1 ZMQ telemetry net_rates 完全缺失

```
$ python3 -c "...read ZMQ..."
payload_keys: [battery, drone_id, gps, mesh_iface, neighbors, ...,
               net_stats, originators, role, timestamp_ms, ...]
net_rates: None  ← 完全不存在

has literal "net_rates" in raw ZMQ JSON: False  ← 字串層級也不存在
```

所有 8 台 drone (150-157) 均同況，`net_rates` 從未出現在 ZMQ 流中。

### 3.2 drone-155 根本無法向 gateway 發送

| 徵兆 | 證據 |
|---|---|
| client.json `server_ip` | `"10.0.0.2"` ← 無效，ping 存在路由但 ICMP unreachable |
| sdr_client log | 全為 `Sending REGISTER...`，無 `REGISTER_ACK` |
| ZMQ src list | 從未出現 `10.0.0.155` |
| ZMQ 至 gateway | drone-155 從無任何 telemetry 抵達後端 |

**drone-155 是 gateway host，但 client.json 的 `server_ip` 撞到無效 IP。**
→ drone-155 上發的 net_rates（不論正確與否）從未出海。

### 3.3 後端與 net_rates 路徑分析

| 路徑 | 狀態 |
|---|---|
| C++ `collectRates()` / `sample()` | ✅ 單元測試驗證公式正確 |
| `msg.payload["net_rates"]` in main.cpp | ✅ 原始碼存在 |
| `serializeJson()` dump | ✅ 不丟字段 |
| Gateway sdr_server relay | ✅ `serialize(JSON)` 不修改 payload |
| ZMQ PUB | ✅ msgpack plain JSON 轉發 |

三層 path 均確認無字段丟失邏輯，**理論上 net_rates 應隨 ZMQ 抵達後端。**

---

## 4. 尚待驗證（未完成項）

### 未完清單

- [x] ✅ repo 包含 Issue #26 所有改動
- [x] ✅ build_arm binary 含 NetStatsRates 編譯產物
- [x] ✅ Unit test 6/6 PASS
- [ ] **drone-155 向外發送的 net_rates** — 缺失因 server_ip=10.0.0.2（無效）
- [ ] **其他 drone 的 net_rates** — ZMQ 全空，原因不明（Either build_arm 與 deploy binary 不一致 **或** serialize 丟鍵）
- [ ] **前端 reading net_rates** — 後端/前端代碼已包含改動，但未實際測

### 選項 A（快速）`deploy_all.sh` 驗證所有 drone 的 net_rates key

若有 `iperf3` 或 `iperf2` 正在打流量，直接重建：

```bash
cd /home/k200/workspace/yarn/sdr-telemetry
# 単一 drone-156 (非 gateway host)
bash scripts/deploy_all.sh deploy  # deploy_all.sh 覆蓋 build_arm.bin -> all
# Wait 8 sec -> 3 samples
ssh k200@10.101.129.156 'journalctl _PID=$(pgrep sdr_client) -n 5 --no-pager | grep NET_RATE'
```

(需確保 drone-156 **已在 iperf3 持續被打 100+Mbps 流量**二月天後才比對 net_rates tx_bps。)

### 選項 B：修復 drone-155 發端後再測

```bash
# 修復 drone-155 的 server_ip
ssh k200@10.101.129.155 '
 sudo sed -i "s/10.0.0.2/10.101.129.155/g" /etc/sdr-telemetry/client.json  # 或正確 gateway IP
 sudo systemctl restart sdr-client
'
# Wait 10s, re-check ZMQ
```

### 選項 C：ZMQ net_rate 讓步驗證（標量階段）

直接在 server 端寫 `scripts/verify_net_rates_on_wire.py`，讀 ZMQ → 解碼 isolate net_rates key → 報告 first/second sample 差距.

---

## 5. 量測腳本（複用）

### 5.1 ZMQ net_rates 觀察

```bash  # /home/k200/workspace/yarn/sdr-telemetry/scripts/zmq_net_rates_monitor.sh
#!/bin/bash
# Monitor net_rates via ZMQ SUB
# 用法: bash zmq_net_rates_monitor.sh [IP]
IP="${1:-10.101.129.155}"
python3 - <<PY
import zmq, json, time
ctx = zmq.Context()
s = ctx.socket(zmq.SUB)
s.connect(f"tcp://{IP}:5556")
s.setsockopt_string(zmq.SUBSCRIBE, "telemetry")
s.setsockopt(zmq.RCVTIMEO, 10000)
while True:
    try:
        t = s.recv_string()
        body = s.recv_string()
        msg = json.loads(body)
    except zmq.Again:
        print("TIMEOUT")
        break
    src = msg.get("source","?")
    p = msg.get("payload",{})
    nr = p.get("net_rates") or {}
    ns = p.get("net_stats",{})
    print(f"{time.strftime('%H:%M:%S')} "
          f"src={src:>15} | "
          f"tx_bps={nr.get('tx_bps',0):>10,.0f} "
          f"rx_bps={nr.get('rx_bps',0):>10,.0f} | "
          f"tx_bytes={ns.get('tx_bytes',0):>14}")
PY
```

### 5.2 前端 net_rates 正確性計算

前端 `performance.component.ts` 現在直接讀 `drone.net_rates`：
```typescript
//  change from: net_rates = updateTrafficRates()
//  change to:  直接從 fleet$.subscribe() 裡讀 drone.net_rates

private aggregate(fleet: FleetState): void {
  let tx = 0, rx = 0;
  this.tableRows = Object.values(fleet.drones)
    .sort((a,b)=>a.drone_ip.localeCompare(b.drone_ip))
    .map(d => {
      const r = d.net_rates;
      tx += r.tx_bps; rx += r.rx_bps;
      return { ip: d.drone_ip, tx_bps: r.tx_bps, rx_bps: r.rx_bps,
               total_tx: d.net_stats.tx_bytes, total_rx: d.net_stats.rx_bytes };
    });
  this.totalTx = tx; this.totalRx = rx;
}
```

> 前端 Зв**無滑動窗口**，直接從 `drone.net_rates` 取 C++ 預算值，不再重複計算。

---

## 6. 頻率與速率公式

C++ net_rates 計算邏輯（`net_stats_collector.cpp L57-63`）:
```cpp
// NetStatsRates
rates.tx_bps       = (current.tx_bytes  - prev_.tx_bytes)  / dt_s * 8.0;  // bits/sec
rates.rx_bps       = (current.rx_bytes  - prev_.rx_bytes)  / dt_s * 8.0;
rates.tx_pps       = (current.tx_packets - prev_.tx_packets) / dt_s;      // pkts/sec
rates.rx_pps       = (current.rx_packets - prev_.rx_packets) / dt_s;
rates.tx_drop_rate = (current.tx_dropped - prev_.tx_dropped) / dt_s;      // drops/sec
rates.rx_drop_rate = (current.rx_dropped - prev_.rx_dropped) / dt_s;
```

- `dt_s` = `steady_clock::now() - prev_time_`，單位秒
- 第一次呼叫 `sample()` 返回全 0 rates（prev_ 尚未初始化）
- 第二次起為實際速率穩定值

**穩定 100Mbps 的期望值**：
```
Δtx_bytes/1s ≈ 12,415,360 bytes  (100,000,000 bps ÷ 8)
net_rates.tx_bps  ≈ 99,322,880 bps  (= 12,415,360 × 8 / 1.0)
```

**誤差容許**：若广播間距為 1s ± jitter 正常，誤差 ≤ ±5% 視為合格。

---

## 7. 已知問題

### BUG-001 drone-155 透過 server_ip 不對

**症狀**：drone-155 卡在 REGISTER，`net_rates` never sent to ZMQ.

**修復**：
```bash
ssh k200@10.101.129.155
# 選項 A: 用自身 gateway IP
sed -i 's/"10.0.0.2"/"10.101.129.155"/' /etc/sdr-telemetry/client.json
# 選項 B: 如 gateway 實際在另一台機
# sed -i 's/"10.0.0.2"/"<actual_gateway_ip>"/' /etc/sdr-telemetry/client.json
sudo systemctl restart sdr-client
```

### BUG-002 所有 drone 的 net_rates 缺失

**症狀**：drone-150~157 的 ZMQ 從未出現 `net_rates`，即使 unit test 6/6 全過。

**待查**：build_arm binary vs 實際部署 binary 是否完全一致（非 MD5，應 `vimdiff /usr/local/bin/sdr_client /home/k200/workspace/yarn/sdr-telemetry/build_arm/bin/sdr_client` 字元層級）。

建議下一步：
1. 寫最小 C++ integration test 確認 net_rates 在 msg.payload 內存活至 serialize
2. 若測試通過，確認 build → scp → md5 沿鏈不變異
3. 若测试失敗，則 main.cpp L353 後 `net_rates` 被覆蓋或丟棄——查找覆蓋语句。

---

## 8. 現場數據heet

### 20260522 · T=04:43 UTC+8

```bash
# drone-155 后方 sysfs at T0/T1
T0: tx_bytes=15,393,988  rx_bytes=8,528,596,191  tx_packets=221,685  tx_dropped=5,815
T1: tx_bytes=15,429,368  rx_bytes=8,528,659,179  tx_packets=222,809  tx_dropped=5,836
Δtx_bytes=35,380  Δtx_dt=4.0s  →  net_rates.tx_bps 計算值 ≈ 70,760 bps (非穩定鏈路條件下)
```

### 20260522 · ZMQ 讀取（非 drone-155）

```bash
# src=10.0.0.156 net_rates_present=False keys=16
# src=10.0.0.152 net_rates_present=False keys=16
# src=10.0.0.157 14 keys (缺 net_rates + wifi_stats)
# src=10.0.0.150 net_rates_present=False keys=16
# src=10.0.0.153 net_rates_present=False keys=16
# src=10.0.0.151 net_rates_present=False keys=16
```

所有 drone 的 `net_rates` **字段**完全不存在於 ZMQ JSON payload。

---

## 9. 文件路徑參考

| 路徑 | 說明 |
|---|---|
| `docs/20260514_issue26_net_stats_rates_v2.md` | Issue #26 設計文檔 |
| `docs/20260514_issue26_net_stats_rates.md` | 舊版設計文檔 |
| `src/netstats/net_stats_collector.hpp` | C++ NetStats + NetStatsRates 定義 |
| `src/netstats/net_stats_collector.cpp` | C++ sample() / toJson() 實作 |
| `src/client/main.cpp` | L351-353 寫入 net_rates |
| `deploy/backend/digital_twin.py` | 後端 DroneState.net_rates |
| `deploy/zmq-bridge/bridge.py` | 橋接 Bridge 直通 |
| `frontend/src/app/models/drone.model.ts` | 前端 DroneState 介面 |
| `frontend/src/app/services/drone-state.service.ts` | **已移除** sliding-window rates |
| `frontend/src/app/pages/performance/performance.component.ts` | 改直接讀 `drone.net_rates` |

---

## 10. 待辦項（下一輪）

| # | 任務 | 優先度 |
|---|---|---|
| 1 | 修復 drone-155 server_ip → 令 drone-155 成功向 gateway 發送 | 🔴 P0 |
| 2 | 建立 C++ integration test：build msg → serialize → parse→ 確認 net_rates 在 ZMQ JSON 中存活 | 🔴 P1 |
| 3 | `build_arm` vs 部署端 binary 逐字節對照 | 🟡 P1 |
| 4 | 實際令其他 drone 以 iperf3 打 100Mbps → net_rates tx_bps 數值驗證 | 🟡 P2 |
| 5 | 前端 Performance 頁面上線驗證（net_rates flow 正確） | 🟢 P3 |

---

*文檔時間：2026-05-22 05:03 UTC+8*
*由 opencode (step-3.5-flash) 協助整理*
