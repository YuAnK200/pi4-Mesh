#include <gtest/gtest.h>
#include "common/net_utils.hpp"

using namespace sdr;

namespace {

TEST(NetUtilsTest, CRC32Deterministic) {
    const char* data = "hello world";
    uint32_t c1 = crc32(data, 11);
    uint32_t c2 = crc32(data, 11);
    EXPECT_EQ(c1, c2);
    EXPECT_NE(c1, 0u);
}

TEST(NetUtilsTest, CRC32KnownValue) {
    // CRC32 of "hello" should be 0x3610A686
    const char* data = "hello";
    uint32_t c = crc32(data, 5);
    EXPECT_EQ(c, 0x3610A686u);
}

TEST(NetUtilsTest, CRC32DifferentInputs) {
    uint32_t c1 = crc32("abc", 3);
    uint32_t c2 = crc32("abd", 3);
    EXPECT_NE(c1, c2);
}

TEST(NetUtilsTest, GetLoopbackMAC) {
    // Loopback interface always exists
    std::string mac = getInterfaceMAC("lo");
    EXPECT_EQ(mac, "00:00:00:00:00:00");
}

TEST(NetUtilsTest, DeriveConvConsistent) {
    // deriveConv on same interface should always return same value
    uint32_t c1 = deriveConv("lo");
    uint32_t c2 = deriveConv("lo");
    EXPECT_EQ(c1, c2);
}

TEST(NetUtilsTest, DeriveConvNonexistentInterface) {
    // Should fall back to hashing interface name
    uint32_t c = deriveConv("nonexistent_iface_xyz");
    EXPECT_NE(c, 0u);
}

TEST(NetUtilsTest, GetHostname) {
    std::string hostname = getHostname();
    EXPECT_FALSE(hostname.empty());
    EXPECT_NE(hostname, "unknown");
}

TEST(NetUtilsTest, GetLoopbackIP) {
    std::string ip = getInterfaceIP("lo");
    EXPECT_EQ(ip, "127.0.0.1");
}

}  // namespace
