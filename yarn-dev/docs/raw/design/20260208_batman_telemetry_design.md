# Batman-adv Mesh Telemetry 設計文件

**日期**: 2026-02-08  
**狀態**: ✅ 完成  
**位置**: `sdr-telemetry/src/batman/`

---

## 1. 概述

本文件描述在 SDR Telemetry 系統中整合 batman-adv 網狀網路遙測資料的設計與實作。

### 1.1 目標

- 從 batman-adv mesh 網路收集路由、鄰居、翻譯表資訊
- 將資料序列化為 JSON 格式
- 透過 KCP 可靠傳輸回報給 gateway

### 1.2 架構

```
┌─────────────────────────────────────────────────────────┐
│                    Drone Node                            │
│  ┌─────────────┐    ┌──────────────┐    ┌─────────────┐ │
│  │ batman-adv  │───▶│ BatmanCollector│───▶│ KCP Client │ │
│  │  (kernel)   │    │   (C++)      │    │             │ │
│  └─────────────┘    └──────────────┘    └─────────────┘ │
│         │                  │                   │        │
│    bat0 interface     batctl JSON        UDP/KCP        │
└─────────────────────────────────────────────────────────┘
                                                 │
                                            ─────┴─────
                                           SDR Mesh Network
                                            ─────┬─────
                                                 │
┌─────────────────────────────────────────────────────────┐
│                    Gateway Node                          │
│  ┌─────────────┐    ┌──────────────┐    ┌─────────────┐ │
│  │ KCP Server  │───▶│ JSON Parser  │───▶│  Database/  │ │
│  │             │    │              │    │  Dashboard  │ │
│  └─────────────┘    └──────────────┘    └─────────────┘ │
└─────────────────────────────────────────────────────────┘
```

---

## 2. batctl JSON API

batman-adv 核心模組透過 netlink 提供資料，batctl 提供 JSON 輸出指令：

| 指令 | 簡寫 | 用途 | 資料類型 |
|------|------|------|----------|
| `batctl meshif bat0 originators_json` | `oj` | 網路路由表 | 全網節點 + 最佳路由 |
| `batctl meshif bat0 neighbors_json` | `nj` | 直接鄰居 | 1-hop 鄰居 |
| `batctl meshif bat0 transtable_global_json` | `tgj` | 全域 MAC 表 | 所有客戶端 MAC |
| `batctl meshif bat0 transtable_local_json` | `tlj` | 本地 MAC 表 | 本節點客戶端 |

---

## 3. 資料結構

### 3.1 Originator (路由表項目)

```cpp
struct Originator {
    std::string orig_address;       // Originator MAC address
    std::string neigh_address;      // Next-hop neighbor MAC address  
    std::string hard_ifname;        // Interface name (e.g., "mesh0")
    uint32_t hard_ifindex;          // Interface index
    uint32_t last_seen_msecs;       // Time since last seen (ms)
    uint8_t tq;                     // Transmission Quality (BATMAN IV)
    uint32_t throughput;            // Throughput kbit/s (BATMAN V)
    bool best;                      // Is this the best route?
};
```

**用途**: 了解網路拓撲，找出到達各節點的最佳路徑。

### 3.2 Neighbor (鄰居)

```cpp
struct Neighbor {
    std::string neigh_address;      // Neighbor MAC address
    std::string hard_ifname;        // Interface name
    uint32_t hard_ifindex;          // Interface index
    uint32_t last_seen_msecs;       // Time since last seen (ms)
    uint32_t throughput;            // Throughput kbit/s
};
```

**用途**: 監控直接連接的鄰居狀態。

### 3.3 TransGlobal (全域翻譯表)

```cpp
struct TransGlobal {
    std::string tt_address;         // Client MAC address
    std::string orig_address;       // Responsible originator MAC
    uint16_t tt_vid;                // VLAN ID (0xffff = no VLAN)
    uint8_t tt_ttvn;                // Translation table version
    uint8_t tt_last_ttvn;           // Previous TT version
    uint32_t tt_crc32;              // CRC32 checksum
    uint32_t tt_flags;              // TT client flags
    bool best;                      // Is this the best entry?
};
```

**用途**: 追蹤網路中所有客戶端設備。

### 3.4 TransLocal (本地翻譯表)

```cpp
struct TransLocal {
    std::string tt_address;         // Client MAC address
    uint16_t tt_vid;                // VLAN ID
    uint32_t tt_crc32;              // CRC32 checksum
    uint32_t tt_flags;              // TT client flags
};
```

**用途**: 追蹤本節點直接連接的客戶端。

---

## 4. JSON 輸出格式

### 4.1 完整遙測資料 Schema

