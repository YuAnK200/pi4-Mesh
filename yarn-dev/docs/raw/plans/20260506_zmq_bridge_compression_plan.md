# ZMQ Bridge Compression Plan (sdr_server → zmq-bridge / backend)

**Date:** 2026-05-06
**Status:** Draft
**Scope:** 把 `sdr_server` 透過 ZMQ PUB 送出的 TELEMETRY 從 plain JSON 改為與 KCP 同款的 `ZSTD_MSGPACK`，讓 `zmq-bridge` / `backend` 可在跨機器部署時節省頻寬
**Related:**
- `20260507_kcp_payload_compression_plan.md`（KCP 端 V2 已完成 — 提供 wire format + C++ 實作）
- `20260506_gps_udp_integration_plan.md`（FC telemetry 加入後 payload 持續長大）

---

## 1. Background

### 1.1 現況

```diagram
                     KCP (zstd-msgpack)        ZMQ PUB :5556 (JSON ❌)         ILP/HTTP
sdr_client (drone) ──────────────▶ sdr_server ───────────────────▶ zmq-bridge ───────▶ QuestDB
                                       │                                ▲
                                       │                                │ JSON 同網段
                                       └────────────▶ backend (WS) ◀────┘
                                                  ZMQ PUB :5556 (JSON ❌)
```

`src/server/main.cpp:178-181` 寫死 `WireFormat::JSON`：

```cpp
pub.send(zmq::buffer(topic), zmq::send_flags::sndmore);
// ZMQ downstream (zmq-bridge / backend / Grafana) consumes JSON.
pub.send(zmq::buffer(msg->serialize(sdr::WireFormat::JSON)),
         zmq::send_flags::dontwait);
```

`deploy/zmq-bridge/bridge.py` 直接 `json.loads(msg_json)`（line ~42）。
`deploy/backend/zmq_handler.py` 同樣假設是 JSON。

### 1.2 為什麼要改

兩個情境：
1. **跨機器部署**：ground station 把 `sdr_server` 跑在前端電腦（靠近天線），把 `zmq-bridge` + `questdb` + `backend` 放後端機房。中間若是 4G modem / 衛星回程 / VPN tunnel，頻寬寶貴。
2. **多 subscriber 放大效應**：ZMQ PUB 一份 message 會送給每個 subscriber（目前 bridge + backend）。N 個 sub → N×size 的下行頻寬（PUB 端）/ 各自 size 的入頻寬（SUB 端）。Payload 變大效應 ×N。

### 1.3 Sizing 估算（含 FC telemetry V1）

從 `20260507_kcp_payload_compression_plan.md §9` 實測表 + 加上 `20260506_gps_udp_integration_plan.md §3.5` FC payload：

| 場景 | JSON | MSGPACK | ZSTD_MSGPACK | 備註 |
|---|---:|---:|---:|---|
| 12-orig + 8-neigh + net_stats（KCP V2 實測）| 2002 B | 1572 B | 334 B | baseline |
| + wifi_stats（4 stations RSSI）| ~2400 B | ~1900 B | ~400 B | 估算 |
| + FC telemetry（gps + battery）| ~2600 B | ~2050 B | ~430 B | 加 ~200 B raw |
| **預估 V1+FC 上限**（單 drone、5Hz 上報）| **~2.6 KB** | **~2.0 KB** | **~0.43 KB** | **6x 壓縮** |

10 drones × 5 Hz × 2.6 KB = **130 KB/s** (JSON) vs **21.5 KB/s** (zstd) → 跨機器時差 100+ KB/s。

---

## 2. Scope

✅ V1（本 plan）
- [ ] `sdr_server` ZMQ PUB 預設改用 `WireFormat::ZSTD_MSGPACK`，可被 env / config 覆寫
- [ ] `deploy/zmq-bridge/bridge.py` 加入 wire format 自動偵測 + 解壓邏輯（與 C++ `Message::deserialize` 對齊）
- [ ] `deploy/backend/zmq_handler.py` 同步加入解壓
- [ ] Python 端共用一個 `wire_codec.py`（msgpack / zstd 解碼），避免兩處 drift
- [ ] `requirements.txt` 加 `msgpack>=1.0` + `zstandard>=0.22`
- [ ] 環境變數：`SDR_ZMQ_WIRE_FORMAT=json|msgpack|zstd_msgpack`（server / bridge / backend 都讀），預設 `zstd_msgpack`
- [ ] 端對端驗證：壓縮 / 不壓縮兩個模式都跑得起來，QuestDB 寫入欄位數一致
- [ ] tcpdump 在 ZMQ 介面量測，確認 byte/s 下降比例

