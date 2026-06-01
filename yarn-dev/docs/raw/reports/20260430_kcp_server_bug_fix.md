# KCP Server Bug Fix - 2026-04-30

## 問題描述

用戶回報 telemetry 有問題，需要確認 KCP 是否出錯。排查過程發現 sdr-server 雖然有建立 KCP sessions，但完全沒收到 telemetry 數據。

## 排查過程

### 1. 權限問題導致 Server 崩潰

**現象**：
- `strace` 顯示 server 啟動後約 2 分鐘被 SIGABRT 殺掉
- 錯誤訊息：`Failed opening file /tmp/sdr-server.log for writing: Permission denied`

**原因**：
- `/tmp/sdr-server.log` 權限為 `644 (rw-r--r--)`，server 以非 root 身分運行時無法寫入

**解決**：
```bash
rm -f /tmp/sdr-server.log && touch /tmp/sdr-server.log && chmod 666 /tmp/sdr-server.log
```

---

### 2. KCP 處理順序錯誤

**現象**：
- `mock_client` 測試顯示 REGISTER 成功（REGISTER_ACK 能送達）
- 但 TELEMETRY 數據 server 完全收不到
- `ikcp_recv()` 一直返回 -1

**原因**：
在 `kcp_server.cpp` 的 `inputFromUDP()` 中：
1. 呼叫 `ikcp_input()` 餵入數據
2. 立即呼叫 `ikcp_recv()` 嘗試接收應用層數據
3. **但中間沒有呼叫 `ikcp_update()`**，導致 KCP 狀態沒更新，無法處理接收到的數據

**修復**（`kcp_server.cpp:168-174`）：
```cpp
ikcp_input(session.kcp, buffer, static_cast<long>(n));
spdlog::debug("[KCPServer] ikcp_input: {} bytes from {}:{} for conv=0x{:x}",
              n, inet_ntoa(src_addr.sin_addr), ntohs(src_addr.sin_port), conv);

// Update this session immediately so KCP can process the newly received data
// and send ACK back. Without this, ikcp_recv may fail to return data.
ikcp_update(session.kcp, currentTimeMs());
```

---

### 3. KCPWrapper::send() 沒呼叫 ikcp_flush()

**現象**：
- Server 送 REGISTER_ACK 有成功（因為 `sendTo()` 有加 `ikcp_flush()`）
- Client 送 TELEMETRY 沒成功（因為 `KCPWrapper::send()` 沒呼叫 `ikcp_flush()`）

**原因**：
`kcp_wrapper.cpp` 的 `send()` 只呼叫 `ikcp_send()`，但沒呼叫 `ikcp_flush()`，導致數據留在 KCP 緩衝區沒送出去。

**修復**（`kcp_wrapper.cpp:213-216`）：
```cpp
void KCPWrapper::send(const void* data, size_t len) {
    if (!isValid()) return;
    ikcp_send(kcp_, static_cast<const char*>(data), static_cast<int>(len));
    // Flush immediately so data goes out without waiting for next update
    ikcp_flush(kcp_);
}
```

---

### 4. 【根本原因】zmq::poll() 不支援標準 socket fd

**現象**：
- `strace` 確認 `mock_client` 真的在發送 UDP 封包（`sendto() = 156` 成功）
- 但 server **完全沒收到任何 UDP 封包**
- `tcpdump -i lo -n 'udp port 12345'` 顯示 `0 packets captured`
- Server log 完全沒有 `ikcp_input` debug 輸出
- `poll()` 根本沒檢測到 UDP 事件

**原因**：
在 `server/main.cpp` 中，使用 `zmq::poll()` 同時監聽 ZMQ socket 和標準 UDP socket：
```cpp
zmq::pollitem_t items[] = {
    { static_cast<void*>(pull), 0, ZMQ_POLLIN, 0 },
    { nullptr, kcp_server.getSocketFd(), ZMQ_POLLIN, 0 }  // ❌ 錯誤！ZMQ poll 不支援標準 socket fd
};
zmq::poll(items, 2, std::chrono::milliseconds(timeout_ms));
```

**ZeroMQ 的 `zmq::poll()` 不支援監聽標準 socket fd（UDP）！** 導致 `poll()` 根本沒檢測到 UDP 事件，`inputFromUDP()` 沒被呼叫。

**解決方案**：改用標準 `poll()` 同時監聽 ZMQ fd 和 UDP socket fd：

