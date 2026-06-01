# KCP Client/Server 實作報告

**日期**: 2026-02-08
**狀態**: ✅ 完成 (已重構)
**位置**: `sdr-telemetry/`

---

## 1. 專案概述

本次實作完成了基於 KCP 協議的 UDP 可靠傳輸層，包含：
- C++17 KCP Wrapper 封裝 (模組化設計)
- Echo Server (回聲伺服器)
- Test Client (測試客戶端)
- CMake 建置系統 (支援測試與跨平台)
- JSON 配置系統
- GoogleTest 測試套件

KCP 是一個快速可靠的 ARQ 協議，相較於 TCP：
- 平均 RTT 降低 30-40%
- 最大 RTT 降低 3 倍
- 輕量級，單一源碼檔案

---

## 2. 檔案結構

```
sdr-telemetry/
├── CMakeLists.txt              # 頂層 CMake 配置
├── README.md                   # 專案文檔
├── cmake/
│   └── CompilerOptions.cmake   # 編譯器選項模組
│
├── third_party/                # 第三方依賴
│   └── kcp/
│       ├── ikcp.h              # KCP 協議標頭 (來自 skywind3000/kcp)
│       └── ikcp.c              # KCP 協議實作 (純 C)
│
├── src/                        # 主程式碼
│   ├── common/                 # 共用模組
│   │   ├── types.hpp           # 配置結構與型別定義
│   │   ├── config.hpp          # 配置載入器宣告
│   │   └── config.cpp          # 配置載入器實作
│   │
│   ├── kcp/                    # KCP 封裝
│   │   ├── kcp_wrapper.hpp     # C++17 封裝類別宣告
│   │   └── kcp_wrapper.cpp     # C++17 封裝類別實作
│   │
│   ├── server/                 # Server 應用
│   │   └── main.cpp            # Echo Server 入口
│   │
│   └── client/                 # Client 應用
│       └── main.cpp            # Test Client 入口
│
├── tests/                      # 測試
│   ├── CMakeLists.txt          # 測試建置設定
│   ├── unit/                   # 單元測試
│   │   └── kcp_wrapper_test.cpp
│   └── integration/            # 整合測試
│       └── echo_test.cpp
│
├── scripts/                    # 腳本
│   ├── build.sh                # 本地建置
│   ├── build_remote.sh         # 遠端/交叉編譯
│   └── deploy.sh               # 部署腳本
│
├── configs/                    # 配置範例
│   ├── server.json             # Server 配置
│   └── client.json             # Client 配置
│
└── build/                      # 建置輸出
    └── bin/
        ├── sdr_server          # Server 執行檔
        └── sdr_client          # Client 執行檔
```

---

## 3. 核心元件

### 3.1 KCPWrapper 類別 (重構版)

位於 `src/kcp/kcp_wrapper.hpp`，封裝了 KCP + UDP Socket 的完整操作：

```cpp
namespace sdr {

class KCPWrapper {
public:
    // 使用配置結構初始化
    KCPWrapper(const KCPConfig& config, const std::string& remote_ip,
               int remote_port, int bind_port = 0);

    // Legacy 建構子 (向後相容)
    KCPWrapper(uint32_t conv, const std::string& ip, int port, int bind_port = 0);

    void update();                      // 主迴圈呼叫
    void send(const std::string& msg);  // 發送訊息
    int recv(std::string& msg);         // 接收訊息

    bool isValid() const;               // 檢查狀態
    ErrorCode getLastError() const;     // 取得錯誤碼
    int getLocalPort() const;           // 取得本地埠號
    Stats getStats() const;             // 取得統計資訊
};

}  // namespace sdr
```

**重構改進**:
- **模組化**: 分離 header 與 implementation
- **配置驅動**: 使用 `KCPConfig` 結構取代 hardcoded 常數
- **Move 語義**: 支援 C++ move semantics
- **統計功能**: 追蹤 bytes/packets sent/received
- **錯誤處理**: `ErrorCode` 枚舉與 `getLastError()` 方法

### 3.2 配置系統

位於 `src/common/`，支援 JSON 配置檔與命令列參數：

```cpp
// 從 JSON 載入
auto config = sdr::Config::loadServerConfig("configs/server.json");

// 或從命令列解析
auto config = sdr::Config::parseServerArgs(argc, argv);
```

**server.json 範例**:
```json
{
  "kcp": {
    "conv": 287454020,
    "mtu": 1200,
    "nodelay": 1,
    "interval_ms": 10,
    "resend": 2,
    "nc": 1,
    "sndwnd": 128,
    "rcvwnd": 128
  },
  "server": {
    "bind_port": 12345,
    "bind_ip": "0.0.0.0"
  }
}
```

### 3.3 KCP 參數配置 (Turbo Mode)

針對 SDR 網路環境優化：

| 參數 | 值 | 說明 |
|------|-----|------|
| nodelay | 1 | 啟用無延遲模式 |
| interval | 10ms | 內部更新間隔 |
| resend | 2 | 快速重傳觸發次數 |
| nc | 1 | 禁用壅塞控制 (適合 SDR) |
| MTU | 1200 | 最大傳輸單元 |
| sndwnd/rcvwnd | 128 | 發送/接收窗口 |

---

## 4. 建置與測試

### 4.1 建置指令

```bash
cd sdr-telemetry

# 使用腳本
./scripts/build.sh

# 或手動
mkdir -p build && cd build
cmake -DCMAKE_BUILD_TYPE=Release -DBUILD_TESTING=ON ..
make -j$(nproc)
```