❌ 不做（留 V2 / 後續）
- ZMQ over TLS / encryption（壓縮與加密正交）
- 改 ZMQ topology（PUB/SUB → ROUTER/DEALER 之類）
- ILP write 端的壓縮（QuestDB 自己負責）
- WS 端對 frontend 的壓縮（permessage-deflate 已 by browser）
- 把 backend.py 的 internal data structures 改 binary

---

## 3. Wire Format（複用 KCP V2 的設計）

直接沿用 `src/common/message.hpp` 的 `WireFormat` 與 magic byte 設計，**不引入新 format**：

| Format | First byte | 說明 |
|---|---|---|
| JSON | `'{'` (0x7B) | 直接 `json.loads` |
| MSGPACK | 0xDE / 0xDF / 0x80–0x8F (msgpack map header) | `msgpack.unpackb` |
| ZSTD_MSGPACK | **0xC2** (magic) | 跳過 magic byte → `zstd.decompress()` → `msgpack.unpackb` |

C++ 端 `Message::deserialize()` 的 sniff 邏輯就是這套（見 `src/common/message.cpp`），Python 端複製一份即可。

> 為什麼選 0xC2 當 magic：
> - JSON 永遠以 `{` (0x7B) 開頭
> - msgpack map 以 0x80–0x8F (fixmap) / 0xDE / 0xDF 開頭
> - 0xC2 在 msgpack 是「false」標記，但完整 message 不會以 bare false 開頭
> - zstd raw frame magic 是 0x28 0xB5 0x2F 0xFD — 不直接外露，被 0xC2 包起來

**Server 端複用既有實作**：

```cpp
// src/server/main.cpp（修改）
const auto fmt = config.zmq_wire_format;  // 從 ServerConfig / env 讀
pub.send(zmq::buffer(msg->serialize(fmt)), zmq::send_flags::dontwait);
```

---

## 4. Implementation Detail

### 4.1 Server side（C++）

**`src/common/types.hpp`** — `ServerConfig` 加：

```cpp
// "json" | "msgpack" | "zstd_msgpack" (default)
std::string zmq_wire_format = "zstd_msgpack";
```

**`src/common/config.cpp`** — `loadServerConfig()` 解析：

```cpp
auto zmq_section = j.value("zmq", nlohmann::json::object());
cfg.zmq_wire_format = zmq_section.value("wire_format", "zstd_msgpack");

// env override
if (const char* env = std::getenv("SDR_ZMQ_WIRE_FORMAT")) {
    cfg.zmq_wire_format = env;
}
```

**`src/server/main.cpp`** — 在迴圈外算一次 enum：

```cpp
sdr::WireFormat zmq_fmt = sdr::WireFormat::ZSTD_MSGPACK;
if (config.zmq_wire_format == "json")          zmq_fmt = sdr::WireFormat::JSON;
else if (config.zmq_wire_format == "msgpack")  zmq_fmt = sdr::WireFormat::MSGPACK;
spdlog::info("[Gateway] ZMQ PUB wire format: {}", config.zmq_wire_format);
```

把 line 180 的 `WireFormat::JSON` 換成 `zmq_fmt`。

**`configs/server.json`**：

```json
"zmq": {
  "pull_endpoint": "tcp://127.0.0.1:5555",
  "pub_endpoint":  "tcp://127.0.0.1:5556",
  "wire_format":   "zstd_msgpack"
}
```

### 4.2 Bridge / Backend side（Python）

**新檔 `deploy/common/wire_codec.py`**（symlink 或 copy 到 `zmq-bridge/` 與 `backend/`）：

```python
"""
Wire codec compatible with C++ src/common/message.cpp Message::deserialize().
Auto-sniffs first byte: '{' = JSON, 0xC2 = ZSTD_MSGPACK, else = MSGPACK.
"""
import json
import msgpack
import zstandard as zstd

_DCTX = zstd.ZstdDecompressor()
# Reject bombs: 8 MB upper bound matches C++ side.
_MAX_DECOMPRESSED = 8 * 1024 * 1024

def decode(buf: bytes) -> dict:
    if not buf:
        raise ValueError("empty buffer")
    first = buf[0]
    if first == 0x7B:          # '{' — JSON
        return json.loads(buf)
    if first == 0xC2:          # ZSTD_MSGPACK magic
        raw = _DCTX.decompress(buf[1:], max_output_size=_MAX_DECOMPRESSED)
        return msgpack.unpackb(raw, raw=False, strict_map_key=False)
    # Otherwise treat as plain msgpack (fixmap / map16 / map32 header)
    return msgpack.unpackb(buf, raw=False, strict_map_key=False)
```

