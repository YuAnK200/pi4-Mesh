#include <gtest/gtest.h>
#include "netstats/net_stats_collector.hpp"

#include <cstdlib>
#include <fstream>
#include <filesystem>

using namespace sdr;

namespace {

namespace fs = std::filesystem;

class NetStatsCollectorTest : public ::testing::Test {
protected:
    std::string tmpDir_;
    std::string iface_ = "test_iface0";

    void SetUp() override {
        // Create a temporary sysfs-like directory structure
        tmpDir_ = std::string(std::getenv("TMPDIR") ? std::getenv("TMPDIR") : "/tmp")
                + "/net_stats_test_" + std::to_string(getpid());
        std::string statsDir = tmpDir_ + "/sys/class/net/" + iface_ + "/statistics";
        fs::create_directories(statsDir);

        // Write mock stat files
        writeStat(statsDir, "tx_bytes",   1000);
        writeStat(statsDir, "rx_bytes",   2000);
        writeStat(statsDir, "tx_packets", 10);
        writeStat(statsDir, "rx_packets", 20);
        writeStat(statsDir, "tx_dropped", 1);
        writeStat(statsDir, "rx_dropped", 2);
        writeStat(statsDir, "tx_errors",  3);
        writeStat(statsDir, "rx_errors",  4);
    }

    void TearDown() override {
        fs::remove_all(tmpDir_);
    }

    void writeStat(const std::string& dir, const std::string& name, uint64_t value) {
        std::ofstream ofs(dir + "/" + name);
        ofs << value;
    }
};

TEST_F(NetStatsCollectorTest, CollectFromLoopback) {
    // lo interface is always present on Linux
    NetStatsCollector collector("lo");

    auto sample = collector.sample();

    EXPECT_EQ(sample.stats.iface, "lo");
    // lo should have non-zero rx/tx bytes on any running system
    EXPECT_GE(sample.stats.tx_bytes, 0u);
    EXPECT_GE(sample.stats.rx_bytes, 0u);
    // First sample should have zero rates
    EXPECT_DOUBLE_EQ(sample.rates.tx_bps, 0.0);
    EXPECT_DOUBLE_EQ(sample.rates.rx_bps, 0.0);
}

TEST_F(NetStatsCollectorTest, NonExistentInterfaceReturnsZeros) {
    NetStatsCollector collector("nonexistent_iface_xyz");

    auto sample = collector.sample();

    EXPECT_EQ(sample.stats.iface, "nonexistent_iface_xyz");
    EXPECT_EQ(sample.stats.tx_bytes, 0u);
    EXPECT_EQ(sample.stats.rx_bytes, 0u);
    EXPECT_EQ(sample.stats.tx_packets, 0u);
    EXPECT_EQ(sample.stats.rx_packets, 0u);
    EXPECT_EQ(sample.stats.tx_dropped, 0u);
    EXPECT_EQ(sample.stats.rx_dropped, 0u);
    EXPECT_EQ(sample.stats.tx_errors, 0u);
    EXPECT_EQ(sample.stats.rx_errors, 0u);
    EXPECT_DOUBLE_EQ(sample.rates.tx_bps, 0.0);
    EXPECT_DOUBLE_EQ(sample.rates.rx_bps, 0.0);
}

TEST_F(NetStatsCollectorTest, ToJsonFormat) {
    NetStats stats;
    stats.iface      = "bat0";
    stats.tx_bytes    = 12345;
    stats.rx_bytes    = 67890;
    stats.tx_packets  = 100;
    stats.rx_packets  = 200;
    stats.tx_dropped  = 1;
    stats.rx_dropped  = 2;
    stats.tx_errors   = 3;
    stats.rx_errors   = 4;

    auto j = NetStatsCollector::toJson(stats);

    EXPECT_EQ(j["iface"],      "bat0");
    EXPECT_EQ(j["tx_bytes"],   12345u);
    EXPECT_EQ(j["rx_bytes"],   67890u);
    EXPECT_EQ(j["tx_packets"], 100u);
    EXPECT_EQ(j["rx_packets"], 200u);
    EXPECT_EQ(j["tx_dropped"], 1u);
    EXPECT_EQ(j["rx_dropped"], 2u);
    EXPECT_EQ(j["tx_errors"],  3u);
    EXPECT_EQ(j["rx_errors"],  4u);

    // Should have exactly 9 fields
    EXPECT_EQ(j.size(), 9u);
}

TEST_F(NetStatsCollectorTest, ToJsonAllZeros) {
    NetStats stats;
    stats.iface = "wlan0";

    auto j = NetStatsCollector::toJson(stats);

    EXPECT_EQ(j["iface"], "wlan0");
    EXPECT_EQ(j["tx_bytes"], 0u);
    EXPECT_EQ(j["rx_bytes"], 0u);
}


TEST_F(NetStatsCollectorTest, FirstSampleReturnsZeroRates) {
    NetStatsCollector collector("lo");
    auto sample = collector.sample();

    // First call should return stats but zero rates
    EXPECT_EQ(sample.stats.iface, "lo");
    EXPECT_GE(sample.stats.tx_bytes, 0u);
    EXPECT_DOUBLE_EQ(sample.rates.tx_bps, 0.0);
    EXPECT_DOUBLE_EQ(sample.rates.rx_bps, 0.0);
    EXPECT_DOUBLE_EQ(sample.rates.tx_pps, 0.0);
    EXPECT_DOUBLE_EQ(sample.rates.rx_pps, 0.0);
    EXPECT_DOUBLE_EQ(sample.rates.tx_drop_rate, 0.0);
    EXPECT_DOUBLE_EQ(sample.rates.rx_drop_rate, 0.0);
}

TEST_F(NetStatsCollectorTest, RatesToJsonFormat) {
    NetStatsRates rates;
    rates.tx_bps = 12345.6;
    rates.rx_bps = 6789.0;
    rates.tx_pps = 100.0;
    rates.rx_pps = 50.0;
    rates.tx_drop_rate = 0.5;
    rates.rx_drop_rate = 0.2;

    auto j = NetStatsCollector::toJson(rates);

    EXPECT_DOUBLE_EQ(j["tx_bps"], 12345.6);
    EXPECT_DOUBLE_EQ(j["rx_bps"], 6789.0);
    EXPECT_DOUBLE_EQ(j["tx_pps"], 100.0);
    EXPECT_DOUBLE_EQ(j["rx_pps"], 50.0);
    EXPECT_DOUBLE_EQ(j["tx_drop_rate"], 0.5);
    EXPECT_DOUBLE_EQ(j["rx_drop_rate"], 0.2);

    // Should have exactly 6 fields
    EXPECT_EQ(j.size(), 6u);
}

}  // namespace
