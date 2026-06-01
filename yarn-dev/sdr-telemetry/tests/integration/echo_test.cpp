#include <gtest/gtest.h>
#include "kcp/kcp_wrapper.hpp"
#include "common/types.hpp"

#include <thread>
#include <chrono>
#include <atomic>
#include <string>

using namespace sdr;

namespace {

// Echo test with local loopback
class EchoTest : public ::testing::Test {
protected:
    static constexpr int SERVER_PORT = 19876;  // Use high port to avoid conflicts
    static constexpr uint32_t CONV = 0xEC00EC0;

    void SetUp() override {
        serverRunning_ = false;
        serverReceivedMsg_.clear();
    }

    void TearDown() override {
        serverRunning_ = false;
        if (serverThread_.joinable()) {
            serverThread_.join();
        }
    }

    void startServer() {
        serverRunning_ = true;
        serverThread_ = std::thread([this]() {
            KCPConfig config;
            config.conv = CONV;

            KCPWrapper server(config, "0.0.0.0", 0, SERVER_PORT);
            if (!server.isValid()) {
                serverRunning_ = false;
                return;
            }

            while (serverRunning_) {
                server.update();

                std::string msg;
                if (server.recv(msg) > 0) {
                    serverReceivedMsg_ = msg;
                    server.send("Reply: " + msg);
                }

                std::this_thread::sleep_for(std::chrono::milliseconds(5));
            }
        });

        // Wait a bit for server to start
        std::this_thread::sleep_for(std::chrono::milliseconds(50));
    }

    std::atomic<bool> serverRunning_{false};
    std::thread serverThread_;
    std::string serverReceivedMsg_;
};

TEST_F(EchoTest, SimpleEcho) {
    startServer();
    ASSERT_TRUE(serverRunning_);

    KCPConfig config;
    config.conv = CONV;

    KCPWrapper client(config, "127.0.0.1", SERVER_PORT, 0);
    ASSERT_TRUE(client.isValid());

    // Send message
    const std::string testMsg = "Hello from integration test";
    client.send(testMsg);

    // Poll for response
    std::string reply;
    bool received = false;
    auto startTime = std::chrono::steady_clock::now();

    while (!received &&
           std::chrono::duration_cast<std::chrono::seconds>(
               std::chrono::steady_clock::now() - startTime).count() < 2) {
        client.update();

        if (client.recv(reply) > 0) {
            received = true;
        }

        std::this_thread::sleep_for(std::chrono::milliseconds(10));
    }

    serverRunning_ = false;

    EXPECT_TRUE(received);
    EXPECT_EQ(reply, "Reply: " + testMsg);
    EXPECT_EQ(serverReceivedMsg_, testMsg);
}

TEST_F(EchoTest, MultipleMessages) {
    startServer();
    ASSERT_TRUE(serverRunning_);

    KCPConfig config;
    config.conv = CONV;

    KCPWrapper client(config, "127.0.0.1", SERVER_PORT, 0);
    ASSERT_TRUE(client.isValid());

    constexpr int NUM_MESSAGES = 5;
    int repliesReceived = 0;

    for (int i = 0; i < NUM_MESSAGES; ++i) {
        std::string msg = "Message " + std::to_string(i);
        client.send(msg);

        // Wait a bit between sends
        auto deadline = std::chrono::steady_clock::now() + std::chrono::milliseconds(500);
        while (std::chrono::steady_clock::now() < deadline) {
            client.update();

            std::string reply;
            if (client.recv(reply) > 0) {
                EXPECT_EQ(reply, "Reply: " + msg);
                repliesReceived++;
            }

            std::this_thread::sleep_for(std::chrono::milliseconds(10));
        }
    }

    serverRunning_ = false;

    EXPECT_EQ(repliesReceived, NUM_MESSAGES);
}

}  // namespace
