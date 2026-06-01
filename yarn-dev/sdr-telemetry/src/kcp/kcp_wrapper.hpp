#pragma once

#include "../common/types.hpp"
#include "../../third_party/kcp/ikcp.h"

#include <arpa/inet.h>
#include <string>
#include <cstdint>
#include <functional>

namespace sdr {

// Helper to get current time in milliseconds
uint32_t currentTimeMs();

class KCPWrapper {
public:
    // Constructor with full config
    KCPWrapper(const KCPConfig& config, const std::string& remote_ip, int remote_port, int bind_port = 0);

    // Legacy constructor for backwards compatibility
    KCPWrapper(uint32_t conv, const std::string& ip, int port, int bind_port = 0);

    // Destructor
    ~KCPWrapper();

    // Non-copyable
    KCPWrapper(const KCPWrapper&) = delete;
    KCPWrapper& operator=(const KCPWrapper&) = delete;

    // Move semantics
    KCPWrapper(KCPWrapper&& other) noexcept;
    KCPWrapper& operator=(KCPWrapper&& other) noexcept;

    // Call this repeatedly in main loop
    void update();

    // Split update for external event loop integration
    void updateKCP();                    // ikcp_update only, no UDP I/O
    void inputFromUDP();                 // read UDP → ikcp_input
    int getSocketFd() const;             // expose sockfd_ for poll/select
    uint32_t getNextUpdateMs() const;    // ikcp_check() → ms until next needed update

    // Send a message (KCP handles reliability)
    void send(const std::string& msg);
    void send(const void* data, size_t len);

    // Receive a message (returns bytes received, -1 if nothing)
    int recv(std::string& msg);
    int recv(void* buffer, size_t max_len);

    // Check if socket is valid
    bool isValid() const { return sockfd_ >= 0 && kcp_ != nullptr; }

    // Get last error
    ErrorCode getLastError() const { return lastError_; }

    // Get local bound port (useful when bind_port was 0)
    int getLocalPort() const;

    // Statistics (for debugging)
    struct Stats {
        uint64_t bytesSent = 0;
        uint64_t bytesReceived = 0;
        uint64_t packetsSent = 0;
        uint64_t packetsReceived = 0;
    };
    Stats getStats() const { return stats_; }

private:
    void init(const KCPConfig& config, const std::string& remote_ip, int remote_port, int bind_port);
    void cleanup();

    // Static callback for KCP output
    static int outputCallback(const char* buf, int len, ikcpcb* kcp, void* user);

    ikcpcb* kcp_ = nullptr;
    int sockfd_ = -1;
    struct sockaddr_in remoteAddr_;
    struct sockaddr_in lastRecvAddr_;  // For server to reply
    bool isServer_ = false;
    ErrorCode lastError_ = ErrorCode::OK;
    Stats stats_;
};

}  // namespace sdr
