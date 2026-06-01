這是一份經過優化，採用 **「Telegraf 高效寫入流」** 與 **「C++ Gateway 純淨通訊流」** 的最終版架構設計與專案計劃書。

這套架構完美解決了您擔心的 **Blocking I/O** 問題，並實現了 **通訊 (Gateway)**、**儲存 (Storage)** 與 **業務邏輯 (Logic)** 的極致解耦。

---

### 1. 系統架構圖 (System Architecture)

**架構核心變革：**

1. **資料分流 (Fork)**：C++ Gateway 將資料吐給 ZMQ (IPC) 後，資料流分為兩路。
* **路徑 A (儲存)**：**Telegraf** 直接讀取 ZMQ 並批次寫入 InfluxDB (極致效能，無須寫 Code)。
* **路徑 B (邏輯)**：**Python** 讀取 ZMQ 更新數位雙生狀態，並推播給前端 (靈活業務)。


2. **Gateway 零負擔**：C++ Gateway 完全不碰 HTTP 或 Database，只專注於 UDP/KCP 與 ZMQ。

---

# 專案計劃書：SDR 高韌性 Mesh 遙測與控制系統 (Telegraf Edition)

## 1. 專案概述

本計畫旨在為 SDR (10Mbps) 環境下的無人機群建置一套高頻寬利用率、低延遲的遙測系統。透過 **C++ KCP** 確保鏈路韌性，利用 **ZeroMQ (IPC)** 進行地面站內部的高速資料交換，並引入 **Telegraf** 實現零程式碼的高效資料庫寫入。

## 2. 技術棧選型

| 層級 | 組件 | 技術/工具 | 關鍵特性 |
| --- | --- | --- | --- |
| **無人機端** | **Agent** | **C++17 (Buildroot)** | `libnl` (Netlink), `ikcp`, `nlohmann/json` (MsgPack) |
| **傳輸層** | **Protocol** | **KCP over UDP** | Turbo 模式 (無壅塞控制)，FEC (前向糾錯) |
| **地面站接入** | **Gateway** | **C++17** | `libzmq` (PUB/PULL), 多執行緒 UDP Server |
| **資料管線** | **Pipeline** | **ZMQ Bridge (Python)** | `pyzmq` (ZMQ SUB), `questdb` (ILP write), Docker 部署 |
| **業務邏輯** | **Backend** | **Python 3.11+** | `asyncio`, `pyzmq`, `websockets` (Digital Twin State, WebSocket Server) |
| **資料儲存** | **DB** | **QuestDB 8.x** | Time-Series Database, SQL 查詢, ILP 高速寫入 |
| **前端呈現** | **UI** | **Foxglove Studio** | 3D 姿態顯示, 即時圖表, 指令下發 |
| **視覺化** | **Dashboard** | **Grafana 11.x** | QuestDB plugin, SQL 查詢, 即時圖表 |

---

## 3. 詳細模組設計

### 3.1 無人機端 (UAV Client)

* **功能**：蒐集 Batman-adv (TQ, Originators) 與 Wi-Fi (RSSI) 資訊。
* **優化**：
* 使用 `popen("batctl -f json o")` 快速獲取路由表。
* 序列化採用 **MessagePack** (比 JSON 小 30-50%)。
* KCP 設定 `nodelay=1, interval=10, resend=2, nc=1` (SDR 專用參數)。



### 3.2 地面站接入層 (C++ Gateway)

* **職責**：純粹的協議轉換器 (UDP <-> ZMQ)。
* **ZMQ 模型**：
* **PUB Socket** (`tcp://0.0.0.0:5556`): 廣播收到的遙測資料（允許遠端 SUB）。
* **PULL Socket** (`tcp://127.0.0.1:5555`): 接收 Python CLI 發來的控制指令。


* **特點**：不含任何 HTTP Client 程式碼，確保 UDP Loop 不被阻塞。

### 3.3 資料儲存層 (ZMQ Bridge + QuestDB)

* **職責**：將遙測資料寫入 QuestDB 時序資料庫。
* **ZMQ Bridge (Python 容器)**：
    * ZMQ SUB 訂閱 Gateway PUB 的 `telemetry` topic。
    * 解析 JSON envelope → 展開巢狀 batman-adv 資料。
    * 透過 ILP (InfluxDB Line Protocol) TCP:9009 批次寫入 QuestDB。
    * 與 Phase 3 Python Backend (Digital Twin) 完全解耦。
* **QuestDB**：
    * Web Console + ILP 寫入: port 9000
    * PostgreSQL wire (SQL 查詢): port 8812
    * ILP TCP (高效寫入): port 9009
* **部署方式**：Docker Compose (`sdr-telemetry/deploy/`)。



### 3.4 業務邏輯層 (Python Backend)

