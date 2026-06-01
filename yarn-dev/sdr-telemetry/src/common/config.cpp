#include "config.hpp"
#include <fstream>
#include <iostream>
#include <spdlog/spdlog.h>
#include <getopt.h>

namespace sdr {

KCPConfig Config::loadKCPConfig(const nlohmann::json& j) {
    KCPConfig config;
    if (j.contains("conv"))         config.conv        = j["conv"].get<uint32_t>();
    if (j.contains("mtu"))          config.mtu         = j["mtu"].get<int>();
    if (j.contains("nodelay"))      config.nodelay     = j["nodelay"].get<int>();
    if (j.contains("interval_ms"))  config.interval_ms = j["interval_ms"].get<int>();
    if (j.contains("resend"))       config.resend      = j["resend"].get<int>();
    if (j.contains("nc"))           config.nc          = j["nc"].get<int>();
    if (j.contains("sndwnd"))       config.sndwnd      = j["sndwnd"].get<int>();
    if (j.contains("rcvwnd"))       config.rcvwnd      = j["rcvwnd"].get<int>();
    return config;
}

std::optional<ServerConfig> Config::loadServerConfig(const std::string& filepath) {
    std::ifstream file(filepath);
    if (!file.is_open()) {
        spdlog::error("Failed to read config file: {}", filepath);
        return std::nullopt;
    }

    auto j = nlohmann::json::parse(file, nullptr, false);
    if (j.is_discarded()) {
        spdlog::error("Failed to parse config file: {}", filepath);
        return std::nullopt;
    }

    ServerConfig config;
    if (j.contains("kcp"))    config.kcp = loadKCPConfig(j["kcp"]);
    if (j.contains("server")) {
        auto& s = j["server"];
        if (s.contains("bind_ip"))   config.bind_ip   = s["bind_ip"].get<std::string>();
        if (s.contains("bind_port")) config.bind_port  = s["bind_port"].get<int>();
    }
    if (j.contains("zmq")) {
        auto& z = j["zmq"];
        if (z.contains("pull_endpoint")) config.zmq.pull_endpoint = z["pull_endpoint"].get<std::string>();
        if (z.contains("pub_endpoint"))  config.zmq.pub_endpoint  = z["pub_endpoint"].get<std::string>();
    }
    return config;
}

std::optional<ClientConfig> Config::loadClientConfig(const std::string& filepath) {
    std::ifstream file(filepath);
    if (!file.is_open()) {
        spdlog::error("Failed to read config file: {}", filepath);
        return std::nullopt;
    }

    auto j = nlohmann::json::parse(file, nullptr, false);
    if (j.is_discarded()) {
        spdlog::error("Failed to parse config file: {}", filepath);
        return std::nullopt;
    }

    ClientConfig config;
    if (j.contains("kcp"))    config.kcp = loadKCPConfig(j["kcp"]);
    if (j.contains("client")) {
        auto& c = j["client"];
        if (c.contains("server_ip"))        config.server_ip        = c["server_ip"].get<std::string>();
        if (c.contains("server_port"))      config.server_port      = c["server_port"].get<int>();
        if (c.contains("send_interval_ms")) config.send_interval_ms = c["send_interval_ms"].get<int>();
        if (c.contains("mesh_interface"))   config.mesh_interface   = c["mesh_interface"].get<std::string>();
        if (c.contains("drone_id"))         config.drone_id         = c["drone_id"].get<std::string>();
        if (c.contains("batctl_path"))      config.batctl_path      = c["batctl_path"].get<std::string>();
        if (c.contains("collect_trans_global")) config.collect_trans_global = c["collect_trans_global"].get<bool>();
        if (c.contains("collect_trans_local"))  config.collect_trans_local  = c["collect_trans_local"].get<bool>();
        if (c.contains("role")) config.role = c["role"].get<std::string>();
    }

    if (j.contains("fc_telemetry")) {
        auto& f = j["fc_telemetry"];
        if (f.contains("bind_ip")) config.fc_bind_ip  = f["bind_ip"].get<std::string>();
        if (f.contains("port"))    config.fc_udp_port = f["port"].get<int>();
        if (f.contains("stale_ms"))config.fc_stale_ms = f["stale_ms"].get<int>();
    }
    return config;
}

ServerConfig Config::parseServerArgs(int argc, char* argv[]) {
    ServerConfig config;

    static struct option long_options[] = {
        {"config", required_argument, 0, 'c'},
        {"port", required_argument, 0, 'p'},
        {"bind-ip", required_argument, 0, 'b'},
        {"help", no_argument, 0, 'h'},
        {0, 0, 0, 0}
    };

    std::string configFile;
    int opt;
    int option_index = 0;

    // Reset getopt
    optind = 1;

    while ((opt = getopt_long(argc, argv, "c:p:b:h", long_options, &option_index)) != -1) {
        switch (opt) {
            case 'c':
                configFile = optarg;
                break;
            case 'p':
                config.bind_port = std::stoi(optarg);
                break;
            case 'b':
                config.bind_ip = optarg;
                break;
            case 'h':
                std::cout << "Usage: sdr_server [OPTIONS]\n"
                          << "  -c, --config FILE    Load config from JSON file\n"
                          << "  -p, --port PORT      Bind port (default: 12345)\n"
                          << "  -b, --bind-ip IP     Bind IP (default: 0.0.0.0)\n"
                          << "  -h, --help           Show this help\n";
                exit(0);
        }
    }

    // Load from config file if specified
    if (!configFile.empty()) {
        auto fileConfig = loadServerConfig(configFile);
        if (fileConfig) {
            config = *fileConfig;
        }
    }

    // Command line args override config file
    optind = 1;
    while ((opt = getopt_long(argc, argv, "c:p:b:h", long_options, &option_index)) != -1) {
        switch (opt) {
            case 'p':
                config.bind_port = std::stoi(optarg);
                break;
            case 'b':
                config.bind_ip = optarg;
                break;
        }
    }

    return config;
}

ClientConfig Config::parseClientArgs(int argc, char* argv[]) {
    ClientConfig config;

    static struct option long_options[] = {
        {"config", required_argument, 0, 'c'},
        {"server-ip", required_argument, 0, 's'},
        {"server-port", required_argument, 0, 'p'},
        {"interval", required_argument, 0, 'i'},
        {"help", no_argument, 0, 'h'},
        {0, 0, 0, 0}
    };

    std::string configFile;
    int opt;
    int option_index = 0;

    // Reset getopt
    optind = 1;

    while ((opt = getopt_long(argc, argv, "c:s:p:i:h", long_options, &option_index)) != -1) {
        switch (opt) {
            case 'c':
                configFile = optarg;
                break;
            case 's':
                config.server_ip = optarg;
                break;
            case 'p':
                config.server_port = std::stoi(optarg);
                break;
            case 'i':
                config.send_interval_ms = std::stoi(optarg);
                break;
            case 'h':
                std::cout << "Usage: sdr_client [OPTIONS]\n"
                          << "  -c, --config FILE       Load config from JSON file\n"
                          << "  -s, --server-ip IP      Server IP (default: 127.0.0.1)\n"
                          << "  -p, --server-port PORT  Server port (default: 12345)\n"
                          << "  -i, --interval MS       Send interval in ms (default: 1000)\n"
                          << "  -h, --help              Show this help\n";
                exit(0);
        }
    }

    // Load from config file if specified
    if (!configFile.empty()) {
        auto fileConfig = loadClientConfig(configFile);
        if (fileConfig) {
            config = *fileConfig;
        }
        config.config_path = configFile;
    }

    // Command line args override config file
    optind = 1;
    while ((opt = getopt_long(argc, argv, "c:s:p:i:h", long_options, &option_index)) != -1) {
        switch (opt) {
            case 's':
                config.server_ip = optarg;
                break;
            case 'p':
                config.server_port = std::stoi(optarg);
                break;
            case 'i':
                config.send_interval_ms = std::stoi(optarg);
                break;
        }
    }

    return config;
}

}  // namespace sdr
