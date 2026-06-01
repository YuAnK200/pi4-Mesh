#pragma once

#include <atomic>
#include <chrono>
#include <mutex>
#include <optional>
#include <string>
#include <thread>

#include <nlohmann/json.hpp>

namespace sdr {

struct FcTelemetryConfig {
    std::string bind_ip = "0.0.0.0";
    int  port           = 20000;
    int  stale_ms       = 5000;
};

/**
 * Receives Flight-Controller telemetry as JSON over UDP and exposes the
 * latest snapshot via latest() / isFresh().
 *
 * V1 (per docs/raw/plans/20260506_gps_udp_integration_plan.md):
 *  - Pure pass-through. The payload object's top-level keys (e.g. "gps",
 *    "battery") are stored as-is and later top-level merged into TELEMETRY
 *    by the client main loop.
 *  - No schema validation. The bridge / dashboard own the schema.
 *  - Single source — no aggregation. V2 will introduce a GpsSource
 *    interface and add MAVLink UART / UDP sources.
 */
class FcTelemetryCollector {
public:
    explicit FcTelemetryCollector(const FcTelemetryConfig& cfg);
    ~FcTelemetryCollector();

    FcTelemetryCollector(const FcTelemetryCollector&) = delete;
    FcTelemetryCollector& operator=(const FcTelemetryCollector&) = delete;

    /// Open the UDP socket and start the recv thread. Returns false on bind /
    /// socket failure (caller may downgrade to "telemetry without FC fields").
    bool start();

    /// Stop the recv thread and close the socket. Idempotent.
    void stop();

    bool isAvailable() const { return started_.load(std::memory_order_acquire); }

    /// Most recent JSON object received (top-level), or nullopt if nothing
    /// has been received yet.
    std::optional<nlohmann::json> latest() const;

    /// Returns true iff we have a snapshot AND it arrived within max_age.
    bool isFresh(std::chrono::milliseconds max_age) const;

    const FcTelemetryConfig& config() const { return cfg_; }

    /// Hard cap on accepted single-packet size (drops noisy / accidental
    /// large frames). Matches plan §3.2 / §6.
    static constexpr size_t kMaxPacketBytes = 2048;

private:
    void runRecvLoop();

    FcTelemetryConfig cfg_;
    int               sock_fd_ = -1;
    std::thread       thr_;
    std::atomic<bool> running_{false};
    std::atomic<bool> started_{false};

    mutable std::mutex                          mu_;
    std::optional<nlohmann::json>               latest_;
    std::chrono::steady_clock::time_point       last_update_{};
};

}  // namespace sdr
