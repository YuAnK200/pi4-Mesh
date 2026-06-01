#pragma once

#include <string>
#include <vector>
#include <cstdint>
#include <optional>
#include <nlohmann/json.hpp>
#include "../batman/batman_collector.hpp"

namespace sdr {

struct WifiStationInfo {
    std::string mac_address;
    int32_t signal_dbm = 0;        // RSSI in dBm (e.g., -73)
    std::string tx_bitrate;         // e.g., "78.0 MBit/s"
    uint64_t rx_packets = 0;
    uint64_t tx_failed = 0;
};

struct WifiStatsConfig {
    std::string iw_path = "/sbin/iw";
    std::string wifi_iface = "wlan0";
    uint32_t timeout_ms = 3000;
};

class WifiStatsCollector {
public:
    explicit WifiStatsCollector(const WifiStatsConfig& config = WifiStatsConfig{});
    ~WifiStatsCollector() = default;

    WifiStatsCollector(const WifiStatsCollector&) = delete;
    WifiStatsCollector& operator=(const WifiStatsCollector&) = delete;
    WifiStatsCollector(WifiStatsCollector&&) = default;
    WifiStatsCollector& operator=(WifiStatsCollector&&) = default;

    /**
     * Collect RSSI for each batman neighbor.
     * Uses `iw dev <iface> station get <MAC>` per neighbor.
     */
    std::vector<WifiStationInfo> collect(const std::vector<Neighbor>& neighbors);

    static nlohmann::json toJson(const std::vector<WifiStationInfo>& stats);

    bool isAvailable() const;

    const WifiStatsConfig& getConfig() const { return config_; }

private:
    WifiStatsConfig config_;

    std::optional<WifiStationInfo> getStationInfo(const std::string& mac);
    static WifiStationInfo parseIwOutput(const std::string& mac, const std::string& output);
};

}  // namespace sdr
