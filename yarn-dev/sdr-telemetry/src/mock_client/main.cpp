/**
 * mock_client — Fake sdr_client for testing sdr_server without real drones.
 *
 * Usage:
 *   ./build/bin/mock_client [options]
 *
 * Options:
 *   --server-ip   IP          Server IP (default: 127.0.0.1)
 *   --server-port PORT        Server port (default: 12345)
 *   --drone-id    ID          Drone ID string (default: mock-drone-01)
 *   --drone-ip    IP          Drone IP reported in telemetry (default: 10.0.0.99)
 *   --interval    MS          Telemetry send interval ms (default: 1000)
 *   --conv        HEX         KCP conv ID in hex (default: 0xDEADBEEF)
 *   --peers       IP,IP,...   Comma-separated peer drone IPs (for realistic topology)
 *
 * MAC addresses are derived deterministically from IP, so all mock instances
 * agree on each other's MACs — enabling topology cross-referencing to work.
 *
 * Example (3-drone mesh):
 *   ./mock_client --drone-ip 10.0.0.91 --conv AA000001 --peers 10.0.0.92,10.0.0.93
 *   ./mock_client --drone-ip 10.0.0.92 --conv AA000002 --peers 10.0.0.91,10.0.0.93
 *   ./mock_client --drone-ip 10.0.0.93 --conv AA000003 --peers 10.0.0.91,10.0.0.92
 */

#include "../kcp/kcp_wrapper.hpp"
#include "../common/message.hpp"
#include "../common/types.hpp"

#include <nlohmann/json.hpp>
#include <spdlog/spdlog.h>

#include <atomic>
#include <chrono>
#include <csignal>
#include <cstdlib>
#include <poll.h>
#include <random>
#include <sstream>
#include <string>
#include <vector>

namespace {
    std::atomic<bool> g_running{true};
    void signalHandler(int) { g_running = false; }
}

// ---------------------------------------------------------------------------
// Deterministic MAC from IP — all mock instances agree on same mapping
// "10.0.0.91" → "aa:bb:0a:00:00:5b"
// ---------------------------------------------------------------------------
static std::string macFromIp(const std::string& ip) {
    unsigned int a = 0, b = 0, c = 0, d = 0;
    std::sscanf(ip.c_str(), "%u.%u.%u.%u", &a, &b, &c, &d);
    char buf[18];
    std::snprintf(buf, sizeof(buf), "aa:bb:%02x:%02x:%02x:%02x", a, b, c, d);
    return buf;
}

static std::vector<std::string> splitComma(const std::string& s) {
    std::vector<std::string> result;
    std::stringstream ss(s);
    std::string token;
    while (std::getline(ss, token, ',')) {
        if (!token.empty()) result.push_back(token);
    }
    return result;
}

// ---------------------------------------------------------------------------
// Fake data generators — aware of peer topology
// ---------------------------------------------------------------------------
static std::mt19937 rng{std::random_device{}()};

static nlohmann::json buildOriginators(const std::string& own_mac,
                                        const std::vector<std::string>& peer_macs) {
    std::uniform_int_distribution<int> tqDist(180, 255);
    std::uniform_int_distribution<int> tputDist(20000, 65000);
    std::uniform_int_distribution<int> seenDist(50, 300);

    nlohmann::json arr = nlohmann::json::array();

    // Entry for self
    arr.push_back({
        {"orig_address",    own_mac},
        {"neigh_address",   own_mac},
        {"hard_ifname",     "mesh0"},
        {"hard_ifindex",    3},
        {"last_seen_msecs", 0},
        {"tq",              255},
        {"throughput",      65000},
        {"best",            true}
    });

    // Entry for each peer — simulates batman routing table
    for (const auto& peer_mac : peer_macs) {
        arr.push_back({
            {"orig_address",    peer_mac},   // destination node MAC
            {"neigh_address",   peer_mac},   // next-hop MAC (direct neighbor)
            {"hard_ifname",     "mesh0"},
            {"hard_ifindex",    3},
            {"last_seen_msecs", seenDist(rng)},
            {"tq",              tqDist(rng)},
            {"throughput",      tputDist(rng)},
            {"best",            false}  // Only self-to-self should be best=true
        });
    }
    return arr;
}