> Decompressor 是 stateless 可共用，但 `zstd.ZstdDecompressor` 是 thread-safe 的；bridge / backend 各自用一個 module-level 實例即可。

**`deploy/zmq-bridge/bridge.py`** — `process_telemetry()` 改：

```python
from wire_codec import decode

def process_telemetry(sender, raw_bytes):  # 原為 msg_json: str
    try:
        msg = decode(raw_bytes)
    except Exception as e:
        print(f"[Bridge] decode error: {e}", flush=True)
        return 0
    payload = msg.get("payload", {})
    ...  # 後面照舊
```

main loop 收 ZMQ：原本是 `recv_string()` → 改 `recv()`（bytes）。

**`deploy/backend/zmq_handler.py`** — 同樣改：`recv_string` → `recv`，`json.loads` → `decode`。

### 4.3 Dependency 更新

`deploy/zmq-bridge/requirements.txt` + `deploy/backend/requirements.txt`：

```
zstandard>=0.22.0
msgpack>=1.0.7
```

`deploy/zmq-bridge/Dockerfile` / `deploy/backend/Dockerfile` 不用改（pip install 從 requirements 拉）。

### 4.4 Backwards compatibility / rolling upgrade

**情境 A**：升級 server 但 bridge / backend 還是舊版（只懂 JSON）
- 解法：先升 bridge / backend，再升 server。或啟動時 `SDR_ZMQ_WIRE_FORMAT=json` 暫不切換。
- Python 端的 `decode()` 同時支援三種，舊 JSON 訊息照樣可解。

**情境 B**：混合環境（server 已切 zstd，但有舊版 bridge 在跑）
- 舊版 bridge 會 `json.loads(<binary blob>)` → 拋例外、跳過該筆。
- 解法：升舊版 bridge 之前用 `SDR_ZMQ_WIRE_FORMAT=json` 維持相容。

**情境 C**：滾動回退
- env 一行切回 `json`，server 重啟即恢復；不需要動 bridge / backend code（它們本來就接受 JSON）。

---

## 5. Verification

### 5.1 單元測試

**C++** `tests/unit/test_server_zmq_wire_format.cpp`：
- 設 `zmq_wire_format = "zstd_msgpack"`，用內建 ZMQ inproc PUB/SUB 對接，收到的 bytes 第一 byte 是 `0xC2`，`Message::deserialize()` 解出原 payload。
- 同樣測 `"json"` / `"msgpack"`。

**Python** `deploy/common/test_wire_codec.py`：
- 手寫 3 種 fixture（JSON / msgpack / zstd_msgpack），各自 `decode()` 都得回相同 dict。
- 一筆 corrupt zstd payload → 預期 `ZstdError`，不會吃掉 process。
- > 8 MB 解壓上限：fake header 宣告 16 MB 解壓，預期被擋。

### 5.2 端對端

```bash
# 1. 預設 zstd 模式
docker-compose -f deploy/docker-compose.yml up -d
./build/bin/sdr_server --config configs/server.json &
./build/bin/sdr_client --config configs/client.json &

# 2. 看 questdb 是否正常進資料
curl -s 'http://localhost:9000/exec?query=SELECT+count+FROM+batman_originators' | jq

# 3. 退到 JSON 模式驗證 fallback
SDR_ZMQ_WIRE_FORMAT=json ./build/bin/sdr_server --config configs/server.json &
# 同樣 query，count 應持續增加
```

### 5.3 頻寬量測

```bash
# Server 端 zmq 介面 (假設 lo)
sudo tcpdump -i lo -nn 'tcp port 5556' -w /tmp/zmq.pcap &
sleep 60
sudo pkill tcpdump
capinfos /tmp/zmq.pcap | grep "Data byte rate"
```

跑兩次（json 模式、zstd 模式各 60s），對照表記錄到 `docs/raw/reports/`：

| Mode | bytes/s | reduction |
|---|---:|---:|
| JSON | TBD | 1.00x baseline |
| ZSTD_MSGPACK | TBD | TBD |

預期至少 5x。

### 5.4 跨機器情境驗證（optional, depends on lab）

- 在筆電跑 server，後端機房跑 bridge，中間 VPN
- 用 `iftop` 觀察 VPN tunnel 介面流量，比較兩個 mode

---

## 6. Risks & Mitigations

