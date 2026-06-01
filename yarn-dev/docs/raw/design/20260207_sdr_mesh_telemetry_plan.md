# 專案計畫書：SDR Mesh 高韌性遙測代理程式 (C++ Edition)

## 1. 專案概述

本計畫旨在為 SDR (Software Defined Radio) 節點開發一套高效能、低延遲的網路狀態回報工具。鑑於 SDR 頻寬受限 (約 10Mbps) 且鏈路不穩定的特性，本系統採用 **C++17** 開發，結合 **KCP 協定** 與 **MessagePack 序列化**，並直接透過 **Netlink** 或系統調用獲取 `batman-adv` 路由資訊，最終整合於 **Buildroot** 構建系統中。

## 2. 系統架構 (System Architecture)

系統運行於 User Space，但與 Kernel Space 緊密互動。

*   **資料層 (Data Layer)**:
    *   **Batman-adv**: 透過 Netlink (Genl) 或 `batctl` 獲取 TQ (Transmission Quality)、Originators。
    *   **Driver (nl80211)**: 透過 `libnl` 獲取 RSSI、SNR、Bitrate。

*   **處理層 (Processing Layer - C++17)**:
    *   **Collector**: 彙整資料，消除雜訊。
    *   **Serializer**: 使用 `nlohmann/json` 將資料轉為 MessagePack (Binary)。

*   **傳輸層 (Transport Layer)**:
    *   **KCP Protocol**: 應用層 ARQ，配置為非壅塞控制模式 (Turbo Mode)。
    *   **FEC (Forward Error Correction)**: (選配) 增加冗餘封包對抗隨機丟失。

*   **介面層 (Interface Layer)**:
    *   **UDP Socket**: 最終送出封包。

---

## 3. 技術規格與選型

| 模組 | 技術/庫 | 版本/備註 |
| --- | --- | --- |
| **語言標準** | **C++17** | 利用 RAII 管理資源，Lambda 簡化 Callback。 |
| **建置系統** | **CMake** | Buildroot 對 CMake 支援最完善。 |
| **通用 Netlink** | **libnl-3 / libnl-genl-3** | 標準 Linux Netlink 庫。 |
| **序列化** | **nlohmann/json** | Header-only，支援 JSON/MessagePack 互轉。 |
| **傳輸協定** | **ikcp** | 純 C 實作，需用 C++ Wrapper 封裝。 |
| **Target OS** | **Linux (Buildroot)** | 嵌入式極簡環境。 |

---

## 4. 模組實作細節 (Implementation Detail)

### 4.1. Buildroot 套件定義

這是最關鍵的第一步，確保所有依賴都能被編譯。

**檔案結構：**

```text
buildroot/package/sdr-telemetry/
├── Config.in
├── sdr-telemetry.mk
└── src/ (或是指向外部 git repo)
    ├── CMakeLists.txt
    ├── main.cpp
    ├── KCPWrapper.hpp
    └── ikcp.c
```

**Config.in:**

```kconfig
config BR2_PACKAGE_SDR_TELEMETRY
    bool "sdr-telemetry"
    depends on BR2_INSTALL_LIBSTDCPP
    select BR2_PACKAGE_LIBNL
    select BR2_PACKAGE_NLOHMANN_JSON
    help
      High resilience telemetry agent for SDR Mesh.
```

### 4.2. C++ 核心模組設計

#### A. Batman-adv 資訊獲取 (Hybrid 策略)

為了在「開發速度」與「執行效能」取得平衡，建議採用 **混合策略**：

*   **Wi-Fi 物理層 (RSSI/Noise)**：使用 `libnl` (正規作法，因為標準穩定)。
*   **Batman 路由層 (Originators)**：使用 `popen("batctl -f json o")` (務實作法)。
*   *理由*：Batman 的 Netlink 協議文件極少，且隨 Kernel 版本變動。新版 `batctl` 原生支援 JSON 輸出，在 C++ 裡解析 JSON 比手刻 Netlink parser 快 10 倍且不易出錯。

**程式碼示意 (C++17):**

```cpp
#include <nlohmann/json.hpp>
#include <array>
#include <memory>
#include <iostream>

// Helper: 執行 Shell 指令並取得輸出
std::string exec_cmd(const char* cmd) {
    std::array<char, 128> buffer;
    std::string result;
    std::unique_ptr<FILE, decltype(&pclose)> pipe(popen(cmd, "r"), pclose);
    if (!pipe) throw std::runtime_error("popen() failed!");
    while (fgets(buffer.data(), buffer.size(), pipe.get()) != nullptr) {
        result += buffer.data();
    }
    return result;
}

// 取得 Batman 資訊
nlohmann::json get_batman_stats() {
    try {
        // batctl -f json o (originators)
        // 假設 batctl 版本夠新支援 json 輸出
        std::string raw = exec_cmd("batctl -f json o"); 
        if(raw.empty()) return {};
        return nlohmann::json::parse(raw);
    } catch (...) {
        return {{"error", "batctl_fail"}};
    }
}
```

