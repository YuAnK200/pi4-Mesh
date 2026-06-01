# Phase 3 + Frontend 實作報告：邏輯層、WebSocket Backend、Angular Mesh UI

> **日期**: 2026-03-01
> **參考**: `docs/20260208_telemetry_server_v2.md` Phase 3
> **前置**: Phase 2 報告 `docs/20260227_telemetry_server_v2_phase2_report.md`

---

## 1. 本次完成範圍

| 項目 | 狀態 |
|------|------|
| Python Backend (Digital Twin + WebSocket) | ✅ 已完成 |
| Angular 前端 (Dashboard + Topology + Management + Alarms) | ✅ 已完成 |
| Gateway C++ 修改 | ⏭️ 不需要 (Phase 1 已實作 ZMQ PULL→KCP Send) |

---

## 2. 系統架構（最新）

```
  Gateway 機器                     Storage / UI 機器
┌─────────────────┐             ┌──────────────────────────────────────┐
│  sdr_server     │             │  zmq-bridge (Docker)                 │
│  ZMQ PUB :5556 ─┼─SUB───────►│    ZMQ SUB → ILP → QuestDB          │
│                 │             │                                      │
│  ZMQ PULL :5555◄┼─PUSH───────┤  backend (Docker)                    │
│                 │  (commands) │    ZMQ SUB → Digital Twin (RAM)      │
└─────────────────┘             │    WebSocket :8765                   │
                                │      /ws/state → push fleet state   │
                                │      /ws/cmd ← recv commands        │
                                │                                      │
                                │  QuestDB :9000 (Web Console)         │
                                │  Grafana  :3000 (Dashboard)          │
                                └──────────────────────────────────────┘
                                              ▲
                                              │ WebSocket
                  ┌───────────────────────────┘
                  │
         Angular Frontend (ng serve :4200)
           ├── Dashboard   — 無人機卡片列表
           ├── Topology    — D3.js mesh 拓撲圖
           ├── Management  — 指令下發 + 角色設定
           └── Alarms      — 告警列表
```

---

## 3. 新增 / 修改檔案清單

### 3.1 Python Backend (`deploy/backend/`)

| 檔案 | 說明 |
|------|------|
| `backend.py` | asyncio 主程式：啟動 ZMQ recv loop + WS server + state broadcast |
| `digital_twin.py` | `DigitalTwin` class — 記憶體維護所有無人機即時狀態 |
| `ws_server.py` | WebSocket server — `/ws/state` 推播、`/ws/cmd` 指令接收 |
| `zmq_handler.py` | ZMQ SUB (telemetry + cmd_resp) + ZMQ PUSH (commands) |
| `Dockerfile` | Python 3.11-slim 容器 |
| `requirements.txt` | `pyzmq>=25.0`, `websockets>=12.0` |

### 3.2 Angular Frontend (`frontend/`)

| 檔案 | 說明 |
|------|------|
| `src/app/models/drone.model.ts` | 共用 TypeScript types：DroneState, FleetState, Alarm, TopoNode 等 |
| `src/app/services/websocket.service.ts` | WebSocket /ws/state 自動重連 (rxjs webSocket) |
| `src/app/services/command.service.ts` | WebSocket /ws/cmd 指令發送 |
| `src/app/services/drone-state.service.ts` | Fleet state store + D3 topology builder + alarm generator |
| `src/app/components/navbar/` | 導覽列 (routes + 連線狀態 + alarm badge) |
| `src/app/pages/dashboard/` | Dashboard — drone 卡片 (TQ, neighbors, online 狀態) |
| `src/app/pages/topology/` | Topology — D3.js force-directed graph (拖曳/縮放/TQ 著色) |
| `src/app/pages/manage/` | Management — 指令面板 + Leader/Follower 角色 + Quick Actions |
| `src/app/pages/alarms/` | Alarms — severity 色彩告警列表 + acknowledge |
| `src/styles.scss` | 全域 dark mode 主題 (CSS variables) |

### 3.3 修改的既有檔案

| 檔案 | 變更 |
|------|------|
| `deploy/docker-compose.yml` | 新增 `backend` service (port 8765) |
| `deploy/.env.example` | 新增 `ZMQ_CMD_ENDPOINT`, `WS_PORT` 等 |
| `deploy/tests/requirements.txt` | 新增 `websockets>=12.0` |
| `deploy/tests/test_backend.py` | Backend 整合測試 (WS state + cmd) |
| `docs/20260208_telemetry_server_v2.md` | Phase 3 → ✅ 已完成 |
| `docs/20260228_telemetry_server_v2_phase3_report.md` | Phase 3 Backend 報告 |

---

## 4. 環境與設定

### 4.1 Backend 環境變數

| 變數 | 預設值 | 說明 |
|------|--------|------|
| `ZMQ_ENDPOINT` | `tcp://host.docker.internal:5556` | Gateway ZMQ PUB |
| `ZMQ_CMD_ENDPOINT` | `tcp://host.docker.internal:5555` | Gateway ZMQ PULL |
| `WS_HOST` | `0.0.0.0` | WebSocket bind address |
| `WS_PORT` | `8765` | WebSocket port |
| `STATE_BROADCAST_INTERVAL_MS` | `100` | 推播間隔 (ms) |
| `STALE_DRONE_TIMEOUT_S` | `60` | 離線判定秒數 |

