#include "kcp_server.hpp"

#include <sys/socket.h>
#include <unistd.h>
#include <fcntl.h>
#include <cstring>
#include <chrono>
#include <spdlog/spdlog.h>

namespace sdr {

static uint32_t currentTimeMs() {
    auto now = std::chrono::steady_clock::now();
    return static_cast<uint32_t>(
        std::chrono::duration_cast<std::chrono::milliseconds>(
            now.time_since_epoch()
        ).count()
    );
}

KCPServer::KCPServer(const KCPConfig& base_config, int bind_port)
    : base_config_(base_config) {
    // Create UDP socket
    sockfd_ = socket(AF_INET, SOCK_DGRAM, 0);
    if (sockfd_ < 0) {
        spdlog::error("[KCPServer] Failed to create socket");
        return;
    }

    // Set non-blocking
    int flags = fcntl(sockfd_, F_GETFL, 0);
    fcntl(sockfd_, F_SETFL, flags | O_NONBLOCK);

    // Bind
    struct sockaddr_in bind_addr;
    std::memset(&bind_addr, 0, sizeof(bind_addr));
    bind_addr.sin_family = AF_INET;
    bind_addr.sin_addr.s_addr = htonl(INADDR_ANY);
    bind_addr.sin_port = htons(static_cast<uint16_t>(bind_port));

    if (bind(sockfd_, reinterpret_cast<struct sockaddr*>(&bind_addr), sizeof(bind_addr)) < 0) {
        spdlog::error("[KCPServer] Failed to bind to port {}", bind_port);
        close(sockfd_);
        sockfd_ = -1;
        return;
    }

    spdlog::info("[KCPServer] Listening on port {}", bind_port);
}

KCPServer::~KCPServer() {
    // Release all KCP sessions
    for (auto& [conv, session] : sessions_) {
        if (session.kcp) {
            ikcp_release(session.kcp);
            session.kcp = nullptr;
        }
    }
    sessions_.clear();
    contexts_.clear();

    if (sockfd_ >= 0) {
        close(sockfd_);
        sockfd_ = -1;
    }
}

int KCPServer::getSocketFd() const {
    return sockfd_;
}

int KCPServer::outputCallback(const char* buf, int len, ikcpcb* /*kcp*/, void* user) {
    auto* ctx = static_cast<KCPSessionContext*>(user);
    auto* server = ctx->server;
    auto it = server->sessions_.find(ctx->conv);
    if (it == server->sessions_.end()) return -1;

    ssize_t sent = sendto(server->sockfd_, buf, static_cast<size_t>(len), 0,
                          reinterpret_cast<const struct sockaddr*>(&it->second.addr),
                          sizeof(struct sockaddr_in));
    return (sent > 0) ? 0 : -1;
}

KCPSession& KCPServer::getOrCreateSession(uint32_t conv, const struct sockaddr_in& addr) {
    auto it = sessions_.find(conv);
    if (it != sessions_.end()) {
        // Detect client reconnect: same conv but different source port means
        // the client process restarted. KCP sequence numbers reset to 0 on the
        // client side, so the old KCP state is stale — we must recreate it.
        if (it->second.addr.sin_port != addr.sin_port ||
            it->second.addr.sin_addr.s_addr != addr.sin_addr.s_addr) {
            spdlog::info("[KCPServer] Reconnect detected for conv=0x{:x} ({}:{} -> {}:{}), resetting session",
                         conv,
                         inet_ntoa(it->second.addr.sin_addr), ntohs(it->second.addr.sin_port),
                         inet_ntoa(addr.sin_addr), ntohs(addr.sin_port));
            if (it->second.kcp) {
                ikcp_release(it->second.kcp);
            }
            sessions_.erase(it);
            contexts_.erase(conv);
            // Fall through to create a fresh session below
        } else {
            return it->second;
        }
    }

    // Create new session
    KCPSession session;
    session.conv = conv;
    session.addr = addr;
    session.last_active_ms = currentTimeMs();
    session.last_app_msg_ms = session.last_active_ms;  // grace window from creation

    // Create context (must be stable pointer)
    auto& ctx = contexts_[conv];
    ctx.server = this;
    ctx.conv = conv;

    // Create KCP instance
    session.kcp = ikcp_create(conv, &ctx);
    if (!session.kcp) {
        spdlog::error("[KCPServer] Failed to create KCP for conv=0x{:x}", conv);
        // Return a reference to inserted (invalid) session
        sessions_[conv] = std::move(session);
        return sessions_[conv];
    }

    ikcp_setoutput(session.kcp, outputCallback);
    ikcp_nodelay(session.kcp, base_config_.nodelay, base_config_.interval_ms,
                 base_config_.resend, base_config_.nc);
    ikcp_wndsize(session.kcp, base_config_.sndwnd, base_config_.rcvwnd);
    ikcp_setmtu(session.kcp, base_config_.mtu);

    spdlog::info("[KCPServer] New session: conv=0x{:x} from {}:{}", conv, inet_ntoa(addr.sin_addr), ntohs(addr.sin_port));

    sessions_[conv] = std::move(session);
    return sessions_[conv];
}

void KCPServer::inputFromUDP() {
    if (sockfd_ < 0) return;

    char buffer[DEFAULT_BUFFER_SIZE];
    struct sockaddr_in src_addr;
    socklen_t addr_len = sizeof(src_addr);

    while (true) {
        ssize_t n = recvfrom(sockfd_, buffer, sizeof(buffer), 0,
                             reinterpret_cast<struct sockaddr*>(&src_addr), &addr_len);
        if (n < 0) break;
        if (n < 4) continue;  // too short for KCP header

        // Peek conv from first 4 bytes of KCP header (little-endian)
        uint32_t conv = ikcp_getconv(buffer);

        auto& session = getOrCreateSession(conv, src_addr);
        session.last_active_ms = currentTimeMs();
        session.addr = src_addr;  // update (NAT may change port)

        ikcp_input(session.kcp, buffer, static_cast<long>(n));
        session.udp_pkts_since_app_msg++;
    }

    // First, give every session a chance to deliver buffered app-layer data.
    // This MUST run before the desync check below, otherwise a burst of
    // packets in a single recvfrom loop (e.g., a client rapidly retransmitting
    // REGISTER while waiting for ACK) would push the counter past the
    // threshold and cause us to reset the KCP and discard a perfectly good
    // REGISTER segment that ikcp_recv was about to return.
    uint64_t now_ms = currentTimeMs();
    if (on_message_) {
        for (auto& [conv, session] : sessions_) {
            if (!session.kcp) continue;
            // Drain every assembled message. Sizing the buffer from
            // ikcp_peeksize is critical: a fixed 8 KB buffer truncates
            // large fragmented messages (a real-fleet TELEMETRY can be
            // ~10 KB), making ikcp_recv return -3 without removing the
            // entry. The message would then stay in rcv_queue forever,
            // eventually blocking the receive window and looking exactly
            // like a desync.
            while (true) {
                int peek = ikcp_peeksize(session.kcp);
                if (peek <= 0) break;
                std::string msg_buf(static_cast<size_t>(peek), '\0');
                int ret = ikcp_recv(session.kcp, msg_buf.data(), peek);
                if (ret <= 0) break;
                msg_buf.resize(static_cast<size_t>(ret));
                session.udp_pkts_since_app_msg = 0;  // progress: clear desync counter
                session.last_app_msg_ms = now_ms;
                on_message_(conv, msg_buf);
            }
        }
    }

    // Desync detector: a client running across a server restart keeps its
    // snd_nxt high while the new server's rcv_nxt starts at 0. ikcp_input
    // returns 0 but ikcp_recv never delivers anything. Recreating the KCP
    // context bounds memory; real recovery requires the client to also reset
    // (new ephemeral port). Resets are rate-limited and require BOTH a packet
    // count and a wall-clock window to be exceeded so that a healthy
    // fragmented TELEMETRY (~9 segments per second) is never misread as a
    // desync.
    for (auto& [conv, session] : sessions_) {
        if (!session.kcp) continue;
        if (session.udp_pkts_since_app_msg < DESYNC_PKT_THRESHOLD) continue;
        if (now_ms - session.last_app_msg_ms < DESYNC_TIME_THRESHOLD_MS) continue;

        if (now_ms - session.last_desync_reset_ms > DESYNC_RESET_COOLDOWN_MS) {
            spdlog::warn("[KCPServer] Desync on conv=0x{:x} from {}:{} "
                         "({} UDP pkts, {} ms silent). Resetting KCP. "
                         "If this repeats, the client is stuck and must restart.",
                         conv, inet_ntoa(session.addr.sin_addr), ntohs(session.addr.sin_port),
                         session.udp_pkts_since_app_msg,
                         now_ms - session.last_app_msg_ms);
            resetSessionKCP(session);
            session.last_desync_reset_ms = now_ms;
            session.last_app_msg_ms = now_ms;  // give the fresh KCP a grace window
        } else {
            // In cooldown: silently clear the counter so we don't grow
            // unbounded state, but skip the reset and the warning.
            session.udp_pkts_since_app_msg = 0;
        }
    }
}

void KCPServer::resetSessionKCP(KCPSession& session) {
    if (session.kcp) {
        ikcp_release(session.kcp);
        session.kcp = nullptr;
    }
    auto& ctx = contexts_[session.conv];
    ctx.server = this;
    ctx.conv = session.conv;
    session.kcp = ikcp_create(session.conv, &ctx);
    if (!session.kcp) {
        spdlog::error("[KCPServer] resetSessionKCP: ikcp_create failed for conv=0x{:x}", session.conv);
        return;
    }
    ikcp_setoutput(session.kcp, outputCallback);
    ikcp_nodelay(session.kcp, base_config_.nodelay, base_config_.interval_ms,
                 base_config_.resend, base_config_.nc);
    ikcp_wndsize(session.kcp, base_config_.sndwnd, base_config_.rcvwnd);
    ikcp_setmtu(session.kcp, base_config_.mtu);
    session.udp_pkts_since_app_msg = 0;
    session.last_app_msg_ms = currentTimeMs();
}

void KCPServer::update() {
    uint32_t now = currentTimeMs();
    for (auto& [conv, session] : sessions_) {
        if (session.kcp) {
            ikcp_update(session.kcp, now);
        }
    }
}

uint32_t KCPServer::getNextUpdateMs() const {
    if (sessions_.empty()) return 100;  // fallback

    uint32_t now = currentTimeMs();
    uint32_t min_wait = 100;  // max 100ms

    for (const auto& [conv, session] : sessions_) {
        if (!session.kcp) continue;
        uint32_t next = ikcp_check(session.kcp, now);
        uint32_t wait = (next > now) ? (next - now) : 0;
        if (wait < min_wait) {
            min_wait = wait;
        }
    }
    return min_wait;
}

void KCPServer::setMessageCallback(MessageCallback cb) {
    on_message_ = std::move(cb);
}

void KCPServer::sendTo(uint32_t conv, const std::string& data) {
    sendTo(conv, data.data(), data.size());
}

void KCPServer::sendTo(uint32_t conv, const void* data, size_t len) {
    auto it = sessions_.find(conv);
    if (it == sessions_.end() || !it->second.kcp) {
        spdlog::error("[KCPServer] sendTo: unknown conv=0x{:x}", conv);
        return;
    }
    ikcp_send(it->second.kcp, static_cast<const char*>(data), static_cast<int>(len));
}

KCPSession* KCPServer::findSession(uint32_t conv) {
    auto it = sessions_.find(conv);
    return (it != sessions_.end()) ? &it->second : nullptr;
}

void KCPServer::removeSession(uint32_t conv) {
    auto it = sessions_.find(conv);
    if (it == sessions_.end()) return;

    spdlog::info("[KCPServer] Removing session: conv=0x{:x}", conv);
    if (it->second.kcp) {
        ikcp_release(it->second.kcp);
    }
    sessions_.erase(it);
    contexts_.erase(conv);
}

KCPSession* KCPServer::findSessionByIP(const std::string& ip) {
    for (auto& [conv, session] : sessions_) {
        if (session.drone_ip == ip) {
            return &session;
        }
    }
    return nullptr;
}

const std::unordered_map<uint32_t, KCPSession>& KCPServer::sessions() const {
    return sessions_;
}

size_t KCPServer::cleanupInactiveSessions(uint64_t timeout_ms) {
    uint64_t now = currentTimeMs();
    size_t removed = 0;

    for (auto it = sessions_.begin(); it != sessions_.end();) {
        if ((now - it->second.last_active_ms) > timeout_ms) {
            spdlog::info("[KCPServer] Removing inactive session: conv=0x{:x}", it->first);
            if (it->second.kcp) {
                ikcp_release(it->second.kcp);
            }
            contexts_.erase(it->first);
            it = sessions_.erase(it);
            removed++;
        } else {
            ++it;
        }
    }
    return removed;
}

size_t KCPServer::sessionCount() const {
    return sessions_.size();
}

}  // namespace sdr
