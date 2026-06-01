#pragma once

#include "command_executor.hpp"
#include <nlohmann/json.hpp>
#include <string>

namespace sdr {

struct RoleResult {
    bool success = false;
    std::string role;
    std::string batctl_output;
    std::string error;
    uint32_t duration_ms = 0;
};

class RoleManager {
public:
    explicit RoleManager(const std::string& batctl_path = "/usr/sbin/batctl",
                         const std::string& mesh_iface = "bat0",
                         const std::string& config_path = "");

    RoleResult applyRole(const std::string& role);

    std::string currentRole() const { return current_role_; }

    std::string loadPersistedRole();

    static std::string roleToBatctlMode(const std::string& role);

    static bool isValidRole(const std::string& role);

private:
    std::string batctl_path_;
    std::string mesh_iface_;
    std::string config_path_;
    std::string current_role_;
    CommandExecutor executor_;

    bool persistRole(const std::string& role);
};

}  // namespace sdr
