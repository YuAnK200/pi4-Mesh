# Phase 3 實作報告：邏輯與控制 — Digital Twin + WebSocket Backend

> **日期**: 2026-02-28
> **參考**: `docs/20260208_telemetry_server_v2.md` Phase 3

---

## 1. 目標

依據 `20260208_telemetry_server_v2.md` Phase 3「邏輯與控制」，實作 Python Backend，在記憶體維護所有無人機即時狀態（Digital Twin），透過 WebSocket 推送給 Foxglove Studio，並接收前端指令轉發給 Gateway。

---

## 2. 架構

```
  Gateway 機器                     Docker Compose 機器
┌─────────────────┐             ┌─────────────────────────────────────┐
│  sdr_server     │             │  zmq-bridge (Python container)      │
│  ZMQ PUB :5556 ─┼──SUB──────►│    ZMQ SUB → ILP write → QuestDB   │
│                 │             │                                     │
│  ZMQ PULL :5555◄┼──PUSH──────┤  backend (Python container)         │
│                 │  (commands) │    ZMQ SUB → Digital Twin           │
└─────────────────┘             │    WebSocket :8765                  │
                                │      /ws/state → Foxglove (push)   │
                                │      /ws/cmd ← Foxglove (recv)     │
                                │         │                           │
                                │         ▼                           │
                                │  QuestDB             :9000          │
                                │  Grafana             :3000          │
                                └─────────────────────────────────────┘
```

**設計要點**：
- Backend 與 ZMQ Bridge 完全解耦：Bridge 負責歷史儲存，Backend 負責即時狀態
- Gateway C++ ZMQ PULL → KCP Send 路由已在 Phase 1 實作，無需修改 C++ 程式碼

---

## 3. 異動清單

### 3.1 新增檔案

| 檔案 | 說明 |
|------|------|
| `deploy/backend/backend.py` | asyncio 主程式，啟動所有 coroutines |
| `deploy/backend/digital_twin.py` | Digital Twin 狀態管理 (DroneState + DigitalTwin class) |
| `deploy/backend/ws_server.py` | WebSocket Server (狀態推送 + 指令接收) |
| `deploy/backend/zmq_handler.py` | ZMQ SUB/PUSH 非同步處理 |
| `deploy/backend/Dockerfile` | Python 3.11-slim 容器 |
| `deploy/backend/requirements.txt` | `pyzmq>=25.0`, `websockets>=12.0` |
| `deploy/tests/test_backend.py` | 整合測試：WebSocket state/cmd 驗證 |

### 3.2 修改檔案

| 檔案 | 變更內容 |
|------|----------|
| `deploy/docker-compose.yml` | 新增 `backend` service (port 8765) |
| `deploy/.env.example` | 新增 `ZMQ_CMD_ENDPOINT`, `WS_PORT`, `STATE_BROADCAST_INTERVAL_MS`, `STALE_DRONE_TIMEOUT_S` |
| `deploy/tests/requirements.txt` | 新增 `websockets>=12.0` |
| `docs/20260208_telemetry_server_v2.md` | Phase 3 狀態更新為 ✅ 已完成 |

---

## 4. Python Backend 設計

### 4.1 模組架構

```
backend.py (asyncio main)
├── digital_twin.py     ← DigitalTwin + DroneState
├── ws_server.py        ← WSServer (websockets)
└── zmq_handler.py      ← ZMQHandler (pyzmq async)
```

### 4.2 asyncio Coroutines

| Coroutine | 功能 |
|-----------|------|
| `zmq_handler.recv_loop()` | ZMQ SUB 接收 telemetry/cmd_resp → 更新 Digital Twin |
| `state_broadcast_loop()` | 每 100ms 將 Digital Twin 全量 state 推播給所有 WS client |
| `stale_cleanup_loop()` | 每 10s 清除超過 60s 未回報的離線無人機 |

### 4.3 WebSocket 路徑

| Path | 方向 | 用途 |
|------|------|------|
| `/ws/state` | Server → Client | Digital Twin 全量狀態推播 (JSON) |
| `/ws/cmd` | Client → Server | 接收 Foxglove 指令 → ZMQ PUSH → Gateway |

### 4.4 指令格式

Foxglove → Backend:
```json
{"action": "cmd", "target": "10.0.0.101", "command": "reboot", "timeout_ms": 30000}
```

Backend → Gateway (ZMQ PUSH):
```json
{"type": 2, "id": "<uuid>", "target": "10.0.0.101", "source": "", "payload": {"command": "reboot", "timeout_ms": 30000}}
```

### 4.5 Digital Twin State 格式

```json
{
  "timestamp": 1740700000.0,
  "drone_count": 3,
  "drones": {
    "10.0.0.101": {
      "drone_ip": "10.0.0.101",
      "last_seen": 1740700000.0,
      "mesh_iface": "mesh0",
      "originators": [...],
      "neighbors": [...],
      "online": true
    }
  }
}
```

---

## 5. 部署步驟

```bash
# 1. 在目標機器上
cd sdr-telemetry/deploy
cp .env.example .env
vim .env  # 設定 ZMQ_ENDPOINT 和 ZMQ_CMD_ENDPOINT

# 2. 啟動（4 容器：QuestDB + zmq-bridge + Grafana + backend）
docker compose up -d
docker compose ps    # 確認 4 容器 running

# 3. 驗證 WebSocket
# 打開瀏覽器 DevTools Console:
#   ws = new WebSocket("ws://<machine>:8765/ws/state")
#   ws.onmessage = (e) => console.log(JSON.parse(e.data))

# 4. Foxglove Studio 連線
#   Data source → WebSocket → ws://<machine>:8765/ws/state

# 5. 整合測試
cd tests && pip install -r requirements.txt
python3 test_backend.py --ws ws://127.0.0.1:8765
```

---

## 6. 驗證結果

| 項目 | 狀態 |
|------|------|
| `backend.py` Python 語法 | ✅ 通過 |
| `digital_twin.py` Python 語法 | ✅ 通過 |
| `ws_server.py` Python 語法 | ✅ 通過 |
| `zmq_handler.py` Python 語法 | ✅ 通過 |
| `test_backend.py` Python 語法 | ✅ 通過 |
| Docker Compose config 驗證 | ✅ 通過 |
| Docker build (backend) | ⏭️ 需在目標機器執行 |

---

## 7. 後續工作

| Phase | 內容 | 狀態 |
|-------|------|------|
| Phase 1 | 通訊骨幹 (KCP + ZMQ Gateway) | ✅ 已完成 |
| Phase 2 | 儲存管線 (QuestDB + Bridge + Grafana) | ✅ 已完成 |
| **Phase 3** | **邏輯與控制 (Digital Twin + WebSocket)** | **✅ 已完成** |
| Phase 4 | 整合測試 (SDR 實戰, 斷線測試) | 待開始 |
