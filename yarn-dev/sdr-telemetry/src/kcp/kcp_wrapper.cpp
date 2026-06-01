#include "kcp_wrapper.hpp"

#include <sys/socket.h>
#include <unistd.h>
#include <fcntl.h>
#include <chrono>
#include <cstring>
#include <spdlog/spdlog.h>

namespace sdr {

uint32_t currentTimeMs() {
    auto now = std::chrono::steady_clock::now();
    return static_cast<uint32_t>(
        std::chrono::duration_cast<std::chrono::milliseconds>(
            now.time_since_epoch()
        ).count()
    );
}

KCPWrapper::KCPWrapper(const KCPConfig& config, const std::string& remote_ip, int remote_port, int bind_port) {
    init(config, remote_ip, remote_port, bind_port);
}

KCPWrapper::KCPWrapper(uint32_t conv, const std::string& ip, int port, int bind_port) {
    KCPConfig config;
    config.conv = conv;
    init(config, ip, port, bind_port);
}

KCPWrapper::~KCPWrapper() {
    cleanup();
}

KCPWrapper::KCPWrapper(KCPWrapper&& other) noexcept
    : kcp_(other.kcp_)
    , sockfd_(other.sockfd_)
    , remoteAddr_(other.remoteAddr_)
    , lastRecvAddr_(other.lastRecvAddr_)
    , isServer_(other.isServer_)
    , lastError_(other.lastError_)
    , stats_(other.stats_)
{
    other.kcp_ = nullptr;
    other.sockfd_ = -1;

    // Update KCP user pointer
    if (kcp_) {
        kcp_->user = this;
    }
}

KCPWrapper& KCPWrapper::operator=(KCPWrapper&& other) noexcept {
    if (this != &other) {
        cleanup();

        kcp_ = other.kcp_;
        sockfd_ = other.sockfd_;
        remoteAddr_ = other.remoteAddr_;
        lastRecvAddr_ = other.lastRecvAddr_;
        isServer_ = other.isServer_;
        lastError_ = other.lastError_;
        stats_ = other.stats_;

        other.kcp_ = nullptr;
        other.sockfd_ = -1;

        if (kcp_) {
            kcp_->user = this;
        }
    }
    return *this;
}

void KCPWrapper::init(const KCPConfig& config, const std::string& remote_ip, int remote_port, int bind_port) {
    lastError_ = ErrorCode::OK;

    // 1. Create UDP Socket
    sockfd_ = socket(AF_INET, SOCK_DGRAM, 0);
    if (sockfd_ < 0) {
        lastError_ = ErrorCode::SOCKET_CREATE_FAILED;
        spdlog::error("[KCPWrapper] Failed to create socket");
        return;
    }

    // 2. Set Non-blocking
    int flags = fcntl(sockfd_, F_GETFL, 0);
    fcntl(sockfd_, F_SETFL, flags | O_NONBLOCK);

    // 3. Bind
    struct sockaddr_in bind_addr;
    memset(&bind_addr, 0, sizeof(bind_addr));
    bind_addr.sin_family = AF_INET;
    bind_addr.sin_addr.s_addr = htonl(INADDR_ANY);
    bind_addr.sin_port = htons(static_cast<uint16_t>(bind_port));

    if (bind(sockfd_, reinterpret_cast<struct sockaddr*>(&bind_addr), sizeof(bind_addr)) < 0) {
        close(sockfd_);
        sockfd_ = -1;
        lastError_ = ErrorCode::SOCKET_BIND_FAILED;
        spdlog::error("[KCPWrapper] Failed to bind socket to port {}", bind_port);
        return;
    }

    isServer_ = (bind_port > 0);
    memset(&lastRecvAddr_, 0, sizeof(lastRecvAddr_));

    // 4. Setup Remote Address
    memset(&remoteAddr_, 0, sizeof(remoteAddr_));
    remoteAddr_.sin_family = AF_INET;
    remoteAddr_.sin_port = htons(static_cast<uint16_t>(remote_port));
    inet_pton(AF_INET, remote_ip.c_str(), &remoteAddr_.sin_addr);

    // 5. Create KCP
    kcp_ = ikcp_create(config.conv, this);
    if (!kcp_) {
        close(sockfd_);
        sockfd_ = -1;
        lastError_ = ErrorCode::KCP_CREATE_FAILED;
        spdlog::error("[KCPWrapper] Failed to create KCP");
        return;
    }

    ikcp_setoutput(kcp_, outputCallback);

    // 6. Configure KCP
    ikcp_nodelay(kcp_, config.nodelay, config.interval_ms, config.resend, config.nc);
    ikcp_wndsize(kcp_, config.sndwnd, config.rcvwnd);
    ikcp_setmtu(kcp_, config.mtu);

    spdlog::info("[KCPWrapper] Initialized (conv={}, mtu={}, server={})",
                 config.conv, config.mtu, isServer_ ? "yes" : "no");
}

void KCPWrapper::cleanup() {
    if (kcp_) {
        ikcp_release(kcp_);
        kcp_ = nullptr;
    }
    if (sockfd_ >= 0) {
        close(sockfd_);
        sockfd_ = -1;
    }
}

int KCPWrapper::outputCallback(const char* buf, int len, ikcpcb* /*kcp*/, void* user) {
    auto* wrapper = static_cast<KCPWrapper*>(user);

    // Determine target address
    struct sockaddr_in* target = &wrapper->remoteAddr_;
    if (wrapper->isServer_ && wrapper->lastRecvAddr_.sin_port != 0) {
        target = &wrapper->lastRecvAddr_;
    }

    ssize_t sent = sendto(wrapper->sockfd_, buf, static_cast<size_t>(len), 0,
                          reinterpret_cast<struct sockaddr*>(target), sizeof(struct sockaddr_in));

    if (sent > 0) {
        wrapper->stats_.bytesSent += static_cast<uint64_t>(sent);
        wrapper->stats_.packetsSent++;
    }

    return 0;  // KCP expects 0 on success
}

void KCPWrapper::updateKCP() {
    if (!isValid()) return;
    ikcp_update(kcp_, currentTimeMs());
}

void KCPWrapper::update() {
    updateKCP();
    inputFromUDP();
}

int KCPWrapper::getSocketFd() const {
    return sockfd_;
}

uint32_t KCPWrapper::getNextUpdateMs() const {
    if (!kcp_) return 100;  // fallback
    uint32_t now = currentTimeMs();
    uint32_t next = ikcp_check(kcp_, now);
    return (next > now) ? (next - now) : 0;
}

void KCPWrapper::inputFromUDP() {
    char buffer[DEFAULT_BUFFER_SIZE];
    struct sockaddr_in src_addr;
    socklen_t addr_len = sizeof(src_addr);

    while (true) {
        ssize_t n = recvfrom(sockfd_, buffer, sizeof(buffer), 0,
                             reinterpret_cast<struct sockaddr*>(&src_addr), &addr_len);
        if (n < 0) break;  // Nothing to read (or error)

        // Track who sent this (for server to reply)
        if (isServer_) {
            lastRecvAddr_ = src_addr;
        }

        ikcp_input(kcp_, buffer, static_cast<long>(n));

        stats_.bytesReceived += static_cast<uint64_t>(n);
        stats_.packetsReceived++;
    }
}

void KCPWrapper::send(const std::string& msg) {
    send(msg.data(), msg.size());
}

void KCPWrapper::send(const void* data, size_t len) {
    if (!isValid()) return;
    ikcp_send(kcp_, static_cast<const char*>(data), static_cast<int>(len));
}

int KCPWrapper::recv(std::string& msg) {
    char buffer[DEFAULT_BUFFER_SIZE];
    int n = recv(buffer, sizeof(buffer));
    if (n > 0) {
        msg.assign(buffer, static_cast<size_t>(n));
    }
    return n;
}

int KCPWrapper::recv(void* buffer, size_t max_len) {
    if (!isValid()) return -1;
    return ikcp_recv(kcp_, static_cast<char*>(buffer), static_cast<int>(max_len));
}

int KCPWrapper::getLocalPort() const {
    if (sockfd_ < 0) return -1;

    struct sockaddr_in addr;
    socklen_t len = sizeof(addr);
    if (getsockname(sockfd_, reinterpret_cast<struct sockaddr*>(&addr), &len) < 0) {
        return -1;
    }
    return ntohs(addr.sin_port);
}

}  // namespace sdr
