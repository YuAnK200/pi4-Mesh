# Phase 2 實作報告：儲存管線 — QuestDB + ZMQ Bridge + Grafana

> **日期**: 2026-02-27
> **Commit**: `8ed1aba6` — `feat: Phase 2 storage pipeline — QuestDB + ZMQ Bridge + Grafana`
> **參考**: `docs/20260208_telemetry_server_v2.md` Phase 2

---

## 1. 目標

依據 `20260208_telemetry_server_v2.md` Phase 2「儲存管線」，在獨立機器上部署時序資料庫與視覺化工具，讓無人機遙測資料自動落地存檔，實現即時與歷史資料查詢。

---

## 2. 技術選型變更

原架構文件規劃使用 Telegraf + InfluxDB，實作時因技術限制進行了以下調整：

| 項目 | 原規劃 | 實際選用 | 變更原因 |
|------|--------|----------|----------|
| 資料管線 | Telegraf (`socket_listener`) | **ZMQ Bridge (Python)** | Telegraf 無 ZMQ 原生 input plugin，不支援 ZMQ multipart framing 與 topic filtering |
| 資料庫 | InfluxDB v2 | **QuestDB 8.x** | 零配置啟動、標準 SQL 查詢（不需學 Flux）、ILP 高速寫入、內建 Web Console |
| 視覺化 | Grafana | **Grafana 11.4** (不變) | 搭配 QuestDB 官方 plugin，SQL 直查 |

---

## 3. 架構

```
  Gateway 機器                     Docker Compose 機器
┌─────────────────┐             ┌────────────────────────────────┐
│  sdr_server     │             │  zmq-bridge (Python container) │
│  ZMQ PUB :5556 ─┼──SUB──────►│    ZMQ SUB → ILP write         │
│                 │             │           │                    │
└─────────────────┘             │           ▼                    │
                                │  QuestDB             :9000     │
                                │    Web Console + ILP :9009     │
                                │    PG wire    :8812            │
                                │           │                    │
                                │           ▼                    │
                                │  Grafana             :3000     │
                                │    (QuestDB plugin)            │
                                └────────────────────────────────┘
```

**設計要點**：儲存 (Bridge → QuestDB) 與業務邏輯 (Phase 3 Digital Twin) 完全解耦。Bridge 掛掉不影響即時顯示，Backend 掛掉不影響歷史資料儲存。

---

## 4. 異動清單

### 4.1 新增檔案

| 檔案 | 說明 |
|------|------|
| `deploy/docker-compose.yml` | 三容器定義：QuestDB 8.2.3 + zmq-bridge + Grafana 11.4.0 |
| `deploy/.env.example` | 環境變數範本（ZMQ endpoint、Grafana 帳密）|
| `deploy/grafana/provisioning/datasources/questdb.yml` | Grafana 自動 provision QuestDB datasource |
| `deploy/zmq-bridge/Dockerfile` | Python 3.11-slim bridge 容器 |
| `deploy/zmq-bridge/bridge.py` | ZMQ SUB → 解析 telemetry JSON → ILP 寫入 QuestDB |
| `deploy/zmq-bridge/requirements.txt` | `pyzmq>=25.0`, `questdb>=2.0.0` |
| `deploy/tests/test_publish.py` | 模擬 Gateway ZMQ PUB，產生假 batman-adv 遙測 |
| `deploy/tests/test_write_questdb.py` | ZMQ SUB → 寫入 QuestDB → SQL 查詢驗證 |
| `deploy/tests/requirements.txt` | 測試腳本依賴 |

### 4.2 修改檔案

| 檔案 | 變更內容 |
|------|----------|
| `configs/server.json` | ZMQ PUB bind `tcp://127.0.0.1:5556` → `tcp://0.0.0.0:5556` |

---

## 5. ZMQ Bridge 設計

### 5.1 資料流

```
Gateway ZMQ PUB
    │
    │ multipart: ["telemetry", JSON envelope]
    ▼
ZMQ Bridge (zmq.SUB)
    │
    │ JSON envelope: {type:1, source:"10.0.0.101", payload:{...}}
    │
    │ 解析 payload → 展開巢狀結構
    ▼
QuestDB (ILP TCP:9009)
    │
    │ 自動建表，每個 batman 資料類型一張表
    ▼
batman_originators, batman_neighbors, drone_status ...
```

