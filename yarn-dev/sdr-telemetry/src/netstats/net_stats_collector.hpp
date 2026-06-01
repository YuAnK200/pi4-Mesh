#pragma once

#include <string>
#include <cstdint>

#include <chrono>
#include <nlohmann/json.hpp>

namespace sdr {

struct NetStats {
    std::string iface;        // e.g. "bat0"
    uint64_t tx_bytes = 0;
    uint64_t rx_bytes = 0;
    uint64_t tx_packets = 0;
    uint64_t rx_packets = 0;
    uint64_t tx_dropped = 0;
    uint64_t rx_dropped = 0;
    uint64_t tx_errors = 0;
    uint64_t rx_errors = 0;
};


struct NetStatsRates {
    double tx_bps = 0;
    double rx_bps = 0;
    double tx_pps = 0;
    double rx_pps = 0;
    double tx_drop_rate = 0;   // drops/sec
    double rx_drop_rate = 0;
};

struct NetStatsSample {
    NetStats      stats;
    NetStatsRates rates;
};

class NetStatsCollector {
public:
    explicit NetStatsCollector(const std::string& iface = "bat0");


    // 取代既有 collect()：一次 sysfs 讀取 → 同時回傳累計值 + 速率
    NetStatsSample sample();

    static nlohmann::json toJson(const NetStats& stats);
    static nlohmann::json toJson(const NetStatsRates& rates);

private:
    std::string iface_;
    NetStats prev_;
    std::chrono::steady_clock::time_point prev_time_{};
    bool   has_prev_ = false;
    uint64_t readStat(const std::string& stat_name);
};

}  // namespace sdr
