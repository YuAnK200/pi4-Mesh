#include <gtest/gtest.h>

#include "fc/fc_telemetry_collector.hpp"

#include <arpa/inet.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <unistd.h>

#include <chrono>
#include <string>
#include <thread>

using namespace sdr;
using namespace std::chrono_literals;

namespace {

// Pick a random-ish port to avoid clashes with parallel test runs.
int pickPort() {
    return 31000 + (getpid() % 2000);
}

// Send one UDP packet to 127.0.0.1:port. Returns true on success.
bool sendUdp(int port, const std::string& data) {
    int fd = ::socket(AF_INET, SOCK_DGRAM, 0);
    if (fd < 0) return false;
    sockaddr_in addr{};
    addr.sin_family = AF_INET;
    addr.sin_port   = htons(static_cast<uint16_t>(port));
    ::inet_pton(AF_INET, "127.0.0.1", &addr.sin_addr);
    ssize_t n = ::sendto(fd, data.data(), data.size(), 0,
                         reinterpret_cast<sockaddr*>(&addr), sizeof(addr));
    ::close(fd);
    return n == static_cast<ssize_t>(data.size());
}

// Poll latest() until non-empty (or timeout).
std::optional<nlohmann::json> waitForSnapshot(FcTelemetryCollector& fc,
                                              std::chrono::milliseconds timeout) {
    auto deadline = std::chrono::steady_clock::now() + timeout;
    while (std::chrono::steady_clock::now() < deadline) {
        if (auto s = fc.latest()) return s;
        std::this_thread::sleep_for(10ms);
    }
    return std::nullopt;
}

FcTelemetryConfig makeCfg(int port, int stale_ms = 5000) {
    FcTelemetryConfig cfg;
    cfg.bind_ip  = "127.0.0.1";
    cfg.port     = port;
    cfg.stale_ms = stale_ms;
    return cfg;
}

}  // namespace

TEST(FcTelemetryCollectorTest, ReceivesValidGpsBatteryJson) {
    int port = pickPort();
    FcTelemetryCollector fc(makeCfg(port));
    ASSERT_TRUE(fc.start());
    ASSERT_TRUE(fc.isAvailable());

    const std::string pkt = R"({
        "gps": {"latitude": 24.77653, "longitude": 121.042512, "altitude": 110.2812},
        "battery": {"voltage": 16.200001, "current": -1.0}
    })";
    ASSERT_TRUE(sendUdp(port, pkt));

    auto snap = waitForSnapshot(fc, 1000ms);
    ASSERT_TRUE(snap.has_value());
    ASSERT_TRUE(snap->is_object());
    ASSERT_TRUE(snap->contains("gps"));
    ASSERT_TRUE(snap->contains("battery"));
    EXPECT_DOUBLE_EQ((*snap)["gps"]["latitude"].get<double>(),  24.77653);
    EXPECT_DOUBLE_EQ((*snap)["gps"]["longitude"].get<double>(), 121.042512);
    EXPECT_NEAR((*snap)["battery"]["voltage"].get<double>(), 16.200001, 1e-6);
    EXPECT_TRUE(fc.isFresh(1000ms));
}

TEST(FcTelemetryCollectorTest, MalformedJsonDoesNotOverwriteLastGood) {
    int port = pickPort() + 1;
    FcTelemetryCollector fc(makeCfg(port));
    ASSERT_TRUE(fc.start());

    ASSERT_TRUE(sendUdp(port, R"({"gps": {"latitude": 1.0, "longitude": 2.0}})"));
    auto good = waitForSnapshot(fc, 1000ms);
    ASSERT_TRUE(good.has_value());

    // Garbage byte salad
    ASSERT_TRUE(sendUdp(port, std::string("\x01\x02not-json\xff", 11)));
    std::this_thread::sleep_for(150ms);

    auto after = fc.latest();
    ASSERT_TRUE(after.has_value());
    EXPECT_DOUBLE_EQ((*after)["gps"]["latitude"].get<double>(), 1.0);
}

TEST(FcTelemetryCollectorTest, RejectsTopLevelArray) {
    int port = pickPort() + 2;
    FcTelemetryCollector fc(makeCfg(port));
    ASSERT_TRUE(fc.start());

    ASSERT_TRUE(sendUdp(port, R"({"gps": {"latitude": 9.9}})"));
    ASSERT_TRUE(waitForSnapshot(fc, 1000ms).has_value());

    // top-level array — must be rejected
    ASSERT_TRUE(sendUdp(port, R"([1,2,3])"));
    std::this_thread::sleep_for(150ms);

    auto snap = fc.latest();
    ASSERT_TRUE(snap.has_value());
    EXPECT_TRUE(snap->is_object());
    EXPECT_EQ((*snap)["gps"]["latitude"].get<double>(), 9.9);
}

TEST(FcTelemetryCollectorTest, IsFreshExpires) {
    int port = pickPort() + 3;
    FcTelemetryCollector fc(makeCfg(port, /*stale_ms=*/100));
    ASSERT_TRUE(fc.start());

    ASSERT_TRUE(sendUdp(port, R"({"gps":{"latitude":0.0}})"));
    ASSERT_TRUE(waitForSnapshot(fc, 1000ms).has_value());
    EXPECT_TRUE(fc.isFresh(100ms));

    std::this_thread::sleep_for(250ms);
    EXPECT_FALSE(fc.isFresh(100ms));
}

TEST(FcTelemetryCollectorTest, StopJoinsQuickly) {
    int port = pickPort() + 4;
    auto fc = std::make_unique<FcTelemetryCollector>(makeCfg(port));
    ASSERT_TRUE(fc->start());

    auto t0 = std::chrono::steady_clock::now();
    fc.reset();  // dtor -> stop() -> join
    auto elapsed = std::chrono::steady_clock::now() - t0;

    EXPECT_LT(std::chrono::duration_cast<std::chrono::milliseconds>(elapsed).count(),
              500);
}

TEST(FcTelemetryCollectorTest, StartFailsOnPortInUse) {
    int port = pickPort() + 5;
    FcTelemetryCollector fc1(makeCfg(port));
    ASSERT_TRUE(fc1.start());

    // Second collector on same port without SO_REUSEPORT must fail bind
    // (we only set SO_REUSEADDR; that is not enough on Linux to allow
    // duplicate UDP binds for the same address+port).
    FcTelemetryCollector fc2(makeCfg(port));
    EXPECT_FALSE(fc2.start());
    EXPECT_FALSE(fc2.isAvailable());
}