| 風險 | 影響 | Mitigation |
|---|---|---|
| Python `zstandard` decompression bomb | bridge OOM | `max_output_size=8MB`，與 C++ 側一致 |
| msgpack key 是 bytes 而非 str | bridge 取欄位時 key 變 b"originators" | `unpackb(raw=False, strict_map_key=False)` 強制 str key |
| 舊版 bridge 還在跑、無法解 binary | 該 subscriber 全部訊息 drop | rolling upgrade 順序：先升 sub，再升 pub；env 提供 JSON fallback |
| Grafana / 其他工具直接接 ZMQ 看 JSON | 解不開 binary | 文件警示；提供 env 切回 JSON 的 escape hatch |
| zstd CPU 在 server 加負擔 | high-rate 上報時 CPU 上升 | level 3 + 已被 KCP 那邊驗證過；server 通常很閒，不擔心 |
| Wire format env 設錯字 | server 起不來 | 解析時不認得就 warn + fallback `zstd_msgpack`，不要 abort |
| 同一台機器跑（loopback）也壓縮浪費 CPU | 微幅 CPU↑、頻寬節省無感 | 文件建議：本機 single-host deploy 可設 `wire_format=json`；跨機器才開 zstd |

---

## 7. Task Breakdown & Estimated Effort

| # | 工作項 | 檔案 | Est |
|---|---|---|---|
| T1 | `ServerConfig.zmq_wire_format` + env override | `types.hpp`, `config.cpp` | 0.3h |
| T2 | server.cpp 改用 enum、log wire format | `src/server/main.cpp` | 0.2h |
| T3 | `configs/server.json` 加欄位 | `configs/server.json` | 0.1h |
| T4 | C++ 單元測試（3 種 format） | `tests/unit/test_server_zmq_wire_format.cpp` | 0.7h |
| T5 | Python `wire_codec.py` + 共享機制（symlink or pip-local） | `deploy/common/` | 0.5h |
| T6 | `deploy/zmq-bridge/bridge.py` 改 recv bytes + decode | 同上 | 0.5h |
| T7 | `deploy/backend/zmq_handler.py` 改 recv bytes + decode | 同上 | 0.5h |
| T8 | `requirements.txt` 加 `msgpack` / `zstandard`、rebuild image | bridge / backend | 0.2h |
| T9 | Python 單元測試 | `deploy/common/test_wire_codec.py` | 0.5h |
| T10 | 端對端 + 頻寬量測 + 報告 | `docs/raw/reports/` | 1h |
| T11 | 文件 (README / index.md / log.md / wiki) | `docs/` | 0.4h |

**總計：~4.9h**

---

## 8. Acceptance Criteria

- [ ] `./scripts/build.sh` 通過、C++ ctest 全綠（含新 wire format 測試）
- [ ] `pytest deploy/common/test_wire_codec.py` 通過
- [ ] `docker-compose up -d` 起來後 questdb 持續進資料（zstd 模式）
- [ ] `SDR_ZMQ_WIRE_FORMAT=json` 切回 JSON，bridge / backend 仍正常
- [ ] tcpdump 量測：zstd 模式相對 json 模式 byte/s **≥ 5x 縮減**
- [ ] 升級順序文件化（先 sub 後 pub），寫進 `deploy/README.md`
- [ ] `docs/log.md` 補上 `## [2026-05-06] feat | ZMQ bridge zstd-msgpack wire format (跨機器頻寬優化)`

---

## 9. Decisions / Open Questions

1. **預設值要 `zstd_msgpack` 還是 `json`？**
   - 提案：預設 `zstd_msgpack`（節省頻寬是主要動機）；single-host loopback 用戶若覺得多餘，可手動切回 `json`。
2. **Python wire_codec 怎麼共享？**
   - 選項 A：`deploy/common/wire_codec.py` + 兩個 Dockerfile `COPY ../common/`（需要 build context 改）
   - 選項 B：直接在 bridge / backend 各放一份（會 drift，但簡單）
   - 選項 C：拆成 mini pip package `sdr-wire-codec`，放 `deploy/wire-codec/setup.py`，bridge/backend `pip install -e ../wire-codec`
   - **建議 A**，build context 改一次就好。
3. **要不要支援 magic byte 0xC1（保留）給未來別的壓縮算法？**
   - 不用先佔；KCP plan 也沒佔。需要再說。
4. **是否同步把 client → server (KCP) 的 CMD/REGISTER 也升 zstd？**
   - 不要。KCP V2 已決議「small message 用 msgpack 不壓縮」，避免 zstd 對 < 200 B payload 反而變大。本 plan 只動 ZMQ pipe。

---

## 10. Related

- KCP V2 wire format 來源：commit `2b0d4706 feat(message): zstd-compressed msgpack wire format for KCP telemetry (V2)`
- C++ codec 實作參考：`src/common/message.cpp` `Message::deserialize()`
- FC telemetry payload size 來源：`20260506_gps_udp_integration_plan.md §3.5`
- 原 KCP 計畫文件：`20260507_kcp_payload_compression_plan.md`