### 5.2 Data Point 映射

Bridge 將 batman-adv 巢狀 JSON 展開為 QuestDB 表：

| Table | Symbol Columns (indexed) | Value Columns |
|-------|--------------------------|---------------|
| `batman_originators` | `source_ip`, `orig_address`, `neigh_address`, `hard_ifname`, `mesh_iface` | `tq`, `throughput`, `last_seen_msecs`, `best` |
| `batman_neighbors` | `source_ip`, `neigh_address`, `hard_ifname`, `mesh_iface` | `throughput`, `last_seen_msecs` |
| `batman_trans_global` | `source_ip`, `tt_address`, `orig_address`, `mesh_iface` | `tt_vid`, `tt_ttvn`, `tt_crc32`, `tt_flags`, `best` |
| `batman_trans_local` | `source_ip`, `tt_address`, `mesh_iface` | `tt_vid`, `tt_crc32`, `tt_flags` |
| `drone_status` | `source_ip`, `mesh_iface` | `originators_ok`, `neighbors_ok`, `trans_global_ok`, `trans_local_ok`, `originator_count`, `neighbor_count` |

### 5.3 容錯機制

- QuestDB 斷線時自動重連（5 秒間隔）
- ZMQ recv timeout (2 秒) 確保 graceful shutdown
- 每 30 秒輸出 stats log

---

## 6. 測試腳本

### `test_publish.py`

模擬 Gateway ZMQ PUB，產生假的多台無人機 batman-adv 遙測資料。

```bash
python3 test_publish.py --bind tcp://0.0.0.0:5556 --drones 3 --interval 1
```

- 可指定無人機數量 (`--drones`) 和發布頻率 (`--interval`)
- JSON 格式與真實 Gateway 完全一致

### `test_write_questdb.py`

獨立驗證：ZMQ SUB → 寫入 QuestDB → 用 REST SQL 查詢驗證。

```bash
python3 test_write_questdb.py \
  --zmq tcp://127.0.0.1:5556 \
  --questdb-host <docker_machine> \
  --count 10
```

驗證內容：
- 各 table 的 row count
- Sample data 輸出
- ✅/❌ 結果判定

---

## 7. 部署步驟

```bash
# 1. 在目標機器上
cd sdr-telemetry/deploy
cp .env.example .env
vim .env  # 設定 ZMQ_ENDPOINT=tcp://<gateway_ip>:5556

# 2. 啟動
docker compose up -d
docker compose ps    # 確認 3 容器 healthy

# 3. 測試
cd tests && pip install -r requirements.txt
# Terminal 1: 模擬 Gateway
python3 test_publish.py --bind tcp://0.0.0.0:5556 --drones 3
# 觀察 Bridge log
docker compose logs -f zmq-bridge

# 4. 驗證
# QuestDB Web Console: http://<machine>:9000
#   SELECT * FROM batman_originators LIMIT 10;
#   SELECT source_ip, avg(tq) FROM batman_originators SAMPLE BY 1s;
# Grafana: http://<machine>:3000 → Explore → QuestDB → SQL
```

---

## 8. 驗證結果

| 項目 | 狀態 |
|------|------|
| Docker Compose config 驗證 | ✅ 通過 |
| `bridge.py` Python 語法 | ✅ 通過 |
| `test_publish.py` Python 語法 | ✅ 通過 |
| `test_write_questdb.py` Python 語法 | ✅ 通過 |
| Git commit | ✅ `8ed1aba6` (10 files, +597 -1) |
| Docker build (zmq-bridge) | ⏭️ 需在目標機器執行 |

---

## 9. 後續工作

| Phase | 內容 | 狀態 |
|-------|------|------|
| Phase 1 | 通訊骨幹 (KCP + ZMQ Gateway) | ✅ 已完成 |
| **Phase 2** | **儲存管線 (QuestDB + Bridge + Grafana)** | **✅ 已完成** |
| Phase 3 | 邏輯與控制 (Python Backend, Digital Twin, WebSocket) | 待開始 |
| Phase 4 | 整合測試 (SDR 實戰, 斷線測試) | 待開始 |
