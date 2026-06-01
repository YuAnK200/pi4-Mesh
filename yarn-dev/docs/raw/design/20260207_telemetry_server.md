這是一份基於 **C++ (Gateway) + ZeroMQ (IPC) + Python (Backend)** 架構的 **SDR 遙測與控制系統伺服器端 (Server-Side) 設計規劃書**。

本規劃書旨在打造一個**高韌性、低延遲、模組化**的地面站伺服器，專為不穩定的 **SDR (10Mbps) Mesh 網路** 設計。

---

# 專案規劃書：SDR 地面站遙測伺服器 (Telemetry Server)

## 1. 系統目標

建置一套能與多架無人機透過 SDR 鏈路進行 **KCP 通訊** 的地面站伺服器。

* **接入能力**：支援高併發 UDP/KCP 連線，並能容忍高丟包率環境。
* **解耦架構**：Gateway (C++) 與 Logic (Python) 分離，確保核心通訊不因業務邏輯錯誤而中斷。
* **即時性**：採用 ZeroMQ (IPC) 進行內部通訊，延遲低於 1ms。
* **資料保存**：完整記錄所有遙測數據至 Time-Series Database (InfluxDB) 以供日後分析或數位雙生回放。

---

## 2. 系統架構設計

系統分為三層：**接入層 (Gateway)**、**邏輯層 (Backend)**、**呈現層 (Presentation)**。

### 2.1 接入層 (C++ KCP Gateway)

* **角色**：前鋒 (Frontend)。
* **職責**：
* 管理 UDP Socket 與 KCP Session (握手、重傳、心跳)。
* 解包/封包 MessagePack 資料。
* **雙向轉發**：將無人機數據 `PUB` 給後端；接收後端指令 `PULL` 給無人機。


* **技術**：C++17, `libzmq` (cppzmq), `ikcp`, `msgpack-c` (or `nlohmann/json`).

### 2.2 邏輯層 (Python Backend Service)

* **角色**：中場/後衛 (Logic/Storage)。
* **職責**：
* **數位雙生狀態維護**：在記憶體中維護所有無人機的最新狀態 (`drones_state`)。
* **資料持久化**：寫入 InfluxDB。
* **指令邏輯**：接收 HTTP/WebSocket 指令，封裝後 `PUSH` 給 Gateway。
* **對外介面**：提供 WebSocket Server 給前端 (Foxglove/Web)。


* **技術**：Python 3.9+, `pyzmq`, `influxdb-client`, `websockets`, `aiohttp`.

### 2.3 呈現層 (Frontend - Optional)

* **角色**：使用者介面 (UI)。
* **職責**：即時顯示無人機位置、姿態、訊號品質；下達控制指令。
* **技術**：**Foxglove Studio** (推薦) 或自製 Web Dashboard (React/Vue)。

---

## 3. 模組詳細設計

### 3.1 C++ Gateway (gateway_main.cpp)

**核心功能：** 多執行緒 UDP Server，每個 KCP Session 獨立處理。

**ZMQ 通道定義：**

* **Telemetry (PUB)**: `ipc:///tmp/drone_telemetry.ipc`
* Topic: `""` (廣播所有)
* Payload: `[DroneID (4 bytes)] + [MessagePack Data]`


* **Command (PULL)**: `ipc:///tmp/drone_command.ipc`
* Payload: `[TargetID (4 bytes)] + [MessagePack Command]`



**關鍵邏輯：**

1. **Session Map**: `std::unordered_map<uint32_t, std::shared_ptr<KCPWrapper>> sessions;` (Key 為 Drone ID 或 IP:Port Hash)。
2. **Heartbeat**: 定期檢查 `last_packet_time`，超過 10 秒未收到資料則標記為斷線 (Offline)，並發送斷線事件給 Python。
3. **ZeroMQ Poller**: 同時監聽 UDP Socket (讀取 KCP) 和 ZMQ PULL Socket (讀取指令)。

### 3.2 Python Backend (backend.py)

**核心功能：** 異步 I/O (Asyncio) 處理 ZMQ 與 WebSocket。

**資料流：**