* **職責**：
1. **數位雙生 (Digital Twin)**：訂閱 ZMQ，在記憶體維護所有無人機即時狀態。
2. **前端介接**：WebSocket Server (`ws://0.0.0.0:8765`)，`/ws/state` 即時狀態推送，`/ws/cmd` 指令接收。
3. **指令路由**：收到前端指令 -> 轉為 JSON -> **ZMQ PUSH** 給 Gateway。
* **部署方式**：Docker 容器 (`sdr-telemetry/deploy/backend/`)。



---

## 4. 資料流向 (Data Flow)

### 上行鏈路 (Telemetry)

1. **UAV**: 採集 Batman 數據 -> JSON -> KCP Send.
2. **SDR Link**: 傳輸 (可能掉包/重傳).
3. **Gateway (C++)**: 收到 UDP -> KCP 還原數據 -> **ZMQ PUB** (`tcp://0.0.0.0:5556`).
4. **ZMQ Bridge**: ZMQ SUB -> ILP Batch -> **QuestDB** (歷史存檔) -> **Grafana** (視覺化).
5. **Python**: ZMQ SUB -> 更新 RAM State -> **WebSocket** -> **Foxglove** (即時顯示).

### 下行鏈路 (Command & Control)

1. **User**: Foxglove 點擊 "Return to Home".
2. **Python**: 收到 WebSocket 指令 -> MsgPack -> **ZMQ PUSH**.
3. **Gateway (C++)**: ZMQ PULL -> 找到對應 KCP Session -> KCP Send.
4. **UAV**: 收到 KCP -> 解析指令 -> 執行 `RTH`.

---

## 5. 執行階段規劃 (Roadmap)

### Phase 1: 通訊骨幹 ✅ 已完成

* **目標**：打通 UAV 到 Gateway 的 KCP 鏈路。
* **產出**：
    * 多無人機 KCPServer (conv demux)、自動註冊、遠端指令執行。
    * Gateway ZMQ PUB/PULL 雙向通訊。
    * Python CLI (`sdr_cli.py`) 可下發指令。
* **詳見**：`docs/20260210_remote_command_system_plan_v2.md`



### Phase 2: 儲存管線 ✅ 已完成 (2026-02-27)

* **目標**：資料落地。
* **技術選型變更**：
    * ~~Telegraf~~ → **ZMQ Bridge (Python)**：Telegraf 不支援 ZMQ PUB/SUB multipart。
    * ~~InfluxDB~~ → **QuestDB**：零配置、SQL 查詢、ILP 高速寫入。
* **部署**：Docker Compose (`sdr-telemetry/deploy/`)，含 QuestDB + ZMQ Bridge + Grafana。
* **產出**：無人機一開機，QuestDB 就自動出現數據，Grafana 可以畫圖。
* **詳見**：`docs/20260227_telemetry_server_v2_phase2_report.md`

### Phase 3: 邏輯與控制 ✅ 已完成 (2026-02-28)

* **目標**：雙向控制與前端。
* **工作**：
    * Python Backend (asyncio) — Digital Twin 狀態管理、WebSocket Server。
    * WebSocket：`/ws/state` 即時推播、`/ws/cmd` 指令路由。
    * Gateway ZMQ PULL → KCP Send 已在 Phase 1 實作。
* **產出**：Foxglove Studio 能看到飛機在移動，並能發送指令。
* **詳見**：`docs/20260228_telemetry_server_v2_phase3_report.md`

### Phase 4: 整合測試 (Week 4)

* **目標**：SDR 實戰。
* **工作**：
* 整合 Batman-adv 真實數據。
* **斷線測試**：拔掉天線 10 秒再接上，驗證重連機制與數位雙生狀態恢復。



---

## 6. 給開發者的備忘錄 (Checklist)

1. **Gateway 編譯**：確保 C++ 專案連結了 `libzmq` 和 `libkcp` (或 include `ikcp.c`)。
2. **ZMQ 版本**：Server 端確保 Python (`pyzmq`) 和 C++ (`cppzmq`) 使用相容的 ZMQ 版本 (通常 4.x 都沒問題)。
3. **ZMQ PUB 綁定**：`server.json` 中 `pub_endpoint` 需設為 `tcp://0.0.0.0:5556` 以允許遠端 Bridge 訂閱。
4. **QuestDB 部署**：`sdr-telemetry/deploy/` 下 `docker compose up -d` 即可啟動 QuestDB + Bridge + Grafana。
5. **JSON 結構一致性**：Client (C++) 的 `BatmanCollector::toJson()` 輸出與 Bridge 的解析邏輯必須對齊。

這套架構將 **效能 (C++ Gateway)** 、**高速儲存 (QuestDB)** 與 **開發速度 (Python)** 發揮到極致，是目前針對 SDR Mesh 網路最優的解決方案。