static nlohmann::json buildNeighbors(const std::vector<std::string>& peer_macs) {
    std::uniform_int_distribution<int> tputDist(20000, 65000);
    std::uniform_int_distribution<int> seenDist(50, 300);

    nlohmann::json arr = nlohmann::json::array();
    for (const auto& peer_mac : peer_macs) {
        arr.push_back({
            {"neigh_address",   peer_mac},
            {"hard_ifname",     "mesh0"},
            {"hard_ifindex",    3},
            {"last_seen_msecs", seenDist(rng)},
            {"throughput",      tputDist(rng)}
        });
    }
    return arr;
}

static nlohmann::json buildNetStats(const std::string& iface,
                                    uint64_t& tx_bytes, uint64_t& rx_bytes,
                                    uint64_t& tx_pkts,  uint64_t& rx_pkts) {
    std::uniform_int_distribution<int> byteDelta(500, 5000);
    std::uniform_int_distribution<int> pktDelta(5, 50);
    tx_bytes += static_cast<uint64_t>(byteDelta(rng));
    rx_bytes += static_cast<uint64_t>(byteDelta(rng));
    tx_pkts  += static_cast<uint64_t>(pktDelta(rng));
    rx_pkts  += static_cast<uint64_t>(pktDelta(rng));
    return {
        {"iface",      iface},
        {"tx_bytes",   tx_bytes},
        {"rx_bytes",   rx_bytes},
        {"tx_packets", tx_pkts},
        {"rx_packets", rx_pkts},
        {"tx_dropped", 0},
        {"rx_dropped", 0},
        {"tx_errors",  0},
        {"rx_errors",  0}
    };
}

// ---------------------------------------------------------------------------
// Argument parsing
// ---------------------------------------------------------------------------
struct Args {
    std::string server_ip   = "127.0.0.1";
    int         server_port = 12345;
    std::string drone_id    = "mock-drone-01";
    std::string drone_ip    = "10.0.0.99";
    int         interval_ms = 1000;
    uint32_t    conv        = 0xDEADBEEF;
    std::string peers;   // comma-separated peer IPs
};

static Args parseArgs(int argc, char* argv[]) {
    Args a;
    for (int i = 1; i < argc - 1; ++i) {
        std::string key = argv[i];
        std::string val = argv[i + 1];
        if      (key == "--server-ip")   { a.server_ip   = val; ++i; }
        else if (key == "--server-port") { a.server_port = std::stoi(val); ++i; }
        else if (key == "--drone-id")    { a.drone_id    = val; ++i; }
        else if (key == "--drone-ip")    { a.drone_ip    = val; ++i; }
        else if (key == "--interval")    { a.interval_ms = std::stoi(val); ++i; }
        else if (key == "--conv")        { a.conv = static_cast<uint32_t>(std::stoul(val, nullptr, 16)); ++i; }
        else if (key == "--peers")       { a.peers = val; ++i; }
    }
    return a;
}