### 4.2 測試執行

```bash
# 執行所有測試
cd build && ctest --output-on-failure

# 測試結果
100% tests passed, 0 tests failed out of 9
Total Test time (real) = 3.01 sec
```

**測試清單**:
| 測試名稱 | 類型 | 說明 |
|----------|------|------|
| KCPConfigTest.DefaultValues | Unit | 驗證預設配置值 |
| KCPWrapperTest.ValidInitialization | Unit | 驗證正常初始化 |
| KCPWrapperTest.LegacyConstructor | Unit | 驗證舊版建構子 |
| KCPWrapperTest.MoveConstructor | Unit | 驗證 Move 語義 |
| KCPWrapperTest.MoveAssignment | Unit | 驗證 Move 賦值 |
| KCPWrapperTest.InitialStats | Unit | 驗證初始統計 |
| UtilityTest.CurrentTimeMs | Unit | 驗證時間工具函式 |
| EchoTest.SimpleEcho | Integration | 單次 Echo 測試 |
| EchoTest.MultipleMessages | Integration | 多次訊息測試 |

### 4.3 執行 Server/Client

```bash
# Terminal 1: 啟動 Server
./build/bin/sdr_server --config configs/server.json

# Terminal 2: 啟動 Client
./build/bin/sdr_client --config configs/client.json
```

**命令列選項**:

Server:
```
-c, --config FILE    指定 JSON 配置檔
-p, --port PORT      綁定埠號 (預設: 12345)
-b, --bind-ip IP     綁定 IP (預設: 0.0.0.0)
-h, --help           顯示說明
```

Client:
```
-c, --config FILE       指定 JSON 配置檔
-s, --server-ip IP      伺服器 IP (預設: 127.0.0.1)
-p, --server-port PORT  伺服器埠號 (預設: 12345)
-i, --interval MS       發送間隔毫秒 (預設: 1000)
-h, --help              顯示說明
```

---

## 5. 跨機器部署

### 5.1 部署腳本

```bash
# 部署到遠端機器
./scripts/deploy.sh drone_hostname

# 自訂安裝路徑
./scripts/deploy.sh drone_hostname /opt/sdr /etc/sdr
```

### 5.2 遠端執行

```bash
# 在機器 A (Server)
sdr_server --config /etc/sdr-telemetry/server.json

# 在機器 B (Client) - 修改 server_ip
sdr_client --server-ip 192.168.1.100 --server-port 12345
```

---

## 6. 技術細節

### 6.1 資料流程

```
Client                          Server
  │                               │
  │  ikcp_send("Hello")           │
  │         ↓                     │
  │  KCP 分片 + 加標頭            │
  │         ↓                     │
  │  output_callback()            │
  │         ↓                     │
  │  sendto() ──── UDP ────────→  │  recvfrom()
  │                               │      ↓
  │                               │  ikcp_input()
  │                               │      ↓
  │                               │  ikcp_recv() → "Hello"
  │                               │      ↓
  │                               │  ikcp_send("Echo: Hello")
  │                               │      ↓
  │  recvfrom() ←──── UDP ────── │  output_callback()
  │      ↓                        │
  │  ikcp_input()                 │
  │      ↓                        │
  │  ikcp_recv() → "Echo: Hello"  │
```

### 6.2 KCP 可靠性機制

1. **ARQ (Automatic Repeat reQuest)**: 自動重傳遺失封包
2. **序號管理**: 確保封包順序
3. **滑動窗口**: 控制發送速率
4. **快速重傳**: 收到 2 個後續 ACK 即觸發重傳 (不等 RTO)
5. **RTO 計算**: 動態調整超時時間

---

## 7. 後續整合建議

### 7.1 整合至 SDR Mesh Telemetry

1. **替換 Echo 邏輯**: 改為發送 MessagePack 格式的遙測資料
2. **加入 ZMQ**: Server 收到資料後透過 ZMQ PUB 廣播
3. **多 Client 支援**: 使用 `conv` 區分不同無人機

### 7.2 建議的下一步

```cpp
// 範例：發送 MessagePack 遙測資料
#include <nlohmann/json.hpp>

nlohmann::json telemetry;
telemetry["ts"] = current_time_ms();
telemetry["bat"] = get_batman_stats();
telemetry["rssi"] = get_wifi_rssi();

auto packed = nlohmann::json::to_msgpack(telemetry);
kcp.send(std::string(packed.begin(), packed.end()));
```

---

## 8. 相依性

| 項目 | 版本 | 來源 |
|------|------|------|
| KCP | latest | https://github.com/skywind3000/kcp |
| C++ 標準 | C++17 | - |
| CMake | >= 3.14 | - |
| GoogleTest | v1.14.0 | 自動透過 FetchContent 下載 |

---

## 9. 重構記錄

| 日期 | 變更 |
|------|------|
| 2026-02-08 | 初版實作於 `temp/kcp_test/` |
| 2026-02-08 | 重構至 `sdr-telemetry/`，新增配置系統、測試、部署腳本 |

---

## 10. 參考資料

- [KCP GitHub Repository](https://github.com/skywind3000/kcp)
- [KCP 協議說明 (中文)](https://github.com/skywind3000/kcp/blob/master/README.md)
- SDR Mesh 遙測系統設計文件: `docs/20260207_sdr_mesh_telemetry_plan.md`
- Telemetry Server 架構設計: `docs/20260208_telemetry_server_v2.md`
