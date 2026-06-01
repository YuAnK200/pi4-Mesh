#include "role_manager.hpp"
#include <spdlog/spdlog.h>
#include <fstream>

namespace sdr {

RoleManager::RoleManager(const std::string& batctl_path,
                         const std::string& mesh_iface,
                         const std::string& config_path)
    : batctl_path_(batctl_path)
    , mesh_iface_(mesh_iface)
    , config_path_(config_path)
{}

bool RoleManager::isValidRole(const std::string& role) {
    return role == "leader" || role == "follower";
}

std::string RoleManager::roleToBatctlMode(const std::string& role) {
    if (role == "leader") return "server";
    if (role == "follower") return "client";
    return "";
}

RoleResult RoleManager::applyRole(const std::string& role) {
    RoleResult result;
    result.role = role;

    if (!isValidRole(role)) {
        result.error = "invalid role: " + role;
        return result;
    }

    std::string mode = roleToBatctlMode(role);
    std::string cmd = batctl_path_ + " meshif " + mesh_iface_ + " gw_mode " + mode;
    spdlog::info("[RoleManager] Executing: {}", cmd);

    auto exec_result = executor_.execute(cmd, 10000);
    result.duration_ms = exec_result.duration_ms;
    result.batctl_output = exec_result.stdout_data;

    if (exec_result.exit_code != 0) {
        result.error = "batctl failed (exit=" + std::to_string(exec_result.exit_code)
                     + "): " + exec_result.stderr_data;
        spdlog::error("[RoleManager] {}", result.error);
        return result;
    }

    if (!config_path_.empty()) {
        if (!persistRole(role)) {
            result.error = "batctl OK but config persistence failed";
            spdlog::warn("[RoleManager] {}", result.error);
        }
    }

    current_role_ = role;
    result.success = true;
    spdlog::info("[RoleManager] Role set to '{}' (gw_mode {})", role, mode);
    return result;
}

std::string RoleManager::loadPersistedRole() {
    if (config_path_.empty()) return "";

    std::ifstream file(config_path_);
    if (!file.is_open()) return "";

    auto j = nlohmann::json::parse(file, nullptr, false);
    if (j.is_discarded()) return "";

    if (j.contains("client") && j["client"].contains("role")) {
        current_role_ = j["client"]["role"].get<std::string>();
        return current_role_;
    }
    return "";
}

bool RoleManager::persistRole(const std::string& role) {
    nlohmann::json j;
    {
        std::ifstream file(config_path_);
        if (file.is_open()) {
            j = nlohmann::json::parse(file, nullptr, false);
            if (j.is_discarded()) j = nlohmann::json::object();
        }
    }

    if (!j.contains("client")) {
        j["client"] = nlohmann::json::object();
    }
    j["client"]["role"] = role;

    std::ofstream out(config_path_);
    if (!out.is_open()) {
        spdlog::error("[RoleManager] Cannot write config: {}", config_path_);
        return false;
    }
    out << j.dump(2) << std::endl;
    return true;
}

}  // namespace sdr