```json
{
  "timestamp_ms": 1707400000000,
  "mesh_iface": "bat0",
  "originators": [
    {
      "orig_address": "02:ba:00:00:01:01",
      "neigh_address": "02:ba:00:00:01:02",
      "hard_ifname": "mesh0",
      "hard_ifindex": 5,
      "last_seen_msecs": 120,
      "tq": 255,
      "throughput": 50000,
      "best": true
    }
  ],
  "neighbors": [
    {
      "neigh_address": "02:ba:00:00:01:02",
      "hard_ifname": "mesh0",
      "hard_ifindex": 5,
      "last_seen_msecs": 50,
      "throughput": 50000
    }
  ],
  "trans_global": [
    {
      "tt_address": "aa:bb:cc:dd:ee:ff",
      "orig_address": "02:ba:00:00:01:01",
      "tt_vid": 65535,
      "tt_ttvn": 5,
      "tt_last_ttvn": 4,
      "tt_crc32": 123456789,
      "tt_flags": 0,
      "best": true
    }
  ],
  "trans_local": [
    {
      "tt_address": "11:22:33:44:55:66",
      "tt_vid": 65535,
      "tt_crc32": 987654321,
      "tt_flags": 256
    }
  ],
  "originators_ok": true,
  "neighbors_ok": true,
  "trans_global_ok": true,
  "trans_local_ok": true
}
```

---

## 5. API 使用範例

### 5.1 基本收集

```cpp
#include "batman/batman_collector.hpp"

sdr::BatmanConfig config;
config.mesh_iface = "bat0";

sdr::BatmanCollector collector(config);

// 收集所有資料
auto telemetry = collector.collect();

// 序列化為 JSON
std::string json = sdr::BatmanCollector::toJson(telemetry);

// 透過 KCP 發送
kcp_client.send(json);
```

### 5.2 選擇性收集

```cpp
sdr::BatmanConfig config;
config.collect_originators = true;
config.collect_neighbors = true;
config.collect_trans_global = false;  // 不收集
config.collect_trans_local = false;   // 不收集

sdr::BatmanCollector collector(config);
auto telemetry = collector.collect();
```

---

## 6. 檔案結構

```
sdr-telemetry/
├── src/
│   ├── batman/
│   │   ├── batman_collector.hpp    # 資料結構與 API 宣告
│   │   └── batman_collector.cpp    # 實作 (batctl 執行 + JSON 解析)
│   └── client/
│       └── main.cpp                # 整合 batman telemetry
└── docs/
    └── 20260208_batman_telemetry_design.md  # 本文件
```

---

## 7. 建置與測試

### 7.1 建置

```bash
cd sdr-telemetry
mkdir -p build && cd build
cmake -DCMAKE_BUILD_TYPE=Release ..
make -j$(nproc)
```

### 7.2 執行

```bash
# Terminal 1: Gateway (Server)
./build/bin/sdr_server --port 12345

# Terminal 2: Drone (Client with batman telemetry)
./build/bin/sdr_client --server-ip 192.168.1.100 --interval 1000
```

### 7.3 驗證輸出

Client 會輸出：
```
[Client] Sending telemetry #1 (256 bytes) [o:3 n:2 tg:5 tl:1]
```

表示：
- 3 個 originators
- 2 個 neighbors
- 5 個 global translations
- 1 個 local translation

---

## 8. TT Flags 說明

| Flag | 值 | 說明 |
|------|-----|------|
| BATADV_TT_CLIENT_DEL | 0x01 | 待刪除 |
| BATADV_TT_CLIENT_ROAM | 0x02 | 客戶端漫遊中 |
| BATADV_TT_CLIENT_WIFI | 0x10 | WiFi 連接 |
| BATADV_TT_CLIENT_ISOLA | 0x20 | 隔離客戶端 |
| BATADV_TT_CLIENT_NOPURGE | 0x100 | 不清除 |
| BATADV_TT_CLIENT_NEW | 0x200 | 新客戶端 |
| BATADV_TT_CLIENT_PENDING | 0x400 | 待處理 |
| BATADV_TT_CLIENT_TEMP | 0x800 | 暫時條目 |

---

## 9. 效能考量

- **收集頻率**: 建議 1-5 秒，避免過於頻繁呼叫 batctl
- **資料大小**: 典型 JSON 約 200-2000 bytes，視網路規模
- **KCP MTU**: 預設 1200 bytes，大型資料會自動分片
- **CPU 影響**: batctl 執行成本低，JSON 解析使用簡易實作

---

## 10. 未來擴展

1. **Gateway 列表** (`gwj`): 網關節點資訊
2. **DAT Cache** (`dcj`): 分散式 ARP 快取
3. **Multicast Flags** (`mfj`): 多播優化狀態
4. **直接 Netlink**: 繞過 batctl，減少 fork 開銷
5. **MessagePack**: 使用二進位格式減少傳輸量

---

## 11. 參考資料

- [batctl manpage](https://manpages.debian.org/testing/batctl/batctl.8.en.html)
- [batman-adv netlink API](https://github.com/open-mesh-mirror/batman-adv/blob/main/include/uapi/linux/batman_adv.h)
- [KCP 實作報告](./20260208_kcp_implementation_report.md)