1. **ZMQ SUB** -> 解包 MsgPack -> 更新 `state_dict` -> 寫入 InfluxDB (Batch Write) -> 廣播給 WebSocket Clients。
2. **WebSocket (Command)** -> 驗證指令 -> 封裝 MsgPack -> **ZMQ PUSH** -> C++ Gateway。

**數位雙生狀態結構 (Memory):**

```python
drones = {
    "uav_01": {
        "ts": 1700012345.678,
        "bat": 95,
        "gps": {"lat": 24.123, "lon": 121.456, "alt": 100},
        "mesh": {"tq": 210, "neighbors": 3},
        "last_seen": 1700012345.678
    },
    # ...
}

```

---

## 4. 資料庫 schema 設計 (InfluxDB)

**Bucket**: `drone_telemetry`

**Measurement**: `status`

* **Tags (索引欄位)**: `drone_id`, `mesh_node_id`
* **Fields (數值欄位)**:
* `bat_level` (float)
* `lat`, `lon`, `alt` (float)
* `rssi`, `noise` (int)
* `batman_tq` (int)
* `tx_bitrate` (float)



---

## 5. 實施計畫 (Implementation Roadmap)

### Phase 1: 基礎通訊驗證 (Week 1)

* **目標**：C++ Gateway 能收到 KCP 封包並轉發給 Python。
* **工作**：
1. 撰寫 C++ Gateway 原型 (ZMQ PUB + KCP Server)。
2. 撰寫 Python Receiver (ZMQ SUB + Print)。
3. 使用 `kcp-client-demo` (模擬器) 發送假資料進行壓力測試。


* **產出**：能在 Python Console 看到源源不絕的 MessagePack 解碼資料。

### Phase 2: 狀態管理與儲存 (Week 2)

* **目標**：Python 能維護狀態並寫入資料庫。
* **工作**：
1. 架設 InfluxDB (Docker)。
2. 實作 Python `drones_state` 邏輯與 InfluxDB Write API。
3. 定義「斷線」邏輯 (Timeout handling)。


* **產出**：InfluxDB 裡有歷史數據，Grafana 能畫出電量曲線。

### Phase 3: 指令下發與 WebSocket (Week 3)

* **目標**：雙向控制。
* **工作**：
1. 實作 C++ ZMQ PULL 與 KCP Send。
2. Python 實作 WebSocket Server (給前端用)。
3. 定義指令協議 (Command Protocol)。


* **產出**：透過 `wscat` (WebSocket Tool) 發送 JSON 指令，C++ 端能收到並送出 UDP 封包。

### Phase 4: 整合測試 (Week 4)

* **目標**：全系統上線。
* **工作**：
1. 連接真實無人機 (SDR 鏈路)。
2. 對接 Foxglove Studio (Visualization)。
3. **斷線演練**：拔掉 SDR 天線，觀察系統行為 (是否 Crash? 重連是否正常?)。



---

## 6. 風險管理

| 風險 | 影響 | 對策 |
| --- | --- | --- |
| **ZMQ Buffer 溢出** | Python 處理太慢導致 C++ 記憶體暴增 | 設定 ZMQ `HWM` (High Water Mark)，例如 1000 筆。超過就丟棄舊資料 (遙測數據越新越重要)。 |
| **InfluxDB 寫入瓶頸** | 硬碟 IO 滿載 | Python 端啟用 **Batch Write** (每 100 筆或 1 秒寫入一次)，不要每筆都寫。 |
| **無人機 IP 變動** | KCP Session 失效 | KCP header 帶有 `conv_id` (Conversation ID)。C++ Gateway 應以此 ID 識別 Session，而非單純依賴 IP:Port。 |

---

## 7. 硬體需求建議 (Server)

* **CPU**: 4 Cores+ (C++ Gateway 單核跑不滿，但 Python + InfluxDB 需要多核)。
* **RAM**: 8GB+ (InfluxDB 吃記憶體)。
* **Disk**: SSD 256GB+ (Time-Series Data 寫入量大)。
* **OS**: Ubuntu 22.04 LTS / Debian 12 (Bookworm)。

---

這份規劃書確保了您的 Server 端架構清晰、職責分明，且充分利用了 C++ 的效能與 Python 的靈活性，同時透過 ZMQ 實現了完美的解耦。您可以直接依此進行開發。