**修復**（`server/main.cpp:196-260`）：
```cpp
// Main event loop: POSIX poll (use standard poll() for mixed ZMQ + UDP)
int zmq_fd = zmq::getsockopt<int>(pull, ZMQ_FD);  // ZeroMQ fd (edge-triggered!)

while (g_running) {
    kcp_server.update();
    kcp_server.tryRecvMessages();

    long timeout_ms = static_cast<long>(kcp_server.getNextUpdateMs());

    // Use standard poll() for mixed ZMQ fd + UDP fd
    struct pollfd fds[2];
    fds[0].fd = zmq_fd;  // ZeroMQ fd
    fds[0].events = POLLIN;
    fds[1].fd = kcp_server.getSocketFd();  // KCP UDP fd
    fds[1].events = POLLIN;

    spdlog::debug("[Main] poll: timeout_ms={}, zmq_fd={}, udp_fd={}", timeout_ms, fds[0].fd, fds[1].fd);

    int poll_ret = poll(fds, 2, static_cast<int>(timeout_ms));
    if (poll_ret < 0 && errno == EINTR) {
        continue;
    }

    // ZeroMQ PULL ready (edge-triggered: drain all messages)
    if (fds[0].revents & POLLIN) {
        // ... handle ZMQ messages
    }

    // UDP ready
    if (fds[1].revents & POLLIN) {
        spdlog::debug("[Main] UDP poll event, calling inputFromUDP()");
        kcp_server.inputFromUDP();
    }
}
```

---

## 完整修復列表

### kcp_server.cpp
1. ✅ `outputCallback()` 添加 debug 輸出，確認數據有送達
2. ✅ `inputFromUDP()` 添加 `getsockname()` 驗證綁定，添加 debug 輸出
3. ✅ `sendTo()` 添加 `ikcp_flush()` 確保數據立即發送
4. ✅ `tryRecvMessages()` 新函數，從 `inputFromUDP()` 分離出來，在主循環中呼叫
5. ✅ `ikcp_input()` 後添加 `ikcp_update()` 呼叫

### kcp_server.hpp
1. ✅ 添加 `tryRecvMessages()` 聲明

### kcp_wrapper.cpp
1. ✅ `send()` 添加 `ikcp_flush()` 呼叫

### server/main.cpp
1. ✅ 改用標準 `poll()` 同時監聽 ZMQ fd 和 UDP fd
2. ✅ 添加更多 debug 輸出

---

## 測試驗證

### 1. 權限問題
```bash
rm -f /tmp/sdr-server.log && touch /tmp/sdr-server.log && chmod 666 /tmp/sdr-server.log
```

### 2. 編譯
```bash
cd /home/k2sam/mesh_drone/yarn/sdr-telemetry
bash scripts/build.sh Release ON
```

### 3. 啟動 server（確認在跑）
```bash
rm -f /tmp/sdr-server.log
/home/k2sam/mesh_drone/yarn/sdr-telemetry/build/bin/sdr_server --config /home/k2sam/mesh_drone/yarn/sdr-telemetry/configs/server.json > /tmp/sdr-server.log 2>&1 &
sleep 3
ps aux | grep sdr_server | grep -v grep
tail -15 /tmp/sdr-server.log  # 應看到 "Listening on ... (sockfd=...)"
```

### 4. 用 mock_client 測試
```bash
/home/k2sam/mesh_drone/yarn/sdr-telemetry/build/bin/mock_client 127.0.0.1 12345 test-drone 1000
# 應看到：
# [Register] Sending REGISTER...
# [Register] ACK received — starting telemetry stream
# [Telemetry] Sent: ...
```

### 5. 檢查 server log
```bash
tail -50 /tmp/sdr-server.log | grep -E "debug|REGISTER|TELEMETRY|ikcp"
# 應看到：
# [debug] [KCPServer] ikcp_input: ... bytes from ...
# [info] [Gateway] Drone ... registered, conv=...
# [info] [Gateway] TELEMETRY from ...
```

---

## 總結

排查過程發現 **4 個主要問題**：

| 問題 | 現象 | 原因 | 解決 |
|------|------|------|------|
| 1. 權限問題 | Server 被 SIGABRT 殺掉 | `/tmp/sdr-server.log` 權限不足 | `chmod 666 /tmp/sdr-server.log` |
| 2. KCP 處理順序 | `ikcp_recv()` 返回 -1 | `ikcp_input()` 後沒呼叫 `ikcp_update()` | 添加 `ikcp_update()` 呼叫 |
| 3. KCPWrapper::send() | Client TELEMETRY 送不出去 | 沒呼叫 `ikcp_flush()` | 添加 `ikcp_flush()` 呼叫 |
| 4. **根本原因** | Server 完全收不到 UDP 封包 | `zmq::poll()` 不支援標準 socket fd | **改用標準 `poll()`** |

**最根本的問題是第 4 點**：`zmq::poll()` 不支援監聽標準 socket fd，導致整個 UDP 接收機制完全失效。
