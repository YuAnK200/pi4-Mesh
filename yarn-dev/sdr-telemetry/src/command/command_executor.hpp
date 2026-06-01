#pragma once

#include <string>
#include <cstdint>

namespace sdr {

struct CommandResult {
    int exit_code = -1;
    std::string stdout_data;
    std::string stderr_data;
    bool timed_out = false;
    bool truncated = false;       // true if output exceeded max_output_bytes
    uint32_t duration_ms = 0;
};

struct ExecutorConfig {
    uint32_t default_timeout_ms = 30000;
    uint32_t max_timeout_ms = 60000;
    size_t max_output_bytes = 65536;  // 64KB stdout/stderr cap
};

class CommandExecutor {
public:
    explicit CommandExecutor(const ExecutorConfig& config = ExecutorConfig{});

    // Execute command with timeout and output limits
    // Returns result with captured output
    // timeout_ms=0 → use default_timeout_ms; clamped to max_timeout_ms
    CommandResult execute(const std::string& command, uint32_t timeout_ms = 0) const;

    const ExecutorConfig& getConfig() const { return config_; }

private:
    ExecutorConfig config_;
};

}  // namespace sdr
