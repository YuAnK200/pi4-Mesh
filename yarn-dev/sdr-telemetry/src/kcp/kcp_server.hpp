#pragma once

#include "../common/types.hpp"
#include "../../third_party/kcp/ikcp.h"

#include <arpa/inet.h>
#include <string>
#include <cstdint>
#include <functional>
#include <unordered_map>

namespace sdr {

struct KCPSession {
    ikcpcb* kcp = nullptr;
    struct sockaddr_in addr;       // drone's UDP address
    uint32_t conv = 0;
    std::string drone_id;          // from register payload
    std::string drone_ip;          // from register payload
    bool registered = false;       // true after REGISTER_ACK sent
    uint64_t last_active_ms = 0;
    // Desync detector. A session is considered desynced when BOTH:
    //   * many UDP packets have arrived without ikcp_recv ever yielding
    //     application data, AND
    //   * a long wall-clock window has passed since the last app message.
    // The packet count alone is not enough because a single fragmented
    // TELEMETRY (~10 KB) is chopped into ~9 KCP segments by the MTU and would
    // otherwise look like 9 "silent" packets even though it is healthy.
    uint32_t udp_pkts_since_app_msg = 0;
    uint64_t last_app_msg_ms = 0;       // updated on session create + every ikcp_recv yield
    uint64_t last_desync_reset_ms = 0;  // rate-limit consecutive resets
};

// Context passed as kcp->user for output callback
struct KCPSessionContext {
    class KCPServer* server;
    uint32_t conv;
};

class KCPServer {
public:
    explicit KCPServer(const KCPConfig& base_config, int bind_port);
    ~KCPServer();

    // Non-copyable, non-movable
    KCPServer(const KCPServer&) = delete;
    KCPServer& operator=(const KCPServer&) = delete;

    // Event loop integration
    int getSocketFd() const;
    void inputFromUDP();                      // recvfrom → demux by conv → ikcp_input
    void update();                            // ikcp_update all sessions
    uint32_t getNextUpdateMs() const;         // min(ikcp_check) across all sessions

    // Message I/O
    using MessageCallback = std::function<void(uint32_t conv, const std::string& data)>;
    void setMessageCallback(MessageCallback cb);  // called when ikcp_recv yields data
    void sendTo(uint32_t conv, const std::string& data);
    void sendTo(uint32_t conv, const void* data, size_t len);

    // Session management
    KCPSession* findSession(uint32_t conv);
    KCPSession* findSessionByIP(const std::string& ip);
    void removeSession(uint32_t conv);
    const std::unordered_map<uint32_t, KCPSession>& sessions() const;
    size_t cleanupInactiveSessions(uint64_t timeout_ms);  // returns count removed

    // Statistics
    size_t sessionCount() const;

    // Allow output callback to access sockfd
    int getSockFd() const { return sockfd_; }

private:
    KCPSession& getOrCreateSession(uint32_t conv, const struct sockaddr_in& addr);
    void resetSessionKCP(KCPSession& session);  // destroy & recreate ikcpcb in place
    static int outputCallback(const char* buf, int len, ikcpcb* kcp, void* user);

    // Desync is declared only when BOTH counters cross their threshold:
    //   * at least DESYNC_PKT_THRESHOLD UDP packets received with no app msg
    //   * at least DESYNC_TIME_THRESHOLD_MS ms elapsed since the last app msg
    // The combination prevents false positives from large fragmented telemetry
    // (one TELEMETRY ≈ 9 KCP segments at MTU 1200) while still catching a
    // truly stuck peer within ~8 s.
    static constexpr uint32_t DESYNC_PKT_THRESHOLD = 20;
    static constexpr uint64_t DESYNC_TIME_THRESHOLD_MS = 8000;
    // Minimum interval between two consecutive resets for the same conv. Stops
    // the warning loop when the peer is a stale legacy client that won't
    // recover until it is itself restarted.
    static constexpr uint64_t DESYNC_RESET_COOLDOWN_MS = 30000;

    KCPConfig base_config_;        // template for new sessions (conv field ignored)
    int sockfd_ = -1;
    std::unordered_map<uint32_t, KCPSession> sessions_;
    // Contexts must be stable pointers — stored separately
    std::unordered_map<uint32_t, KCPSessionContext> contexts_;
    MessageCallback on_message_;
};

}  // namespace sdr
