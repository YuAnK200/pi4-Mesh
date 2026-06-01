#include <gtest/gtest.h>
#include "kcp/kcp_wrapper.hpp"
#include "common/types.hpp"

#include <thread>
#include <chrono>

using namespace sdr;

namespace {

// Test KCPConfig defaults
TEST(KCPConfigTest, DefaultValues) {
    KCPConfig config;

    EXPECT_EQ(config.conv, 0x11223344u);
    EXPECT_EQ(config.mtu, 1200);
    EXPECT_EQ(config.nodelay, 1);
    EXPECT_EQ(config.interval_ms, 10);
    EXPECT_EQ(config.resend, 2);
    EXPECT_EQ(config.nc, 1);
    EXPECT_EQ(config.sndwnd, 128);
    EXPECT_EQ(config.rcvwnd, 128);
}

// Test KCPWrapper initialization with valid config
TEST(KCPWrapperTest, ValidInitialization) {
    KCPConfig config;
    config.conv = 0xDEADBEEF;

    // Bind to a random port
    KCPWrapper wrapper(config, "127.0.0.1", 12345, 0);

    EXPECT_TRUE(wrapper.isValid());
    EXPECT_EQ(wrapper.getLastError(), ErrorCode::OK);
    EXPECT_GT(wrapper.getLocalPort(), 0);
}

// Test legacy constructor
TEST(KCPWrapperTest, LegacyConstructor) {
    KCPWrapper wrapper(0xCAFEBABE, "127.0.0.1", 12345, 0);

    EXPECT_TRUE(wrapper.isValid());
    EXPECT_EQ(wrapper.getLastError(), ErrorCode::OK);
}

// Test move semantics
TEST(KCPWrapperTest, MoveConstructor) {
    KCPWrapper original(0x12345678, "127.0.0.1", 12345, 0);
    int originalPort = original.getLocalPort();

    KCPWrapper moved(std::move(original));

    EXPECT_TRUE(moved.isValid());
    EXPECT_EQ(moved.getLocalPort(), originalPort);
    EXPECT_FALSE(original.isValid());  // NOLINT: moved-from object
}

// Test move assignment
TEST(KCPWrapperTest, MoveAssignment) {
    KCPWrapper wrapper1(0x11111111, "127.0.0.1", 12345, 0);
    KCPWrapper wrapper2(0x22222222, "127.0.0.1", 12346, 0);

    int port1 = wrapper1.getLocalPort();

    wrapper2 = std::move(wrapper1);

    EXPECT_TRUE(wrapper2.isValid());
    EXPECT_EQ(wrapper2.getLocalPort(), port1);
    EXPECT_FALSE(wrapper1.isValid());  // NOLINT: moved-from object
}

// Test currentTimeMs utility function
TEST(UtilityTest, CurrentTimeMs) {
    uint32_t time1 = currentTimeMs();
    std::this_thread::sleep_for(std::chrono::milliseconds(10));
    uint32_t time2 = currentTimeMs();

    EXPECT_GE(time2 - time1, 9u);  // Allow 1ms tolerance
    EXPECT_LE(time2 - time1, 50u); // Shouldn't take too long
}

// Test stats tracking (initial state)
TEST(KCPWrapperTest, InitialStats) {
    KCPWrapper wrapper(0xABCDABCD, "127.0.0.1", 12345, 0);

    auto stats = wrapper.getStats();
    EXPECT_EQ(stats.bytesSent, 0u);
    EXPECT_EQ(stats.bytesReceived, 0u);
    EXPECT_EQ(stats.packetsSent, 0u);
    EXPECT_EQ(stats.packetsReceived, 0u);
}

}  // namespace