### 4.2 Angular 前端

| 項目 | 值 |
|------|-----|
| Angular 版本 | 19.x |
| Node 版本 | 22.x |
| 額外依賴 | `d3`, `@types/d3` |
| WebSocket 目標 | `ws://localhost:8765` (可在 `websocket.service.ts` 修改) |
| Dev server | `ng serve` → `http://localhost:4200` |

---

## 5. 部署步驟

### Docker Compose (Backend + Storage)

```bash
cd sdr-telemetry/deploy
cp .env.example .env
vim .env  # 設定 ZMQ_ENDPOINT 和 ZMQ_CMD_ENDPOINT

# 啟動 4 容器：QuestDB + zmq-bridge + Grafana + backend
docker compose up -d
docker compose ps
```

### Angular 前端 (開發模式)

```bash
cd sdr-telemetry/frontend
npm install     # 首次
npx ng serve    # → http://localhost:4200
```

### 端到端測試

```bash
# Terminal 1: 模擬 Gateway ZMQ PUB
cd sdr-telemetry/deploy/tests
python3 test_publish.py --bind tcp://0.0.0.0:5556 --drones 3

# Terminal 2: 啟動 Backend (native 模式)
cd sdr-telemetry/deploy/backend
ZMQ_ENDPOINT=tcp://127.0.0.1:5556 ZMQ_CMD_ENDPOINT=tcp://127.0.0.1:5555 python3 backend.py

# Terminal 3: Angular
cd sdr-telemetry/frontend && npx ng serve

# Terminal 4: 整合測試
cd sdr-telemetry/deploy/tests
python3 test_backend.py --ws ws://127.0.0.1:8765
```

---

## 6. 驗證結果

| 項目 | 狀態 |
|------|------|
| Backend Python 語法 (5 files) | ✅ 通過 |
| Docker Compose config | ✅ 通過 |
| Angular `ng build` | ✅ 通過 (106 KB gzipped, 5s) |

---

## 7. 接續工作建議 (Phase 4 及後續)

### 7.1 Phase 4: 整合測試 (SDR 實戰)

根據 `20260208_telemetry_server_v2.md` 規劃：

- [ ] 接上真實 batman-adv 數據（取代 `test_publish.py` 模擬資料）
- [ ] **斷線測試**：拔掉天線 10 秒再接上，驗證：
  - Digital Twin 狀態切換 (online → offline → online)
  - Alarms 頁面顯示離線告警
  - QuestDB 歷史資料不中斷
- [ ] Foxglove Studio 連線驗證 (如需保留)

### 7.2 Frontend 可增強項目

| 功能 | 優先級 | 說明 |
|------|--------|------|
| **WebSocket 目標設定 UI** | 高 | Settings 頁面讓 user 改 WS URL，不用改 code |
| **Topology IP 匹配** | 高 | 目前拓撲圖用 MAC address 作 link target，需要 MAC → IP mapping 才能畫出正確的 drone-to-drone 連線 |
| **指令回應顯示** | 中 | `/ws/cmd` 目前只收到 ACK，需 Backend 轉發 `cmd_resp` 到 cmd WS 讓前端顯示結果 |
| **Grafana 嵌入** | 中 | 用 iframe 嵌入 Grafana panel 到 Dashboard 頁面 |
| **歷史 TQ 圖表** | 低 | 連 QuestDB REST API 查歷史 TQ，用 Chart.js/ngx-charts 顯示 |
| **Angular production build + Docker** | 低 | 加一個 nginx 容器 serve 靜態檔，部署到 Docker Compose |

### 7.3 Backend 可增強項目

| 功能 | 說明 |
|------|------|
| **cmd_resp 轉發** | ZMQ SUB `cmd_resp` → 轉發到對應的 `/ws/cmd` client |
| **REST API** | 加 `aiohttp` 提供 REST endpoint (GET /api/drones, GET /api/alarms) |
| **Alarm 持久化** | 目前 alarms 在前端記憶體產生，可改為 Backend 端統一產生並存入 QuestDB |
| **set_role 實作** | 目前 `set_role` action 只透傳為 CMD_REQUEST，需在 drone 端實作 `batctl gw_mode server/client` |

---

## 8. 程式碼入口參考

| 看什麼 | 去哪裡 |
|--------|--------|
| Backend 主程式 | `deploy/backend/backend.py` |
| Digital Twin 邏輯 | `deploy/backend/digital_twin.py` |
| WebSocket 路由 | `deploy/backend/ws_server.py` → `_handler()` |
| ZMQ 處理 | `deploy/backend/zmq_handler.py` → `recv_loop()` |
| Angular 路由 | `frontend/src/app/app.routes.ts` |
| 全域樣式/主題 | `frontend/src/styles.scss` |
| D3 拓撲圖 | `frontend/src/app/pages/topology/topology.component.ts` → `updateGraph()` |
| State 管理 | `frontend/src/app/services/drone-state.service.ts` |
| Docker Compose | `deploy/docker-compose.yml` |
| Gateway C++ 入口 | `src/server/main.cpp` (不需修改) |
