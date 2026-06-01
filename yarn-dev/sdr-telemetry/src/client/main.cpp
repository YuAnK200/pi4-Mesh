#include "../kcp/kcp_wrapper.hpp"
#include "../common/config.hpp"
#include "../common/message.hpp"
#include "../common/net_utils.hpp"
#include "../command/command_executor.hpp"
#include "../command/role_manager.hpp"
#include "../batman/batman_collector.hpp"
#include "../netstats/net_stats_collector.hpp"
#include "../wifi/wifi_stats_collector.hpp"

#include "../fc/fc_telemetry_collector.hpp"

#include <nlohmann/json.hpp>
#include <set>

#include <spdlog/spdlog.h>
#include <spdlog/sinks/basic_file_sink.h>
#include <spdlog/sinks/stdout_color_sinks.h>
#include <chrono>
#include <csignal>
#include <atomic>
#include <memory>
#include <thread>
#include <poll.h>

namespace {
    std::atomic<bool> g_running{true};

    void signalHandler(int /*signum*/) {
        spdlog::info("[Client] Shutting down...");
        g_running = false;
    }
}

#include <cstdio>

int main(int argc, char* argv[]) {
    // Disable stdout buffering for environments like systemd/Docker
    setvbuf(stdout, NULL, _IONBF, 0);
    // Setup signal handlers for graceful shutdown
    std::signal(SIGINT, signalHandler);
    std::signal(SIGTERM, signalHandler);

    // Parse configuration
    sdr::ClientConfig config = sdr::Config::parseClientArgs(argc, argv);

    // Derive conv from mesh interface MAC
    sdr::KCPConfig kcp_config = config.kcp;
    kcp_config.conv = sdr::deriveConv(config.mesh_interface);

    // Batman collector configuration
    sdr::BatmanConfig batConfig;
    batConfig.mesh_iface = config.mesh_interface;
    batConfig.batctl_path = config.batctl_path;
    batConfig.collect_trans_global = config.collect_trans_global;
    batConfig.collect_trans_local  = config.collect_trans_local;

    // Initialize spdlog
    spdlog::drop_all();  // drop any default loggers
    std::shared_ptr<spdlog::logger> logger;
    if (std::getenv("SDR_LOG_STDOUT")) {
        logger = spdlog::stdout_color_mt("sdr");
    } else {
        logger = spdlog::basic_logger_mt("sdr", "/tmp/sdr-client.log", true);
    }
    spdlog::set_default_logger(logger);
    spdlog::set_pattern("[%Y-%m-%d %H:%M:%S.%e] [%^%l%$] %v");
    spdlog::set_level(spdlog::level::info);
    
    // Ensure logs are written immediately
    spdlog::flush_on(spdlog::level::info);
    logger->flush_on(spdlog::level::info);
    spdlog::flush_every(std::chrono::seconds(1));

    spdlog::info("========================================");
    spdlog::info("    SDR Client (KCP + Remote Cmd)      ");
    spdlog::info("========================================");
    spdlog::info("  Server IP:      {}", config.server_ip);
    spdlog::info("  Server Port:    {}", config.server_port);
    spdlog::info("  Send Interval:  {} ms", config.send_interval_ms);
    spdlog::info("  Mesh Interface: {}", config.mesh_interface);
    spdlog::info("  Drone ID:       {}", config.drone_id);
    spdlog::info("  KCP Conv:       0x{:x}", kcp_config.conv);
    spdlog::info("========================================");

    try {
        // Create KCP wrapper (client mode). We hold it in a unique_ptr so we can
        // tear it down and recreate it (fresh socket → new ephemeral source port,
        // fresh KCP state at seq 0) when the server stops responding. The new
        // source port lets the server's port-change reconnect detection in
        // KCPServer::getOrCreateSession resync both sides cleanly.
        auto make_client = [&]() {
            return std::make_unique<sdr::KCPWrapper>(
                kcp_config, config.server_ip, config.server_port, 0);
        };
        std::unique_ptr<sdr::KCPWrapper> client_ptr = make_client();

        if (!client_ptr->isValid()) {
            spdlog::error("[Client] Failed to initialize KCP wrapper");
            return 1;
        }

        spdlog::info("[Client] Connected to {}:{}", config.server_ip, config.server_port);
        spdlog::info("[Client] Local port: {}", client_ptr->getLocalPort());

        // Create Batman collector
        sdr::BatmanCollector batman(batConfig);
        if (batman.isAvailable()) {
            spdlog::info("[Client] Batman-adv (batctl) available");
        } else {
            spdlog::warn("[Client] batctl not available or bat0 not present");
        }

        // Create net stats collector (same interface as batman)
        sdr::NetStatsCollector netStats(batConfig.mesh_iface);

        // Create WiFi stats collector (RSSI)
        sdr::WifiStatsConfig wifiConfig;
        // wifi_iface is the underlying radio, not bat0
        // Will be resolved from neighbor's hard_ifname at collect time
        wifiConfig.wifi_iface = "wlan0";
        sdr::WifiStatsCollector wifiStats(wifiConfig);
        if (wifiStats.isAvailable()) {
            spdlog::info("[Client] WiFi stats (iw) available");
        } else {
            spdlog::warn("[Client] iw not available — RSSI collection disabled");
        }


        // Create FC (flight controller) telemetry collector — JSON over UDP.
        // Bridge process (MAVROS / mavlink-router + json adapter) sends
        // {"gps":{...},"battery":{...}} to this UDP port.
        sdr::FcTelemetryConfig fcCfg;
        fcCfg.bind_ip  = config.fc_bind_ip;
        fcCfg.port     = config.fc_udp_port;
        fcCfg.stale_ms = config.fc_stale_ms;
        sdr::FcTelemetryCollector fc(fcCfg);
        if (fc.start()) {
            spdlog::info("[Client] FC telemetry UDP listening on {}:{}",
                         fcCfg.bind_ip, fcCfg.port);
        } else {
            spdlog::warn("[Client] FC telemetry UDP source unavailable — telemetry will omit gps/battery");
        }

        // Create command executor
        sdr::CommandExecutor executor;

        // Create role manager
        sdr::RoleManager role_manager(config.batctl_path, config.mesh_interface, config.config_path);

        // Apply persisted role on startup
        if (!config.role.empty()) {
            spdlog::info("[Client] Applying persisted role: {}", config.role);
            auto role_result = role_manager.applyRole(config.role);
            if (role_result.success) {
                spdlog::info("[Client] Role '{}' applied (gw_mode {})", config.role,
                             sdr::RoleManager::roleToBatctlMode(config.role));
            } else {
                spdlog::warn("[Client] Failed to apply persisted role: {}", role_result.error);
            }
        } else {
            // Load from config file in case role was set externally
            std::string persisted = role_manager.loadPersistedRole();
            if (!persisted.empty()) {
                spdlog::info("[Client] Applying persisted role from config: {}", persisted);
                role_manager.applyRole(persisted);
            }
        }

        // Registration state machine
        enum class RegState { UNREGISTERED, REGISTERING, READY };
        RegState reg_state = RegState::UNREGISTERED;
        auto last_reg_attempt = std::chrono::steady_clock::time_point{};
        constexpr auto REG_RETRY_INTERVAL = std::chrono::milliseconds(2000);

        // Server liveness: if no inbound message arrives within this window
        // after we successfully registered, assume the server died/restarted
        // and recreate KCPWrapper (new ephemeral port → server's port-change
        // reconnect detection resyncs both KCP states from seq 0).
        constexpr auto PEER_TIMEOUT = std::chrono::milliseconds(10000);
        auto last_server_msg = std::chrono::steady_clock::now();

        // Main loop: POSIX poll
        struct pollfd fds[1];
        fds[0].fd = client_ptr->getSocketFd();
        fds[0].events = POLLIN;

        auto lastTelemetry = std::chrono::steady_clock::now();

        while (g_running) {
            client_ptr->updateKCP();
            auto now = std::chrono::steady_clock::now();

            // Liveness check: only meaningful once we were READY at some point.
            if (reg_state == RegState::READY &&
                now - last_server_msg > PEER_TIMEOUT) {
                spdlog::warn("[Client] No server response for {} ms — recreating KCP session",
                             std::chrono::duration_cast<std::chrono::milliseconds>(
                                 now - last_server_msg).count());
                client_ptr.reset();           // close old socket, release old KCP
                client_ptr = make_client();   // fresh socket → new ephemeral port
                if (!client_ptr->isValid()) {
                    spdlog::error("[Client] Failed to recreate KCP wrapper, retrying next loop");
                    std::this_thread::sleep_for(std::chrono::milliseconds(500));
                    continue;
                }
                fds[0].fd = client_ptr->getSocketFd();
                spdlog::info("[Client] Reconnected, new local port: {}", client_ptr->getLocalPort());
                reg_state = RegState::UNREGISTERED;
                last_reg_attempt = std::chrono::steady_clock::time_point{};
                last_server_msg = now;        // reset timer so we don't loop
                continue;
            }

            // Registration retry logic
            if (reg_state != RegState::READY) {
                if (now - last_reg_attempt >= REG_RETRY_INTERVAL) {
                    sdr::Message reg;
                    reg.type = sdr::MessageType::REGISTER;
                    reg.payload = {
                        {"drone_id", config.drone_id},
                        {"ip", sdr::getInterfaceIP(config.mesh_interface)},
                        {"hostname", sdr::getHostname()}
                    };
                    client_ptr->send(reg.serialize());
                    reg_state = RegState::REGISTERING;
                    last_reg_attempt = now;
                    spdlog::info("[Client] Sending REGISTER...");
                }
            }

            // Calculate poll timeout
            int timeout_ms = static_cast<int>(client_ptr->getNextUpdateMs());
            // Cap by telemetry interval
            if (reg_state == RegState::READY) {
                auto elapsed = std::chrono::duration_cast<std::chrono::milliseconds>(
                    now - lastTelemetry).count();
                int nextTelemetry = config.send_interval_ms - static_cast<int>(elapsed);
                if (nextTelemetry < 0) nextTelemetry = 0;
                timeout_ms = std::min(timeout_ms, nextTelemetry);
            }
            // Cap by registration retry
            if (reg_state != RegState::READY) {
                auto elapsed = std::chrono::duration_cast<std::chrono::milliseconds>(
                    now - last_reg_attempt).count();
                int nextReg = static_cast<int>(REG_RETRY_INTERVAL.count()) - static_cast<int>(elapsed);
                if (nextReg < 0) nextReg = 0;
                timeout_ms = std::min(timeout_ms, nextReg);
            }

            int ret = poll(fds, 1, timeout_ms);
            if (ret < 0 && errno == EINTR) {
                continue; // Interrupted by signal
            }

            if (ret > 0 && (fds[0].revents & POLLIN)) {
                // Any UDP packet from the server (including pure KCP ACKs
                // that never surface as an application message) is proof of
                // life — bump the liveness timer here, not only inside the
                // recv() loop below. Otherwise a healthy session that's only
                // exchanging TELEMETRY upstream + KCP ACKs downstream would
                // look dead after PEER_TIMEOUT and trigger a needless reset.
                last_server_msg = std::chrono::steady_clock::now();
                client_ptr->inputFromUDP();
            }

            // Receive and handle messages
            std::string data;
            while (client_ptr->recv(data) > 0) {
                last_server_msg = std::chrono::steady_clock::now();
                auto msg = sdr::Message::deserialize(data);
                if (!msg) continue;

                switch (msg->type) {
                    case sdr::MessageType::REGISTER_ACK:
                        reg_state = RegState::READY;
                        spdlog::info("[Client] Registered OK — ready to stream");
                        break;

                    case sdr::MessageType::CMD_REQUEST: {
                        std::string action = msg->payload.value("action", "");

                        if (action == "set_role") {
                            std::string role = msg->payload.value("role", "");
                            spdlog::info("[Client] set_role request: {}", role);

                            auto role_result = role_manager.applyRole(role);

                            sdr::Message resp;
                            resp.type = sdr::MessageType::CMD_RESPONSE;
                            resp.id = msg->id;
                            resp.payload = {
                                {"action", "set_role"},
                                {"role", role_result.role},
                                {"exit_code", role_result.success ? 0 : 1},
                                {"stdout", role_result.batctl_output},
                                {"stderr", role_result.error},
                                {"timed_out", false},
                                {"duration_ms", role_result.duration_ms}
                            };
                            client_ptr->send(resp.serialize());
                            spdlog::info("[Client] set_role completed: {} (success={})",
                                         role_result.role, role_result.success);
                        } else {
                            // Generic shell command execution
                            std::string cmd = msg->payload.value("command", "");
                            uint32_t cmd_timeout = msg->payload.value("timeout_ms", 30000);

                            spdlog::info("[Client] Executing command: {}", cmd);
                            auto result = executor.execute(cmd, cmd_timeout);

                            sdr::Message resp;
                            resp.type = sdr::MessageType::CMD_RESPONSE;
                            resp.id = msg->id;
                            resp.payload = {
                                {"exit_code", result.exit_code},
                                {"stdout", result.stdout_data},
                                {"stderr", result.stderr_data},
                                {"timed_out", result.timed_out},
                                {"truncated", result.truncated},
                                {"duration_ms", result.duration_ms}
                            };
                            client_ptr->send(resp.serialize());
                            spdlog::info("[Client] Command completed (exit={}, {}ms)", result.exit_code, result.duration_ms);
                        }
                        break;
                    }
                    default:
                        break;
                }
            }

            // Periodic telemetry (only when registered)
            now = std::chrono::steady_clock::now();
            if (reg_state == RegState::READY &&
                now - lastTelemetry >= std::chrono::milliseconds(config.send_interval_ms)) {
                auto telemetry = batman.collect();
                spdlog::info("[Client] Collected: originators={} neighbors={} tg={} tl={}",
                             telemetry.originators.size(), telemetry.neighbors.size(),
                             telemetry.trans_global.size(), telemetry.trans_local.size());
                sdr::Message msg;
                msg.type = sdr::MessageType::TELEMETRY;
                msg.payload = nlohmann::json::parse(sdr::BatmanCollector::toJson(telemetry),
                                                     nullptr, false);
                if (msg.payload.is_discarded()) {
                    msg.payload = nlohmann::json::object();
                }
                msg.payload["drone_id"] = config.drone_id;
                msg.payload["role"] = role_manager.currentRole();

                auto netSample = netStats.sample();
                msg.payload["net_stats"] = sdr::NetStatsCollector::toJson(netSample.stats);
                msg.payload["net_rates"] = sdr::NetStatsCollector::toJson(netSample.rates);

                // Collect WiFi RSSI for batman neighbors
                if (wifiStats.isAvailable()) {
                    auto wifi = wifiStats.collect(telemetry.neighbors);
                    if (!wifi.empty()) {
                        msg.payload["wifi_stats"] = sdr::WifiStatsCollector::toJson(wifi);
                        spdlog::debug("[Client] WiFi RSSI: {} stations", wifi.size());
                    }
                }


                // FC telemetry pass-through: top-level merge so
                // {"gps":{...},"battery":{...}} ends up as
                // payload.gps / payload.battery (siblings of net_stats).
                // Reserved keys (drone_id, role, batman fields, …) are
                // never overwritten, so a misbehaving bridge can't spoof
                // identity or stomp on real telemetry.
                if (fc.isAvailable() &&
                    fc.isFresh(std::chrono::milliseconds(config.fc_stale_ms))) {
                    if (auto snap = fc.latest(); snap && snap->is_object()) {
                        static const std::set<std::string> reserved = {
                            "drone_id", "role", "net_rates", "net_stats",
                            "wifi_stats", "originators", "neighbors",
                            "trans_global", "trans_local"
                        };
                        size_t merged = 0;
                        for (auto it = snap->begin(); it != snap->end(); ++it) {
                            if (reserved.count(it.key())) continue;
                            msg.payload[it.key()] = it.value();
                            ++merged;
                        }
                        if (merged > 0) {
                            spdlog::debug("[Client] FC telemetry: merged {} top-level keys", merged);
                        }
                    }
                }

                // TELEMETRY uses zstd(msgpack) — payload is large enough
                // (kB scale) that zstd's overhead pays off vs. plain msgpack.
                std::string wire = msg.serialize(sdr::WireFormat::ZSTD_MSGPACK);
                client_ptr->send(wire);
                spdlog::info("[Client] Sent TELEMETRY (payload_json={}B wire={}B fmt=zstd+msgpack)",
                             msg.payload.dump().size(), wire.size());
                lastTelemetry = now;
            }
        }

        // Print final stats
        auto stats = client_ptr->getStats();
        spdlog::info("[Client] Final Stats: {} bytes out, {} bytes in", stats.bytesSent, stats.bytesReceived);
        spdlog::info("[Client] Shutdown complete.");

    } catch (const std::exception& e) {
        spdlog::error("[Client] Error: {}", e.what());
        return 1;
    }

    return 0;
}
