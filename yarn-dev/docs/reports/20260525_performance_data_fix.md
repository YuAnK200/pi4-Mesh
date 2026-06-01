# Debug 記錄：Performance 頁面無資料 / net_rates 全零

**日期**: 2026-05-25  
**情境**: 本機 GCS 開發環境，前端 ng serve + backend docker container  
**網路架構**: 10.101.129.0/24 (管理), 10.42.0.0/24 (mesh WiFi), 10.0.0.0/24 (batman mesh)

---

## 1. 問題摘要

前端 Performance 頁面顯示 7 台 drone 的表格，但全部 `net_rates.tx_bps = 0`、`net_rates.rx_bps = 0`。  
同時期 ZMQ subscriber 直接連 endpoint 可收到 `RX=103 Mbps`（iperf 正在打流量）。

---

## 2. 系統架構

```
┌─────────────────┐    KCP    ┌──────────────┐   ZMQ PUB    ┌──────────────────┐
│ Drone sdr_client │ ────────► │ Server/Gateway│ ──────────► │ Backend (Python) │
│ (C++, remote)    │           │ (remote,      │  tcp://10.42 │  digital_twin.py  │
│                  │           │  10.42.0.92) │   .0.92:5556 │  ws_server.py     │
└─────────────────┘           └──────────────┘              └────────┬─────────┘
                                                                      │ WebSocket
                                                                      │ ws://:8765
                                                                 ┌────▼─────────┐
                                                                 │ Angular      │
                                                                 │ Frontend     │
                                                                 │ :4200        │
                                                                 └──────────────┘
```

### 資料流
1. Drone 端每秒採樣 sysfs net_stats，`sample()` 計算 `tx_bps/rx_bps`（`steady_clock` dt）
2. Drone 組成 JSON payload（含 `net_stats` 累計值 + `net_rates` 預算速率）→ KCP → Server
3. Server 收到後重新序列化為 JSON，ZMQ PUB 到 topic `telemetry`
4. Backend ZMQ SUB 訂閱 `telemetry`，`payload["net_rates"]` 存入 digital_twin
5. Backend 每 100ms 廣播 fleet state 給所有 WebSocket client
6. Frontend `DroneStateService.fleet$` 收到 → `PerformanceComponent.aggregate()`

### C++ `NetStatsCollector::sample()` 速率公式
```
tx_bps = (current.tx_bytes - prev.tx_bytes) / dt_s * 8.0
```
- 使用 `steady_clock` (monotonic)，不受 NTP 影響
- 第一次呼叫回傳 0（無 prev snapshot）
- counter reset 時重新 baselines

### ZMQ Message 完整格式 (由 `src/common/message.cpp serializeJson()` 產生)
```json
{
  "type": 1,
  "id": "",
  "target": "",
  "source": "10.0.0.151",
  "payload": {
    "drone_id": "drone-151",
    "mesh_iface": "bat0",
    "net_stats": { "tx_bytes": ..., "rx_bytes": ..., "tx_dropped": ..., ... },
    "net_rates": { "tx_bps": 8228.9, "rx_bps": 103177013.5, "tx_pps": 0.99, "rx_pps": 8656.7, ... },
    "neighbors": [...],
    "originators": [...],
    "gps": {...}, "battery": {...},
    ...
  }
}
```

---

## 3. Debug 過程

### 3.1 確認 ZMQ 層 (直接連)
```bash
# 本機執行 ZMQ subscriber 直連 mesh WiFi endpoint
python3 scripts/sdr_telemetry_debug.py --endpoint tcp://10.42.0.92:5556 --json
```
**結果**: 收到 7 台 drone telemetry，drone 151 RX = **103.18 Mbps**。ZMQ 層資料正確。

### 3.2 確認 WebSocket 層
```bash
# Python raw WebSocket client 連 backend
```
**結果**: `drone_count=7`，但所有 `net_rates.tx_bps = 0`、`net_rates.rx_bps = 0`。

### 3.3 確認 Backend 容器內 ZMQ
```bash
# exec 進 container 跑 ZMQ subscriber
sudo docker exec deploy_backend_1 python3 -c "
import zmq, json
sub = ctx.socket(zmq.SUB)
sub.connect('tcp://10.42.0.92:5556')
...
"
```
**結果**: container 內也收到正確資料（`source=10.0.0.157 tx_bps=7334 rx_bps=527`）。

### 3.4 檢查 digital_twin.py (container vs repo)
```bash
sudo docker exec deploy_backend_1 grep net_rates /app/digital_twin.py
```
**結果**: 空！Container 內的 `digital_twin.py` 是**舊版**，沒有 `net_rates` 相關程式碼。

### 3.5 根因
Backend Docker image 的 `COPY *.py ./` 是在 build time 將 `deploy/backend/*.py` 拷入 image。

| 檔案 | Repo 版本 | Container 版本 |
|---|---|---|
| `digital_twin.py` | 有 `net_rates` field + `to_dict()` + `update_telemetry()` | **無** `net_rates` |
| `DroneState` | `net_rates: dict` at line 33 | 無此欄位 |
| `to_dict()` | `"net_rates": self.net_rates` at line 56 | 無此行 |
| `update_telemetry()` | `d.net_rates = payload.get(...)` at line 86 | 無此行 |

Repo 的 `digital_twin.py` 和 `backend.py` 已經有 `net_rates` 支援，但先前 build image 時尚未加入此功能。之後 deploy 流程是 `docker run` 而非 `docker-compose up -d`，因此 image 沒有被 rebuild。

### 3.6 修復
1. 修正 Dockerfile `COPY *.py .` → `COPY *.py ./` (build syntax)
2. `sudo docker build -t deploy_backend deploy/backend/`
3. `sudo docker stop deploy_backend_1 && sudo docker rm deploy_backend_1`
4. `sudo docker run -d --network host -e ZMQ_ENDPOINT=tcp://10.42.0.92:5556 ... deploy_backend`

---

## 4. 修正後驗證

### WebSocket 資料
```
drone_count=7
  10.0.0.150 (drone-150): tx=102.88M  rx=0.00M
  10.0.0.151 (drone-151): tx=0.01M    rx=102.89M
  ... (其餘 drone idle, ~8 Kbps keepalive)
  --- TOTAL: tx=102.92M  rx=102.89M
```
- 150 TX 102.88 Mbps = iperf sender 吻合
- 151 RX 102.89 Mbps = iperf receiver 吻合
- 其餘 drone 僅 batman keepalive (~8 Kbps)，符合預期

---

## 5. 其他發現

### 5.1 `ng serve` 的 `auditTime(2000)` 問題
先前導入 `auditTime(2000)` 在 `fleet$` subscription 上，造成 Performance 頁面前 2 秒全白。已移除，改用 `lastTx/lastRx` 比對防止 chart duplicate samples。

### 5.2 docker-compose v1 `ContainerConfig` bug
```bash
docker-compose up -d
# KeyError: 'ContainerConfig'
```
已知 bug，因舊版 `docker-compose` 讀到新 Docker 的 container metadata 格式不相容。  
**Workaround**: 手動 `docker run` 取代。

---

## 6. 關鍵結論

1. **資料沒問題，是 build artifact 過期** — ZMQ / KCP / C++ rate calc 全部正常
2. **Container image 需要 rebuild** — `COPY *.py` 是 build time，修改 repo 後 docker build 才會生效
3. **手動 `docker run` vs `docker-compose`** — docker-compose v1 有 `ContainerConfig` bug，需手動管理
4. **Frontend auditTime 不該加** — 阻擋 initial render 2 秒；改 dedup-by-value 即可
