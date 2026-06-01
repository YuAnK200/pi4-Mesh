#include "net_stats_collector.hpp"

#include <fstream>
#include <iostream>

namespace sdr {

NetStatsCollector::NetStatsCollector(const std::string& iface) : iface_(iface) {}

uint64_t NetStatsCollector::readStat(const std::string& stat_name) {
    std::string path = "/sys/class/net/" + iface_ + "/statistics/" + stat_name;
    std::ifstream ifs(path);
    if (!ifs.is_open()) {
        return 0;
    }
    uint64_t value = 0;
    ifs >> value;
    return value;
}


NetStatsSample NetStatsCollector::sample() {
    NetStats current;
    current.iface      = iface_;
    current.tx_bytes   = readStat("tx_bytes");
    current.rx_bytes   = readStat("rx_bytes");
    current.tx_packets = readStat("tx_packets");
    current.rx_packets = readStat("rx_packets");
    current.tx_dropped = readStat("tx_dropped");
    current.rx_dropped = readStat("rx_dropped");
    current.tx_errors  = readStat("tx_errors");
    current.rx_errors  = readStat("rx_errors");

    auto now = std::chrono::steady_clock::now();

    if (!has_prev_) {
        prev_ = current;
        prev_time_ = now;
        has_prev_ = true;
        return {current, NetStatsRates{}};
    }

    double dt_s = std::chrono::duration<double>(now - prev_time_).count();
    if (dt_s <= 0) {
        return {current, NetStatsRates{}};
    }

    // Counter reset / overflow detection — per-counter independent.
    // If a specific counter rolled over/reset, skip only that rate for this sample.
    auto safe_rate = [&](uint64_t curr, uint64_t prev) -> double {
        return (curr >= prev) ? static_cast<double>(curr - prev) / dt_s : 0.0;
    };

    NetStatsRates rates;
    rates.tx_bps      = safe_rate(current.tx_bytes,   prev_.tx_bytes)   * 8.0;
    rates.rx_bps      = safe_rate(current.rx_bytes,   prev_.rx_bytes)   * 8.0;
    rates.tx_pps      = safe_rate(current.tx_packets, prev_.tx_packets);
    rates.rx_pps      = safe_rate(current.rx_packets, prev_.rx_packets);
    rates.tx_drop_rate= safe_rate(current.tx_dropped, prev_.tx_dropped);
    rates.rx_drop_rate= safe_rate(current.rx_dropped, prev_.rx_dropped);

    prev_ = current;
    prev_time_ = now;
    return {current, rates};
}

nlohmann::json NetStatsCollector::toJson(const NetStats& stats) {
    return {
        {"iface",      stats.iface},
        {"tx_bytes",   stats.tx_bytes},
        {"rx_bytes",   stats.rx_bytes},
        {"tx_packets", stats.tx_packets},
        {"rx_packets", stats.rx_packets},
        {"tx_dropped", stats.tx_dropped},
        {"rx_dropped", stats.rx_dropped},
        {"tx_errors",  stats.tx_errors},
        {"rx_errors",  stats.rx_errors},
    };
}


nlohmann::json NetStatsCollector::toJson(const NetStatsRates& rates) {
    return {
        {"tx_bps",       rates.tx_bps},
        {"rx_bps",       rates.rx_bps},
        {"tx_pps",       rates.tx_pps},
        {"rx_pps",       rates.rx_pps},
        {"tx_drop_rate", rates.tx_drop_rate},
        {"rx_drop_rate", rates.rx_drop_rate},
    };
}

}  // namespace sdr
