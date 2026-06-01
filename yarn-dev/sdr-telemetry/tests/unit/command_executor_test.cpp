#include <gtest/gtest.h>
#include "command/command_executor.hpp"

using namespace sdr;

namespace {

TEST(CommandExecutorTest, EchoHello) {
    CommandExecutor executor;
    auto result = executor.execute("echo hello");

    EXPECT_EQ(result.exit_code, 0);
    EXPECT_EQ(result.stdout_data, "hello\n");
    EXPECT_TRUE(result.stderr_data.empty());
    EXPECT_FALSE(result.timed_out);
    EXPECT_FALSE(result.truncated);
    EXPECT_GE(result.duration_ms, 0u);
}

TEST(CommandExecutorTest, StderrCapture) {
    CommandExecutor executor;
    auto result = executor.execute("echo error >&2");

    EXPECT_EQ(result.exit_code, 0);
    EXPECT_EQ(result.stderr_data, "error\n");
}

TEST(CommandExecutorTest, NonZeroExitCode) {
    CommandExecutor executor;
    auto result = executor.execute("exit 42");

    EXPECT_EQ(result.exit_code, 42);
}

TEST(CommandExecutorTest, Timeout) {
    ExecutorConfig config;
    config.default_timeout_ms = 200;
    config.max_timeout_ms = 500;
    CommandExecutor executor(config);

    auto result = executor.execute("sleep 100", 200);

    EXPECT_TRUE(result.timed_out);
    EXPECT_LE(result.duration_ms, 1000u);  // should complete within ~200ms + margin
}

TEST(CommandExecutorTest, OutputTruncation) {
    ExecutorConfig config;
    config.max_output_bytes = 100;
    CommandExecutor executor(config);

    // Generate more than 100 bytes of output
    auto result = executor.execute("yes hello | head -100");

    EXPECT_TRUE(result.truncated);
    // Output should contain truncation marker
    EXPECT_NE(result.stdout_data.find("[TRUNCATED"), std::string::npos);
}

TEST(CommandExecutorTest, TimeoutClamping) {
    ExecutorConfig config;
    config.max_timeout_ms = 100;
    CommandExecutor executor(config);

    // Request 999999ms timeout, should be clamped to 100ms
    auto result = executor.execute("sleep 100", 999999);

    EXPECT_TRUE(result.timed_out);
}

TEST(CommandExecutorTest, InvalidCommand) {
    CommandExecutor executor;
    auto result = executor.execute("nonexistent_command_xyz_12345");

    EXPECT_NE(result.exit_code, 0);
}

}  // namespace
