#pragma once

#include "types.hpp"
#include <nlohmann/json.hpp>
#include <string>
#include <optional>

namespace sdr {

class Config {
public:
    // Load server config from JSON file
    static std::optional<ServerConfig> loadServerConfig(const std::string& filepath);

    // Load client config from JSON file
    static std::optional<ClientConfig> loadClientConfig(const std::string& filepath);

    // Parse command line for server
    static ServerConfig parseServerArgs(int argc, char* argv[]);

    // Parse command line for client
    static ClientConfig parseClientArgs(int argc, char* argv[]);

private:
    // Load KCP config from JSON object
    static KCPConfig loadKCPConfig(const nlohmann::json& j);
};

}  // namespace sdr
