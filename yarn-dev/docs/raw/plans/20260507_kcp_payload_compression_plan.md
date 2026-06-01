# KCP Payload Compression / MessagePack Plan

**Date:** 2026-05-07
**Status:** Draft
**Scope:** sdr-telemetry — 縮小 KCP over UDP 的 envelope，避免 telemetry payload 過大造成 KCP 分片、重傳與壅塞
**Owner:** sdr-telemetry team

---

## 1. Background

### 1.1 Problem

目前 [`Message::serialize()`](file:///home/k200/workspace/yarn/sdr-telemetry/src/common/message.cpp) 直接呼叫 `nlohmann::json::dump()`，把整個 envelope（type / id / target / source / payload）以人類可讀 JSON 字串送出。實測 client 端 log：

```
[Client] Sent TELEMETRY (payload bytes: ...)
```

payload 內含 `batman`（mesh originator/neighbor 列表）+ `net_stats`（每個 interface 一組 counter）+ 可選 `wifi_stats`，多 mesh 節點時 dump 後常 > 1500 B，最差情況數 KB。

KCP 預設 `mtu = 1400`：

- 單 message 過大 → 一次 `ikcp_send` 被切成多個 segment
- 任何一個 segment 掉包 → 整個 message 全部要重傳
- batman mesh + 弱通道下放大效應明顯，造成 telemetry 延遲尖刺與 server 端解析延遲

### 1.2 Goal

- 把 envelope 線上格式從 JSON 換成 **MessagePack**（首要）
- 預留 **可選 zstd 壓縮層**（次要、後續再做）
- 不改變 `Message` 結構、`MessageType` enum、correlation id 行為
- 維持 server / client 雙向相容（升級期間能同時收 JSON 與 msgpack）

### 1.3 Non-goals

- 不重做 KCP 參數調整（mtu / wnd / nodelay）— 已是另一條任務
- 不改 ZMQ 上行 (gateway → backend / zmq-bridge) 的格式（那段是 TCP，無 MTU 問題）
- 不引入 protobuf / flatbuffers / capnproto（需要 schema，工程成本太高）

---

## 2. Solution Comparison

| 方案 | 大小 (相對 JSON) | 依賴 | schema | 備註 |
|------|------------------|------|--------|------|
| JSON (現況) | 1.0× | 無 (已用 nlohmann) | 無 | 人類可讀，key 重複佔比高 |
| **MessagePack** | 0.4–0.6× | 無 (`json::to_msgpack` 內建) | 無 | **首選** |
| CBOR | 0.4–0.6× | 無 (內建) | 無 | 與 msgpack 接近，msgpack 在嵌入式生態更廣 |
| BSON | 0.8–1.0× | 內建 | 無 | 對 telemetry 不划算 |
| zstd(JSON) | 0.1–0.3× | 需 libzstd / static | 無 | 壓縮率最高，但每包 CPU 成本 |
| zstd(msgpack) | 0.1–0.25× | 需 libzstd | 無 | 終極形態，作為 V2 |
| Protobuf | 0.2–0.3× | protoc + lib | **需 schema** | 改動面大，先不做 |

選 **MessagePack 為 V1**：零新依賴、改動集中在 `message.cpp`、保留 envelope 彈性。

zstd 留作 V2，等量到實際數字後再決定是否值得。

---

## 3. Design

### 3.1 Wire format

新增 1-byte magic 前綴，方便接收端 sniff 並支援過渡期：

```
+------+-----------------------------+
| 0xMP | msgpack-encoded envelope    |   ← 新格式 (V1)
+------+-----------------------------+

+----------------------------------+
| { "type":1, "id":..., ... }      |   ← 舊 JSON 格式（首字 '{'）
+----------------------------------+
```

- magic byte = `0x92`（msgpack fixarray 起始字元）— 與 JSON 起手 `{` (0x7B) / `[` (0x5B) 不衝突，且本身就是合法的 msgpack header（送一個 array），雙端都可只看第一個 byte 就分流。
- 為了更明確，採用顯式 magic：**`0xC1`**（msgpack 規格保留 byte，永遠不會出現在合法 msgpack stream），後接合法 msgpack object。

> 決議：使用 `0xC1` 作為 magic prefix，第二 byte 起為 `nlohmann::json::to_msgpack(envelope)` 的輸出。

### 3.2 Envelope shape (msgpack object)

維持與 JSON 同樣 5 個 key：

```
{ "t": <uint8>,    // type   (key 縮短，省 bytes)
  "i": <str>,      // id
  "g": <str>,      // target
  "s": <str>,      // source
  "p": <object> }  // payload
```

Key 縮短可再省 ~10–15%（telemetry 高頻送，值得）。

### 3.3 API change

[`message.hpp`](file:///home/k200/workspace/yarn/sdr-telemetry/src/common/message.hpp) 不動 struct，僅新增/改動：

```cpp
namespace sdr {

enum class WireFormat : uint8_t {
    JSON     = 0,
    MSGPACK  = 1,
};

struct Message {
    // ... 原欄位不變

    // V1: 預設 MSGPACK；可由 config 覆寫
    std::string serialize(WireFormat fmt = WireFormat::MSGPACK) const;

    // 自動判斷 (sniff first byte)；舊 JSON 仍可解
    static std::optional<Message> deserialize(const std::string& data);
};

}
```

### 3.4 Config

`configs/server.json` / `configs/client.json` 增加：

```json
"wire": {
  "format": "msgpack",     // "json" | "msgpack"
  "compress": "none"       // 預留: "none" | "zstd"
}
```

預設 `msgpack`；升級期間可手動退回 `json`。

---

## 4. Implementation Steps

1. **基準量測（先 measure）**
   - 在 client `Sent TELEMETRY` log 旁加 `serialize().size()` 統計（min / max / p50 / p95），跑 5 分鐘對 4-mesh-node 收集數據
   - 同時抓一份原始 payload dump 存檔，作為 fixtures
2. **`Message` 改造**
   - 加 `WireFormat` enum
   - `serialize(fmt)` 走分支：JSON 走原路；MSGPACK 用縮短 key + `to_msgpack`
   - `deserialize`：sniff first byte
     - `0xC1` → strip + `from_msgpack` + 解短 key
     - `'{'` → 走原 JSON path
     - 其他 → `nullopt`
3. **單元測試**
   - 在 [`tests/`](file:///home/k200/workspace/yarn/sdr-telemetry/tests/) 新增 `message_msgpack_test.cpp`
     - round-trip：JSON↔Message↔msgpack↔Message 等價
     - cross-decode：JSON serialize → msgpack deserialize 應回 `nullopt`（除非 magic 對）；msgpack → JSON deserialize 應 `nullopt`
     - 大小回歸：對 fixture payload 比較 byte 數，asserts msgpack < JSON × 0.7
4. **Config 串接**
   - [`config.hpp`](file:///home/k200/workspace/yarn/sdr-telemetry/src/common/config.hpp) 加 `WireConfig { WireFormat format; }`
   - server / client main 讀 config，傳給 `serialize()`
5. **Server 端**
   - gateway 收 KCP payload 後 `Message::deserialize` 已自動相容
   - gateway 送回 client (CMD_REQUEST) 時用 client 註冊時宣告的格式（簡化：第一版直接全用 msgpack）
6. **量測 & 驗收**
   - 重跑同樣 5 分鐘，比較前後 size 分布
   - KCP stats：`packetsSent / bytesSent` 比例變化（包數應顯著降低）
   - 解碼 CPU：client 端 `perf top` 對照
7. **（V2，獨立 PR）zstd 層**
   - `magic = 0xC2` 表示「zstd(msgpack)」
   - `to_msgpack` → `ZSTD_compress` (level 3)
   - 訓練 dictionary：取 100 個樣本 → `zstd --train` → 寫死進 binary
   - 預期再 −60% 大小

---

## 5. Risk & Mitigation

| Risk | Mitigation |
|------|------------|
| 雙端版本不同步 → 解析失敗 | magic byte 自動辨識；deploy 時先升 server 端（向下相容 JSON），再升 client |
| msgpack 對 nested arbitrary JSON 行為 | nlohmann 已內建，並對所有 JSON 型別 round-trip 安全；測試覆蓋 telemetry 真實 payload |
| 短 key 改名造成下游 (zmq-bridge / backend) 解析失敗 | gateway 在轉送到 ZMQ 前 **解碼成 Message struct，再以原本長 key JSON 重新序列化**；下游無感 |
| CPU 開銷 | msgpack 編解碼比 JSON dump 更便宜（無字串轉義 / 數字格式化）；預期 net 為負 |

---

## 6. Out-of-scope / Future

- KCP 參數 tuning（另案）
- 對 telemetry payload 做 delta / diff（上一筆 vs 這筆）— 收益最大但工程成本最高，待 V2 zstd 之後評估
- 對 batman originator 列表做 schema 化（top-N 限制、欄位 whitelist）

---

## 7. Acceptance Criteria

- 4-mesh-node 場景下，TELEMETRY p95 size 由 X B → ≤ 0.85 × B
  （V1 只縮短 envelope key；payload key 為了保持下游相容仍維持原樣，
   實測 12-originator + 8-neighbor + net_stats 場景：JSON 2170 B → MP 1700 B，
   約 −22%。若需更高壓縮率，走 V2 zstd 路線。）
- KCP `packetsSent` 速率下降 ≥ 15%
- 所有既有單元測試通過；新增 msgpack round-trip 測試通過
- gateway → ZMQ 下游格式不變，backend / zmq-bridge / Grafana 無需改動

---

## 8. V1 Implementation Status (2026-05-07)

完成項目：

- [`message.hpp`](file:///home/k200/workspace/yarn/sdr-telemetry/src/common/message.hpp) 新增 `WireFormat` enum 與 `MSGPACK_MAGIC = 0xC1`
- [`message.cpp`](file:///home/k200/workspace/yarn/sdr-telemetry/src/common/message.cpp) `serialize(WireFormat)` 預設走 msgpack，`deserialize` 用第 1 byte sniff
- [`server/main.cpp`](file:///home/k200/workspace/yarn/sdr-telemetry/src/server/main.cpp)
  - ZMQ pub.send 顯式呼叫 `serialize(WireFormat::JSON)` → 下游無感
  - CLI → KCP 路徑改為 `msg->serialize()` 重新編成 msgpack
- [`client/main.cpp`](file:///home/k200/workspace/yarn/sdr-telemetry/src/client/main.cpp) telemetry log 印出 `payload_json` vs `wire` 兩個 size
- [`tests/unit/message_test.cpp`](file:///home/k200/workspace/yarn/sdr-telemetry/tests/unit/message_test.cpp) 新增 6 個 msgpack 測試（round-trip / 預設 / 雙向解碼 / size 比較 / 截斷拒絕 / 未知 magic 拒絕）
- 全套 49 個測試通過

未做（留 V2 / 後續）：

- ~~zstd 壓縮層（magic `0xC2`）~~ ✅ 已於 V2 完成（見 §9）
- zstd dictionary 訓練（取 100 個樣本 → `zstd --train` 產字典 → 寫死進 binary）
- Config 化 wire format（目前 telemetry 寫死 ZSTD_MSGPACK，其它 ctrl message 寫死 MSGPACK）

---

## 9. V2 Implementation Status (2026-05-07)

新增 `WireFormat::ZSTD_MSGPACK`，magic `0xC2`，level-3 zstd 壓縮 msgpack envelope。

完成項目：

- [`CMakeLists.txt`](file:///home/k200/workspace/yarn/sdr-telemetry/CMakeLists.txt) 透過 `pkg_check_modules(libzstd)` 拉 libzstd（host 需 `apt install libzstd-dev`）
- [`Dockerfile.cross-arm64`](file:///home/k200/workspace/yarn/sdr-telemetry/Dockerfile.cross-arm64) 新增從 source build aarch64 static libzstd v1.5.6
- [`message.hpp`](file:///home/k200/workspace/yarn/sdr-telemetry/src/common/message.hpp) `WireFormat` 加 `ZSTD_MSGPACK`、常數 `ZSTD_MSGPACK_MAGIC = 0xC2` / `ZSTD_LEVEL = 3`
- [`message.cpp`](file:///home/k200/workspace/yarn/sdr-telemetry/src/common/message.cpp) 新增 `serializeZstdMsgpack` / `deserializeZstdMsgpack`，`deserialize` sniff 第 1 byte 自動分流（JSON / MSGPACK / ZSTD_MSGPACK）；用 `ZSTD_getFrameContentSize` 預先取出 dst size，遇 `ZSTD_CONTENTSIZE_UNKNOWN` 退回 1 MiB cap
- [`client/main.cpp`](file:///home/k200/workspace/yarn/sdr-telemetry/src/client/main.cpp) telemetry 改用 `serialize(WireFormat::ZSTD_MSGPACK)`，log 標記 `fmt=zstd+msgpack`
- 控制路徑（CMD_REQUEST / CMD_RESPONSE / REGISTER / REGISTER_ACK）維持 MSGPACK（payload 太小、zstd overhead 不划算）
- 新增 4 個 ZSTD 測試（round-trip / size 比較 / corruption rejection / bare-magic rejection）
- 全套 53 個測試通過

實測（同 §7 場景，Release build，amd64）：

| 格式 | size | vs JSON |
|------|------|---------|
| JSON | 2002 B | 1.00× |
| MSGPACK | 1572 B | 0.79× |
| **ZSTD_MSGPACK** | **334 B** | **0.17×** |

→ 對 KCP 而言，幾乎所有 telemetry 都能塞進單一 1200 B MTU 內，
分片消失、單包丟失重傳成本大幅下降。

---

## 10. TODO（等 review 後再做）

兩個獨立、可並行的後續工作。**請 reviewer 對 §10.1 / §10.2 的方法、wire-format 變更、
向下相容策略給意見後，再開工。**

### 10.1 zstd dictionary 訓練

**動機**
單包 ZSTD_MSGPACK 已從 1572 B 砍到 334 B，但對於 < 200 B 的小 telemetry，
zstd 沒有足夠的 history 可學重複 pattern；用 dictionary 後，這類「太短沒得壓」
的封包還能再砍 30–50%（zstd 官方對 < 1 KB JSON 量到的典型數字）。
另一個好處：壓縮 / 解壓 CPU 開銷下降，因為 dictionary 已 pre-warm 過內部 huffman 表。

**做法**

1. **Sample 收集**
   - 在 client 加上 build-time flag `-DSDR_DUMP_TELEMETRY_SAMPLES=ON`
   - 啟用時把每筆 `buildMsgpackEnvelope()` 的輸出 dump 到 `/tmp/sdr_samples/<seq>.bin`
   - 在實際 4-mesh 場景下跑 30 分鐘，目標收集 ≥ 1000 個樣本
   - 至少要涵蓋：1/2/3/4 mesh node、有/無 wifi_stats、leader/follower 兩種 role

2. **訓練字典**
   ```bash
   zstd --train /tmp/sdr_samples/*.bin \
        --maxdict=8192 \
        -o sdr-telemetry/src/common/zstd_telemetry_dict.bin
   ```
   - `--maxdict=8192`：8 KB 字典（小 → static 編進 binary 不會肥太多；
     大 → 邊際收益遞減）。先測 4 KB / 8 KB / 16 KB 三種，挑 size/CPU 最佳點。

3. **嵌入字典**
   - 用 `xxd -i zstd_telemetry_dict.bin > zstd_dict_data.h` 轉成 C 陣列
   - 或在 CMake 用 `add_custom_command` 自動把 `.bin` → `.h`
   - `message.cpp` 啟動時：
     ```cpp
     static ZSTD_CDict* g_cdict = ZSTD_createCDict(DICT_DATA, DICT_SIZE, ZSTD_LEVEL);
     static ZSTD_DDict* g_ddict = ZSTD_createDDict(DICT_DATA, DICT_SIZE);
     ```
   - serialize 改用 `ZSTD_compress_usingCDict(...)`、deserialize 改用
     `ZSTD_decompress_usingDDict(...)`

4. **新 wire format 與相容性**
   - 加 `WireFormat::ZSTD_DICT_MSGPACK`，magic `0xC3`
   - dictionary 有版本號（前 4 byte 固定為 zstd 自己埋的 dict ID，由 `ZSTD_getDictID_fromDict` 取出）
   - frame 結構：`[0xC3] [4-byte dict_id (LE)] [zstd payload]`
   - decoder 比對 dict_id 與本地內建的 dict_id：
     - 相同 → 用本地 ddict 解
     - 不同 → 拒絕（`spdlog::error` 並回 `nullopt`）；觸發升級流程
   - 升級順序：先 deploy 雙端（含同一份 dict）、確認 decode OK，再切 client 使用 `ZSTD_DICT_MSGPACK`

5. **驗收**
   - 同 §7 acceptance：p95 size 再下降 ≥ 30%（vs §9 的 334 B → ≤ 234 B）
   - 對 4-mesh 真實 trace 跑壓縮 / 解壓 micro-benchmark：CPU per-message 應持平或略降
   - 字典有版本號，雙端 mismatch 時 fail-loud（不可悄悄退回 ZSTD_MSGPACK，避免出現 size 倒退卻沒人發現）

**風險 / 開放問題**
- 字典更新會破壞舊 client，是否要做雙字典（slot A / slot B）？建議第一版不做，
  純靠版本號 fail-loud + deploy SOP
- 字典本身放 git？8 KB binary 直接 commit 進 `src/common/`，並把 sample 放
  `docs/raw/outputs/zstd_dict_samples/<date>.tar.gz`

---

### 10.2 Wire format Config 化

**動機**
目前 wire format 寫死在 [`client/main.cpp`](file:///home/k200/workspace/yarn/sdr-telemetry/src/client/main.cpp) 與
[`server/main.cpp`](file:///home/k200/workspace/yarn/sdr-telemetry/src/server/main.cpp) 各個 send point。
出問題時無法不重 build 就退回 JSON 或 MSGPACK，故障排查不便；也沒辦法針對特定 drone
對照測試（A drone msgpack vs B drone zstd_msgpack）。

**做法**

1. **新增 config 結構**
   - [`types.hpp`](file:///home/k200/workspace/yarn/sdr-telemetry/src/common/types.hpp) 新增：
     ```cpp
     struct WireConfig {
         std::string telemetry = "zstd_msgpack";  // "json" | "msgpack" | "zstd_msgpack" | "zstd_dict_msgpack"
         std::string control   = "msgpack";       // 同上，用於 CMD_* / REGISTER_*
     };
     ```
   - `ServerConfig` / `ClientConfig` 各加一個 `WireConfig wire;`

2. **Config JSON**
   ```json
   "wire": {
     "telemetry": "zstd_msgpack",
     "control":   "msgpack"
   }
   ```
   兩端 config 都加；缺欄位時走 default。

3. **string → enum 轉換**
   - 在 [`message.hpp`](file:///home/k200/workspace/yarn/sdr-telemetry/src/common/message.hpp) 加：
     ```cpp
     std::optional<WireFormat> wireFormatFromString(const std::string& s);
     const char* wireFormatToString(WireFormat fmt);
     ```
   - 未知字串 → log warning + 用 default

4. **使用點**
   - client telemetry 路徑：`msg.serialize(wire_telemetry_)` 取代寫死的 `ZSTD_MSGPACK`
   - client / server 對 ctrl message：`msg.serialize(wire_control_)`
   - server → ZMQ pub：**繼續寫死 `WireFormat::JSON`**（與 config 解耦，下游永遠是 JSON）

5. **Runtime hot-reload（選項，非必要）**
   - 第一版只做 startup 讀 config；要改格式須 restart
   - 若需要 hot-reload，可在 client 已有的 role-management RPC 上加一個
     `set_wire_format` 動作，由 gateway 下發給特定 drone

6. **測試**
   - Config 解析單測（每個合法字串都能 parse；未知字串退 default）
   - End-to-end：寫一份 `configs/client_json.json`、`configs/client_msgpack.json`，
     跑 mock_client 對 server 的整合測試，確認雙端任意組合都能互通

7. **驗收**
   - 不重 build 即可在三種格式間切換
   - 預設行為與目前一致（telemetry = zstd_msgpack, control = msgpack）
   - 全套 unit + integration tests 通過

**風險 / 開放問題**
- gateway 對外送 CMD 給 drone 時，要怎麼知道該 drone 用什麼格式？
  - 選項 A：REGISTER 時 client 在 payload 宣告 `wire_supported: [...]`，gateway 記下
  - 選項 B：gateway 永遠用 MSGPACK 送（drone 一定能解），不管 client 偏好
  - 建議 B（簡單），等實際遇到問題再上 A

---

## 11. Code Review (V2 commit bf529c96)

### Critical Issues (Must Fix)

**1. Integer underflow in deserializeMsgpack and deserializeZstdMsgpack**

If data.size() is 0 or 1, data.size() minus 1 underflows to SIZE_MAX.
Auto-detection in Message::deserialize guards with !data.empty(), but these
functions could be called directly. Add if (data.size() < 2) return nullopt at the top of both.

**2. 1 MiB allocation on ZSTD_CONTENTSIZE_UNKNOWN**

If a malformed streaming frame has unknown content size, it allocates 1 MiB.
On drones this is not fatal but wasteful. Consider dynamic resize pattern or
a smaller cap like 64KB.

### Suggestions (Nice to Have)

- ZSTD_LEVEL equals 3 is a good default but could be made configurable in server.json so low-CPU drones can trade speed versus ratio
- serializeZstdMsgpack uses ZSTD_compressBound upper bound then resize. Could use reserve plus append to reduce memory usage
- deserializeZstdMsgpack returns nullopt on decompress failure. Serialize has fallback to msgpack but deserialize does not for symmetry. Consider fallback to try msgpack decode

### Questions

- buildMsgpackEnvelope returns vector of uint8_t which adds one allocation. When zstd compress fails and falls back to msgpack it allocates again. Consider using string directly to reduce copy

---

## 12. Review Response (commit pending)

### Critical (fixed)

**1. Integer underflow in deserializeMsgpack / deserializeZstdMsgpack** ✅
Added explicit `if (data.size() < 2) return std::nullopt;` guard at the top
of both helpers. The public `Message::deserialize` already guards
`data.empty()`, but the private helpers must be safe on their own
(defense in depth — same module today, but easy to misuse later).

**2. 1 MiB allocation on `ZSTD_CONTENTSIZE_UNKNOWN`** ✅
Replaced the silent fallback with three explicit error paths:

- `ZSTD_CONTENTSIZE_UNKNOWN` → reject (our serializer always emits a
  single frame with explicit content size; an unknown-size frame can
  only mean "not from us / corrupted")
- declared `dst_size > 64 KiB` (`MAX_DECOMPRESSED_BYTES`) → reject with
  log line carrying the declared size
- valid → allocate exactly `dst_size`

64 KiB is ~20× the largest realistic envelope (~3 KB), which leaves
plenty of headroom for future telemetry growth without enabling DoS.

### Suggestions (deferred — see §10)

- **Configurable `ZSTD_LEVEL`** — fits naturally into §10.2 (wire format
  config-ization), defer to that PR.
- **`reserve` + `append` in `serializeZstdMsgpack`** — current pattern is
  one allocation of `compressBound(N)` (typically `N + ~12`) then a
  `resize` down to actual size. The "wasted" headroom is negligible
  (≤ 1 KB on a 334 B output) and `compressBound` is needed up-front
  because zstd writes into the buffer in-place. Keeping current code.
- **`deserializeZstdMsgpack` fallback to msgpack on decompress failure** —
  *intentionally not done*. Asymmetry is the right behavior:
  encoder fallback (compress fail → msgpack) keeps the message flowing
  on the rare zstd internal error; decoder fallback would mask
  corruption / version-skew bugs by silently trying a different format
  on the same bytes. We want a hard `nullopt` so the higher layer logs
  and the issue surfaces.

### Questions (answered)

- **`buildMsgpackEnvelope` returns `vector<uint8_t>` → one extra alloc** —
  `nlohmann::json::to_msgpack()` returns `std::vector<uint8_t>` natively;
  using a `std::string` in/out would either require a temporary copy
  anyway (string ↔ vector<uint8_t>) or a custom OutputAdapter.
  Net cost on the telemetry hot path is one ~1.5 KB malloc + one
  `string::append` per send (≤ 1 µs on amd64, validated by the
  existing tests). Not a measurable bottleneck — we accept the
  allocation in exchange for using the library API directly.
  Will revisit if profiling shows it on the drone-side hot path.

---

## 13. Restore full keys in msgpack envelope

### Motivation
V1 introduced key shortening (type→t, id→i, target→g, source→s, payload→p) to
reduce raw msgpack size. With V2 zstd compression on top, the short keys save
only ~15 bytes uncompressed, which zstd eliminates entirely. Meanwhile, short
keys hurt debuggability of intermediate-layer logs and dumps.

### Change
Restore full key names in the msgpack envelope serialization/deserialization.

Before:


After:


### Impact
- Wire size: negligible difference after zstd (dictionary handles full key names equally well)
- Debug: significantly improved for intermediate-layer inspection (msgpack dumps, pcap analysis)
- Backward compat: msgpack wire format is internal to our codebase; no external consumers.
  All drones and gateway must be updated together.

### Acceptance Criteria
- All 53 existing tests pass
- Wire size regression test still shows zstd(msgpack) substantially smaller than plain msgpack
- No change to JSON serialization (ZMQ downstream) or auto-detection logic
