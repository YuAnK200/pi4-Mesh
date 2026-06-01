#pragma once

#include <cstdint>
#include <string>

namespace sdr {

// KCP Configuration
struct KCPConfig {
    uint32_t conv = 0x11223344;      // Conversation ID
    int mtu = 1200;                   // MTU (safe for SDR)
    int nodelay = 1;                  // 1 = no delay mode
    int interval_ms = 10;             // Internal update interval
    int resend = 2;                   // Fast retransmit trigger
    int nc = 1;                       // Disable congestion control (for SDR)
    int sndwnd = 128;                 // Send window size
    int rcvwnd = 128;                 // Receive window size
};

// ZMQ Configuration (Gateway)
struct ZMQConfig {
    std::string pull_endpoint = "tcp://127.0.0.1:5555";
    std::string pub_endpoint = "tcp://127.0.0.1:5556";
};

// Server Configuration
struct ServerConfig {
    std::string bind_ip = "0.0.0.0";
    int bind_port = 12345;
    KCPConfig kcp;
    ZMQConfig zmq;
};

// Client Configuration
struct ClientConfig {
    std::string server_ip = "127.0.0.1";
    int server_port = 12345;
    int send_interval_ms = 1000;
    KCPConfig kcp;
    std::string mesh_interface = "mesh0";  // for MAC-based conv derivation
    std::string drone_id = "";             // unique drone identifier
    std::string batctl_path = "/usr/sbin/batctl";  // path to batctl binary
    bool collect_trans_global = false;  // tgj — large, disabled by default
    bool collect_trans_local  = false;  // tlj — large, disabled by default
    std::string role = "";              // "leader", "follower", or "" (unset)
    std::string config_path = "";       // path to this config file (for persistence)


    // Flight-Controller telemetry (GPS / battery / …) source — V1: JSON over UDP.
    // See docs/raw/plans/20260506_gps_udp_integration_plan.md
    std::string fc_bind_ip = "0.0.0.0";
    int         fc_udp_port = 20000;
    int         fc_stale_ms = 5000;
};

// Error codes
enum class ErrorCode {
    OK = 0,
    SOCKET_CREATE_FAILED,
    SOCKET_BIND_FAILED,
    KCP_CREATE_FAILED,
    CONFIG_LOAD_FAILED,
    INVALID_ARGUMENT
};

// Default buffer size
constexpr size_t DEFAULT_BUFFER_SIZE = 8192;

}  // namespace sdr