#### B. 序列化與傳輸 (MessagePack + KCP)

**資料流邏輯：**

```cpp
void loop() {
    // 1. 蒐集資料
    nlohmann::json payload;
    payload["ts"] = get_timestamp();
    payload["bat"] = get_batman_stats();
    
    // 2. 轉為二進制 (MessagePack) - 極速且省頻寬
    std::vector<uint8_t> packed = nlohmann::json::to_msgpack(payload);

    // 3. 送入 KCP
    // kcp_wrapper.send(packed);
    
    // 4. 驅動 KCP Update
    // kcp_wrapper.update();
}
```

---

## 5. 專案執行時程 (4週計畫)

### Phase 1: 環境與基礎建設 (Week 1)

**環境現況分析 (2026/02/07):**
*   GCC 版本: **10.4.0** (支援 C++17)。
*   C++ 支援: **目前未啟用** (Config 中 `BR2_TOOLCHAIN_BUILDROOT_CXX` 未勾選)。
*   Batctl 版本: **2021.0** (支援 JSON 輸出)。
*   Nlohmann-json: **Buildroot 內無此 Package**，需手動新增。

*   **任務**：
    1.  **啟用 C++ 支援**: 修改 `sdrone/configs/config.buildroot`，勾選 `C++` (`BR2_TOOLCHAIN_BUILDROOT_CXX=y`)。
    2.  **新增 `nlohmann-json`**: 下載 upstream buildroot 的 `package/nlohmann-json` 並移植至 `sdrone/buildroot/package/`。
    3.  配置 Buildroot，勾選 `libnl`, `nlohmann-json`, `batctl`。
    4.  建立 `package/sdr-telemetry` 結構。
    5.  撰寫 `CMakeLists.txt`，確認能 Cross-compile 出 Hello World。

*   **產出**：能在 SDR 開發板上運行的空殼程式。

### Phase 2: 數據介接 (Week 2)

*   **任務**：
    1.  實作 `exec_cmd` 封裝，測試讀取 `batctl` 輸出。
    2.  (進階) 研究 `libnl` 讀取 `nl80211` station info (如果 `batctl` 的資訊不夠底層的話)。
    3.  定義 JSON 資料結構。

*   **產出**：能在 Console 印出目前 Mesh 拓樸與 RSSI 的程式。

### Phase 3: 傳輸層實作 (Week 3)

*   **任務**：
    1.  引入 `ikcp.c`。
    2.  撰寫 C++ Wrapper (`KCPConnection` class)。
    3.  **關鍵調校**：
        *   `mtu`: 設定為 **1200** (SDR 安全值)。
        *   `nodelay`: **1, 10, 2, 1** (Turbo模式)。

*   **產出**：UDP 封包開始在網路上流動，且能透過 Wireshark (需裝 msgpack plugin) 解析。

### Phase 4: 整合測試與優化 (Week 4)

*   **任務**：
    1.  **壓力測試**：使用 `tc` 模擬 10Mbps / 10% loss 環境，觀察延遲。
    2.  **Systemd 整合**：撰寫 `.service` 檔，讓程式開機自動啟動並具備 Restart 機制。
    3.  **看門狗 (Watchdog)**：確保程式崩潰後能自動拉起。

*   **產出**：最終 Release Image。

---

## 6. 風險評估與備案

| 風險 | 影響 | 解決方案 |
| --- | --- | --- |
| **batctl 版本過舊** | 不支援 JSON 輸出，解析困難 | **Plan B**: 使用 `awk` 在 shell script 預處理成簡單格式再讀入，或硬著頭皮寫 C++ String Parser。 |
| **CPU 佔用過高** | 影響 SDR 訊號處理 | 降低回報頻率 (從 10Hz 降至 1Hz)；將 JSON 序列化移至獨立 Thread。 |
| **MTU 碎片化** | 封包在無線端被切碎導致掉包率爆增 | 在 KCP 層強制設定 MSS (Max Segment Size) < 1200 bytes。 |

---

## 7. 總結

採用 **C++17 + Buildroot** 是最適合長期維護的路線。

*   **開發效率**：依賴 `nlohmann/json` 和 `popen` 解決了 C 語言最大的痛點。
*   **執行效能**：Native Code 加上 KCP 協議，能最大化利用 10Mbps 的珍貴頻寬。
*   **部署便捷**：編譯出單一 Binary，無 Python 環境依賴問題。

**Buildroot 環境分析結果**:
目前 `sdrone` 的 Buildroot 環境 (GCC 10.4.0) 支援 C++17，但 **Config 尚未啟用 C++ 支援**，且缺少 `nlohmann-json` 套件。需優先處理 Toolchain 配置與套件補齊工作。
