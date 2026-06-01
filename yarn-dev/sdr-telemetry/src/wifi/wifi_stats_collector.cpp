#include "wifi_stats_collector.hpp"

#include <array>
#include <cstdio>
#include <memory>
#include <regex>
#include <spdlog/spdlog.h>

namespace sdr {

namespace {

std::optional<std::string> executeCommand(const std::string& cmd) {
    std::array<char, 4096> buffer;
    std::string result;

    std::unique_ptr<FILE, decltype(&pclose)> pipe(popen(cmd.c_str(), "r"), pclose);
    if (!pipe) return std::nullopt;

    while (fgets(buffer.data(), buffer.size(), pipe.get()) != nullptr) {
        result += buffer.data();
    }
    return result;
}

}  // anonymous namespace

WifiStatsCollector::WifiStatsCollector(const WifiStatsConfig& config) : config_(config) {}

bool WifiStatsCollector::isAvailable() const {
    std::string cmd = config_.iw_path + " --version 2>/dev/null";
    auto result = executeCommand(cmd);
    return result.has_value() && !result->empty();
}

std::vector<WifiStationInfo> WifiStatsCollector::collect(const std::vector<Neighbor>& neighbors) {
    std::vector<WifiStationInfo> results;

    for (const auto& n : neighbors) {
        auto info = getStationInfo(n.neigh_address);
        if (info) {
            results.push_back(std::move(*info));
        }
    }

    spdlog::debug("[WifiStats] Collected RSSI for {}/{} neighbors",
                  results.size(), neighbors.size());
    return results;
}

std::optional<WifiStationInfo> WifiStatsCollector::getStationInfo(const std::string& mac) {
    std::string cmd = config_.iw_path + " dev " + config_.wifi_iface
                    + " station get " + mac + " 2>/dev/null";
    auto output = executeCommand(cmd);
    if (!output || output->empty()) {
        spdlog::debug("[WifiStats] No station info for {}", mac);
        return std::nullopt;
    }

    return parseIwOutput(mac, *output);
}

WifiStationInfo WifiStatsCollector::parseIwOutput(const std::string& mac, const std::string& output) {
    WifiStationInfo info;
    info.mac_address = mac;

    // Parse "signal:         -73 dBm"
    static const std::regex signal_re(R"(signal:\s+(-?\d+)\s+dBm)");
    std::smatch match;
    if (std::regex_search(output, match, signal_re)) {
        info.signal_dbm = std::stoi(match[1].str());
    }

    // Parse "tx bitrate:     78.0 MBit/s"
    static const std::regex tx_bitrate_re(R"(tx bitrate:\s+(.+))");
    if (std::regex_search(output, match, tx_bitrate_re)) {
        info.tx_bitrate = match[1].str();
        // Trim trailing whitespace
        auto end = info.tx_bitrate.find_last_not_of(" \t\r\n");
        if (end != std::string::npos) {
            info.tx_bitrate.erase(end + 1);
        }
    }

    // Parse "rx packets:     163672"
    static const std::regex rx_pkt_re(R"(rx packets:\s+(\d+))");
    if (std::regex_search(output, match, rx_pkt_re)) {
        info.rx_packets = std::stoull(match[1].str());
    }

    // Parse "tx failed:      0"
    static const std::regex tx_failed_re(R"(tx failed:\s+(\d+))");
    if (std::regex_search(output, match, tx_failed_re)) {
        info.tx_failed = std::stoull(match[1].str());
    }

    return info;
}

nlohmann::json WifiStatsCollector::toJson(const std::vector<WifiStationInfo>& stats) {
    auto j = nlohmann::json::array();
    for (const auto& s : stats) {
        j.push_back({
            {"mac",        s.mac_address},
            {"signal_dbm", s.signal_dbm},
            {"tx_bitrate", s.tx_bitrate},
            {"rx_packets", s.rx_packets},
            {"tx_failed",  s.tx_failed},
        });
    }
    return j;
}

}  // namespace sdr
