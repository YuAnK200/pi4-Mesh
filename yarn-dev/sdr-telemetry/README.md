# SDR Telemetry

基於 KCP 協議的高韌性遙測通訊系統，專為 SDR (Software Defined Radio) 網路環境設計。

## 特性

- **KCP 可靠傳輸**: 應用層 ARQ 協議，低延遲可靠傳輸
- **SDR 優化**: Turbo 模式配置，適合 10Mbps 低頻寬環境
- **配置靈活**: 支援 JSON 配置檔與命令列參數
- **跨平台**: 支援本地開發與 Buildroot 嵌入式部署
- **測試完備**: GoogleTest 單元測試與整合測試

## 快速開始

### 編譯

```bash
# 本地編譯
./scripts/build.sh

# 或手動
mkdir -p build && cd build
cmake -DCMAKE_BUILD_TYPE=Release ..
make -j$(nproc)
```

### 運行

```bash
# Terminal 1: 啟動 Server
./build/bin/sdr_server --config configs/server.json

# Terminal 2: 啟動 Client
./build/bin/sdr_client --config configs/client.json
```

### 命令列選項

**Server:**
```
-c, --config FILE    指定 JSON 配置檔
-p, --port PORT      綁定埠號 (預設: 12345)
-b, --bind-ip IP     綁定 IP (預設: 0.0.0.0)
-h, --help           顯示說明
```

**Client:**
```
-c, --config FILE       指定 JSON 配置檔
-s, --server-ip IP      伺服器 IP (預設: 127.0.0.1)
-p, --server-port PORT  伺服器埠號 (預設: 12345)
-i, --interval MS       發送間隔毫秒 (預設: 1000)
-h, --help              顯示說明
```

## 專案結構

```
sdr-telemetry/
├── CMakeLists.txt          # 頂層 CMake
├── cmake/                  # CMake 模組
├── third_party/kcp/        # KCP 協議庫
├── src/
│   ├── common/             # 共用模組 (config, types)
│   ├── kcp/                # KCP 封裝
│   ├── server/             # Server 應用
│   └── client/             # Client 應用
├── tests/                  # 測試
├── scripts/                # 建置/部署腳本
└── configs/                # 配置範例
```

## 測試

```bash
cd build
ctest --output-on-failure
```

## 跨機器部署

```bash
# 修改 configs/client.json 中的 server_ip
# 部署到遠端機器
./scripts/deploy.sh drone_hostname
```

## KCP 參數說明

| 參數 | 預設值 | 說明 |
|------|--------|------|
| conv | 0x11223344 | 會話 ID (兩端需一致) |
| mtu | 1200 | 最大傳輸單元 (SDR 安全值) |
| nodelay | 1 | 無延遲模式 |
| interval_ms | 10 | 內部更新間隔 |
| resend | 2 | 快速重傳觸發次數 |
| nc | 1 | 禁用壅塞控制 |

## License

MIT
