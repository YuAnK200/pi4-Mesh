#include "fc_telemetry_collector.hpp"

#include <arpa/inet.h>
#include <cerrno>
#include <cstring>
#include <fcntl.h>
#include <netinet/in.h>
#include <poll.h>
#include <sys/socket.h>
#include <unistd.h>

#include <spdlog/spdlog.h>

namespace sdr {

FcTelemetryCollector::FcTelemetryCollector(const FcTelemetryConfig& cfg)
    : cfg_(cfg) {}

FcTelemetryCollector::~FcTelemetryCollector() {
    stop();
}

bool FcTelemetryCollector::start() {
    if (started_.load(std::memory_order_acquire)) {
        return true;
    }

    int fd = ::socket(AF_INET, SOCK_DGRAM | SOCK_NONBLOCK | SOCK_CLOEXEC, 0);
    if (fd < 0) {
        spdlog::warn("[FcTelemetry] socket() failed: {}", std::strerror(errno));
        return false;
    }

    // No SO_REUSEADDR: UDP has no TIME_WAIT, and we want a real EADDRINUSE
    // when something else (or a stale instance) already holds the port —
    // the client will then warn and continue running without FC telemetry,
    // per acceptance criteria in plan §8.
    sockaddr_in addr{};
    addr.sin_family = AF_INET;
    addr.sin_port   = htons(static_cast<uint16_t>(cfg_.port));
    if (::inet_pton(AF_INET, cfg_.bind_ip.c_str(), &addr.sin_addr) != 1) {
        spdlog::warn("[FcTelemetry] invalid bind_ip '{}', falling back to 0.0.0.0",
                     cfg_.bind_ip);
        addr.sin_addr.s_addr = htonl(INADDR_ANY);
    }

    if (::bind(fd, reinterpret_cast<sockaddr*>(&addr), sizeof(addr)) < 0) {
        spdlog::warn("[FcTelemetry] bind {}:{} failed: {}",
                     cfg_.bind_ip, cfg_.port, std::strerror(errno));
        ::close(fd);
        return false;
    }

    sock_fd_ = fd;
    running_.store(true, std::memory_order_release);
    started_.store(true, std::memory_order_release);
    thr_ = std::thread(&FcTelemetryCollector::runRecvLoop, this);
    return true;
}

void FcTelemetryCollector::stop() {
    if (!running_.exchange(false)) {
        // Already stopped (or never started); still join just in case start()
        // succeeded but stop() is being called twice.
        if (thr_.joinable()) thr_.join();
        if (sock_fd_ >= 0) {
            ::close(sock_fd_);
            sock_fd_ = -1;
        }
        started_.store(false, std::memory_order_release);
        return;
    }

    // Wake the poll() in the recv thread by closing the socket. The thread
    // checks running_ before re-polling, so it will exit cleanly.
    if (sock_fd_ >= 0) {
        ::shutdown(sock_fd_, SHUT_RDWR);
    }

    if (thr_.joinable()) thr_.join();

    if (sock_fd_ >= 0) {
        ::close(sock_fd_);
        sock_fd_ = -1;
    }
    started_.store(false, std::memory_order_release);
}

void FcTelemetryCollector::runRecvLoop() {
    std::vector<uint8_t> buf(kMaxPacketBytes + 1);  // +1 to detect oversize

    while (running_.load(std::memory_order_acquire)) {
        pollfd pfd{sock_fd_, POLLIN, 0};
        int pr = ::poll(&pfd, 1, 200);  // 200ms — bounds stop() latency
        if (pr < 0) {
            if (errno == EINTR) continue;
            spdlog::warn("[FcTelemetry] poll() error: {}", std::strerror(errno));
            break;
        }
        if (pr == 0) continue;
        if (!(pfd.revents & POLLIN)) continue;

        // Drain everything currently queued; we only keep the newest.
        std::optional<nlohmann::json> newest;
        bool any_oversize = false;
        bool any_parse_err = false;

        for (;;) {
            ssize_t n = ::recv(sock_fd_, buf.data(), buf.size(), 0);
            if (n < 0) {
                if (errno == EAGAIN || errno == EWOULDBLOCK) break;
                if (errno == EINTR) continue;
                spdlog::warn("[FcTelemetry] recv() error: {}", std::strerror(errno));
                break;
            }
            if (n == 0) continue;

            if (static_cast<size_t>(n) > kMaxPacketBytes) {
                any_oversize = true;
                continue;
            }

            auto j = nlohmann::json::parse(buf.data(), buf.data() + n,
                                           /*cb*/nullptr, /*allow_exceptions*/false);
            if (j.is_discarded() || !j.is_object()) {
                any_parse_err = true;
                continue;
            }
            newest = std::move(j);
        }

        if (any_oversize) {
            spdlog::warn("[FcTelemetry] dropped oversize packet (> {} bytes)",
                         kMaxPacketBytes);
        }
        if (any_parse_err) {
            spdlog::debug("[FcTelemetry] dropped malformed / non-object JSON packet");
        }
        if (newest) {
            std::lock_guard<std::mutex> lk(mu_);
            latest_      = std::move(newest);
            last_update_ = std::chrono::steady_clock::now();
        }
    }
}

std::optional<nlohmann::json> FcTelemetryCollector::latest() const {
    std::lock_guard<std::mutex> lk(mu_);
    return latest_;
}

bool FcTelemetryCollector::isFresh(std::chrono::milliseconds max_age) const {
    std::lock_guard<std::mutex> lk(mu_);
    if (!latest_) return false;
    return (std::chrono::steady_clock::now() - last_update_) <= max_age;
}

}  // namespace sdr
