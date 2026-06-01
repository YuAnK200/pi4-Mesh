#include "command_executor.hpp"

#include <unistd.h>
#include <sys/wait.h>
#include <signal.h>
#include <poll.h>
#include <fcntl.h>
#include <chrono>
#include <cstring>
#include <algorithm>

namespace sdr {

CommandExecutor::CommandExecutor(const ExecutorConfig& config) : config_(config) {}

CommandResult CommandExecutor::execute(const std::string& command, uint32_t timeout_ms) const {
    CommandResult result;

    // Resolve timeout
    if (timeout_ms == 0) timeout_ms = config_.default_timeout_ms;
    timeout_ms = std::min(timeout_ms, config_.max_timeout_ms);

    // Create pipes for stdout and stderr
    int stdout_pipe[2], stderr_pipe[2];
    if (pipe(stdout_pipe) < 0 || pipe(stderr_pipe) < 0) {
        result.exit_code = -1;
        result.stderr_data = "Failed to create pipes";
        return result;
    }

    auto start = std::chrono::steady_clock::now();

    pid_t pid = fork();
    if (pid < 0) {
        // Fork failed
        close(stdout_pipe[0]); close(stdout_pipe[1]);
        close(stderr_pipe[0]); close(stderr_pipe[1]);
        result.exit_code = -1;
        result.stderr_data = "Fork failed";
        return result;
    }

    if (pid == 0) {
        // Child process
        setpgid(0, 0);  // New process group for clean kill

        // Redirect stdout/stderr
        dup2(stdout_pipe[1], STDOUT_FILENO);
        dup2(stderr_pipe[1], STDERR_FILENO);
        close(stdout_pipe[0]); close(stderr_pipe[0]);
        close(stdout_pipe[1]); close(stderr_pipe[1]);

        execl("/bin/sh", "sh", "-c", command.c_str(), nullptr);
        _exit(127);  // execl failed
    }

    // Parent process
    close(stdout_pipe[1]);
    close(stderr_pipe[1]);

    // Set read ends to non-blocking
    fcntl(stdout_pipe[0], F_SETFL, O_NONBLOCK);
    fcntl(stderr_pipe[0], F_SETFL, O_NONBLOCK);

    struct pollfd fds[2];
    fds[0].fd = stdout_pipe[0];
    fds[0].events = POLLIN;
    fds[1].fd = stderr_pipe[0];
    fds[1].events = POLLIN;

    size_t total_bytes = 0;
    bool pipes_open = true;

    while (pipes_open) {
        // Calculate remaining timeout
        auto elapsed = std::chrono::duration_cast<std::chrono::milliseconds>(
            std::chrono::steady_clock::now() - start).count();
        int remaining = static_cast<int>(timeout_ms) - static_cast<int>(elapsed);

        if (remaining <= 0) {
            // Timeout — kill process group
            kill(-pid, SIGKILL);
            result.timed_out = true;
            break;
        }

        int ret = poll(fds, 2, remaining);
        if (ret < 0) break;  // poll error
        if (ret == 0) {
            // Timeout
            kill(-pid, SIGKILL);
            result.timed_out = true;
            break;
        }

        // Read stdout
        if (fds[0].revents & POLLIN) {
            char buf[4096];
            ssize_t n = read(stdout_pipe[0], buf, sizeof(buf));
            if (n > 0) {
                size_t to_append = static_cast<size_t>(n);
                if (total_bytes + to_append > config_.max_output_bytes) {
                    to_append = config_.max_output_bytes - total_bytes;
                    result.stdout_data.append(buf, to_append);
                    result.stdout_data.append("\n[TRUNCATED: exceeded ");
                    result.stdout_data.append(std::to_string(config_.max_output_bytes));
                    result.stdout_data.append(" bytes]");
                    result.truncated = true;
                    kill(-pid, SIGKILL);
                    break;
                }
                result.stdout_data.append(buf, to_append);
                total_bytes += to_append;
            }
        }
        if (fds[0].revents & (POLLHUP | POLLERR)) {
            fds[0].fd = -1;  // stop polling
        }

        // Read stderr
        if (fds[1].revents & POLLIN) {
            char buf[4096];
            ssize_t n = read(stderr_pipe[0], buf, sizeof(buf));
            if (n > 0) {
                size_t to_append = static_cast<size_t>(n);
                if (total_bytes + to_append > config_.max_output_bytes) {
                    to_append = config_.max_output_bytes - total_bytes;
                    result.stderr_data.append(buf, to_append);
                    result.truncated = true;
                    kill(-pid, SIGKILL);
                    break;
                }
                result.stderr_data.append(buf, to_append);
                total_bytes += to_append;
            }
        }
        if (fds[1].revents & (POLLHUP | POLLERR)) {
            fds[1].fd = -1;  // stop polling
        }

        // Both pipes closed
        if (fds[0].fd == -1 && fds[1].fd == -1) {
            pipes_open = false;
        }
    }

    // Close read ends
    close(stdout_pipe[0]);
    close(stderr_pipe[0]);

    // Wait for child
    int status = 0;
    waitpid(pid, &status, 0);
    if (WIFEXITED(status)) {
        result.exit_code = WEXITSTATUS(status);
    } else if (WIFSIGNALED(status)) {
        result.exit_code = -WTERMSIG(status);
    }

    auto end = std::chrono::steady_clock::now();
    result.duration_ms = static_cast<uint32_t>(
        std::chrono::duration_cast<std::chrono::milliseconds>(end - start).count());

    return result;
}

}  // namespace sdr
