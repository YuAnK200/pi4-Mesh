#include <gtest/gtest.h>
#include "kcp/kcp_server.hpp"
#include "common/types.hpp"

#include <thread>
#include <chrono>

using namespace sdr;

namespace {

TEST(KCPServerTest, Initialization) {
    KCPConfig config;
    KCPServer server(config, 19877);  // high port to avoid conflicts

    EXPECT_GE(server.getSocketFd(), 0);
    EXPECT_EQ(server.sessionCount(), 0u);
}

TEST(KCPServerTest, GetNextUpdateMsNoSessions) {
    KCPConfig config;
    KCPServer server(config, 19878);

    uint32_t ms = server.getNextUpdateMs();
    EXPECT_EQ(ms, 100u);  // fallback when no sessions
}

TEST(KCPServerTest, FindSessionReturnsNull) {
    KCPConfig config;
    KCPServer server(config, 19879);

    EXPECT_EQ(server.findSession(0xDEADBEEF), nullptr);
    EXPECT_EQ(server.findSessionByIP("10.0.0.1"), nullptr);
}

TEST(KCPServerTest, CleanupNoSessions) {
    KCPConfig config;
    KCPServer server(config, 19880);

    size_t removed = server.cleanupInactiveSessions(1000);
    EXPECT_EQ(removed, 0u);
}

}  // namespace