// ---------------------------------------------------------------------------
// Main
// ---------------------------------------------------------------------------
int main(int argc, char* argv[]) {
    std::signal(SIGINT,  signalHandler);
    std::signal(SIGTERM, signalHandler);

    Args args = parseArgs(argc, argv);

    // Derive own MAC and peer MACs from IPs
    std::string own_mac = macFromIp(args.drone_ip);
    std::vector<std::string> peer_ips = splitComma(args.peers);
    std::vector<std::string> peer_macs;
    for (const auto& pip : peer_ips) peer_macs.push_back(macFromIp(pip));

    spdlog::set_pattern("[%H:%M:%S.%e] [%^%l%$] %v");
    spdlog::info("=== SDR Mock Client ===");
    spdlog::info("  Server:    {}:{}", args.server_ip, args.server_port);
    spdlog::info("  Drone ID:  {}", args.drone_id);
    spdlog::info("  Drone IP:  {}", args.drone_ip);
    spdlog::info("  Own MAC:   {}", own_mac);
    spdlog::info("  Peers:     {} ({})", args.peers.empty() ? "(none)" : args.peers, peer_macs.size());
    spdlog::info("  Interval:  {} ms", args.interval_ms);
    spdlog::info("  Conv:      0x{:x}", args.conv);
    spdlog::info("=======================");

    sdr::KCPConfig kcp;
    kcp.conv = args.conv; kcp.mtu = 1200; kcp.nodelay = 1;
    kcp.interval_ms = 10; kcp.resend = 2; kcp.nc = 1;
    kcp.sndwnd = 128; kcp.rcvwnd = 128;

    sdr::KCPWrapper client(kcp, args.server_ip, args.server_port, 0);
    if (!client.isValid()) { spdlog::error("Failed to initialize KCP"); return 1; }

    enum class RegState { UNREGISTERED, REGISTERING, READY };
    RegState state = RegState::UNREGISTERED;
    auto lastRegAttempt = std::chrono::steady_clock::time_point{};
    constexpr auto REG_INTERVAL = std::chrono::milliseconds(2000);
    auto lastTelemetry = std::chrono::steady_clock::now();

    uint64_t tx_bytes = 0, rx_bytes = 0, tx_pkts = 0, rx_pkts = 0;

    struct pollfd fds[1];
    fds[0].fd = client.getSocketFd();
    fds[0].events = POLLIN;

    while (g_running) {
        client.updateKCP();
        auto now = std::chrono::steady_clock::now();

        // Registration
        if (state != RegState::READY && now - lastRegAttempt >= REG_INTERVAL) {
            sdr::Message reg;
            reg.type    = sdr::MessageType::REGISTER;
            reg.payload = {
                {"drone_id", args.drone_id},
                {"ip",       args.drone_ip},
                {"hostname", args.drone_id + ".local"}
            };
            client.send(reg.serialize());
            state = RegState::REGISTERING;
            lastRegAttempt = now;
            spdlog::info("[Register] Sending REGISTER...");
        }

        // Poll timeout
        int timeout_ms = static_cast<int>(client.getNextUpdateMs());
        if (state == RegState::READY) {
            auto elapsed = std::chrono::duration_cast<std::chrono::milliseconds>(now - lastTelemetry).count();
            timeout_ms = std::min(timeout_ms, std::max(args.interval_ms - (int)elapsed, 0));
        } else {
            auto elapsed = std::chrono::duration_cast<std::chrono::milliseconds>(now - lastRegAttempt).count();
            timeout_ms = std::min(timeout_ms, std::max((int)REG_INTERVAL.count() - (int)elapsed, 0));
        }

        poll(fds, 1, timeout_ms);
        if (fds[0].revents & POLLIN) client.inputFromUDP();

        // Receive
        std::string data;
        while (client.recv(data) > 0) {
            auto msg = sdr::Message::deserialize(data);
            if (!msg) continue;
            if (msg->type == sdr::MessageType::REGISTER_ACK) {
                state = RegState::READY;
                spdlog::info("[Register] ACK received — starting telemetry stream");
            }
        }

        // Send telemetry
        now = std::chrono::steady_clock::now();
        if (state == RegState::READY &&
            now - lastTelemetry >= std::chrono::milliseconds(args.interval_ms)) {

            auto ts = std::chrono::duration_cast<std::chrono::milliseconds>(
                now.time_since_epoch()).count();

            sdr::Message telemetry;
            telemetry.type    = sdr::MessageType::TELEMETRY;
            telemetry.payload = {
                {"drone_id",        args.drone_id},
                {"timestamp_ms",    ts},
                {"mesh_iface",      "bat0"},
                {"originators_ok",  true},
                {"neighbors_ok",    true},
                {"trans_global_ok", false},
                {"trans_local_ok",  false},
                {"originators",     buildOriginators(own_mac, peer_macs)},
                {"neighbors",       buildNeighbors(peer_macs)},
                {"trans_global",    nlohmann::json::array()},
                {"trans_local",     nlohmann::json::array()},
                {"net_stats",       buildNetStats("bat0", tx_bytes, rx_bytes, tx_pkts, rx_pkts)}
            };

            client.send(telemetry.serialize());
            spdlog::info("[Telemetry] Sent: {} originators, {} neighbors",
                         peer_macs.size() + 1, peer_macs.size());
            lastTelemetry = now;
        }
    }

    spdlog::info("Shutdown.");
    return 0;
}
