#include "../kcp/kcp_server.hpp"
#include "../common/config.hpp"
#include "../common/message.hpp"
#include "../common/net_utils.hpp"

#include <cppzmq/zmq.hpp>
#include <cppzmq/zmq_addon.hpp>

#include <spdlog/spdlog.h>
#include <spdlog/sinks/basic_file_sink.h>
#include <spdlog/sinks/stdout_color_sinks.h>
#include <csignal>
#include <cerrno>
#include <atomic>
#include <chrono>
#include <unordered_map>

namespace {
    std::atomic<bool> g_running{true};

    void signalHandler(int /*signum*/) {
        spdlog::info("[Gateway] Shutting down...");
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
    sdr::ServerConfig config = sdr::Config::parseServerArgs(argc, argv);

    // Initialize spdlog
    spdlog::drop_all();  // drop any default loggers
    std::shared_ptr<spdlog::logger> logger;
    if (std::getenv("SDR_LOG_STDOUT")) {
        logger = spdlog::stdout_color_mt("sdr");
    } else {
        logger = spdlog::basic_logger_mt("sdr", "/tmp/sdr-server.log", true);
    }
    spdlog::set_default_logger(logger);
    spdlog::set_pattern("[%Y-%m-%d %H:%M:%S.%e] [%^%l%$] %v");
    spdlog::set_level(spdlog::level::info);
    
    // Ensure logs are written immediately
    spdlog::flush_on(spdlog::level::info);
    logger->flush_on(spdlog::level::info);
    spdlog::flush_every(std::chrono::seconds(1));

    spdlog::info("========================================");
    spdlog::info("    SDR Gateway (KCP + ZMQ)            ");
    spdlog::info("========================================");
    spdlog::info("  Bind IP:       {}", config.bind_ip);
    spdlog::info("  Bind Port:     {}", config.bind_port);
    spdlog::info("  ZMQ PULL:      {}", config.zmq.pull_endpoint);
    spdlog::info("  ZMQ PUB:       {}", config.zmq.pub_endpoint);
    spdlog::info("  KCP MTU:       {}", config.kcp.mtu);
    spdlog::info("========================================");

    try {
        // Create KCP Server (multi-session)
        sdr::KCPServer kcp_server(config.kcp, config.bind_port);
        if (kcp_server.getSocketFd() < 0) {
            spdlog::error("[Gateway] Failed to initialize KCP server");
            return 1;
        }

        // Create ZMQ context + sockets
        zmq::context_t ctx(1);
        zmq::socket_t pull(ctx, zmq::socket_type::pull);
        zmq::socket_t pub(ctx, zmq::socket_type::pub);
        pull.bind(config.zmq.pull_endpoint);
        pub.bind(config.zmq.pub_endpoint);

        spdlog::info("[Gateway] ZMQ sockets bound");

        // IP → conv mapping for routing
        std::unordered_map<std::string, uint32_t> ipToConv;

        // Helper: lookup IP by conv
        auto lookupIPByConv = [&](uint32_t conv) -> std::string {
            for (const auto& [ip, c] : ipToConv) {
                if (c == conv) return ip;
            }
            return "";
        };

        // KCP message callback
        kcp_server.setMessageCallback([&](uint32_t conv, const std::string& data) {
            auto msg = sdr::Message::deserialize(data);
            if (!msg) {
                spdlog::error("[Gateway] Failed to deserialize message from conv=0x{:x}", conv);
                return;
            }

            spdlog::debug("[Gateway] Received msg type={} from conv=0x{:x}", (int)msg->type, conv);

            switch (msg->type) {
                case sdr::MessageType::REGISTER: {
                    auto* session = kcp_server.findSession(conv);
                    if (!session) break;

                    std::string drone_ip = msg->payload.value("ip", "");
                    std::string drone_id = msg->payload.value("drone_id", "");

                    // If another session already owns this IP, it's a stale session — remove it
                    auto oldIt = ipToConv.find(drone_ip);
                    if (oldIt != ipToConv.end() && oldIt->second != conv) {
                        uint32_t old_conv = oldIt->second;
                        spdlog::info("[Gateway] Drone {} reconnected: replacing old conv=0x{:x} with new conv=0x{:x}",
                                     drone_id, old_conv, conv);
                        kcp_server.removeSession(old_conv);
                        ipToConv.erase(oldIt);
                    }

                    session->drone_ip = drone_ip;
                    session->drone_id = drone_id;
                    session->registered = true;
                    ipToConv[drone_ip] = conv;

                    sdr::Message ack;
                    ack.type = sdr::MessageType::REGISTER_ACK;
                    ack.payload = {{"status", "ok"}};
                    kcp_server.sendTo(conv, ack.serialize());

                    spdlog::info("[Gateway] Drone {} ({}) registered, conv=0x{:x}", drone_id, drone_ip, conv);
                    break;
                }
                case sdr::MessageType::CMD_RESPONSE:
                case sdr::MessageType::TELEMETRY: {
                    // Inject source IP, forward to ZMQ PUB with topic
                    msg->source = lookupIPByConv(conv);
                    std::string topic = (msg->type == sdr::MessageType::TELEMETRY)
                        ? "telemetry" : "cmd_resp";
                    if (msg->type == sdr::MessageType::TELEMETRY) {
                        std::string drone = msg->payload.value("drone_id", "unknown");
                        spdlog::info("[Gateway] TELEMETRY from {} ({}), conv=0x{:x}, payload={}B",
                                     drone, msg->source, conv, msg->payload.dump().size());

                        // Debug: batman mesh data
                        spdlog::debug("[Gateway] TELEMETRY detail drone={} mesh_iface={} timestamp_ms={}",
                                      drone,
                                      msg->payload.value("mesh_iface", ""),
                                      msg->payload.value("timestamp_ms", 0));
                        if (msg->payload.contains("originators")) {
                            spdlog::debug("[Gateway]   originators({}):", msg->payload["originators"].size());
                            for (const auto& o : msg->payload["originators"]) {
                                spdlog::debug("[Gateway]     {} via {} last_seen={}ms TQ={}",
                                              o.value("orig", ""), o.value("next_hop", ""),
                                              o.value("last_seen_ms", 0), o.value("tq", 0));
                            }
                        }
                        if (msg->payload.contains("neighbors")) {
                            spdlog::debug("[Gateway]   neighbors({}):", msg->payload["neighbors"].size());
                            for (const auto& n : msg->payload["neighbors"]) {
                                spdlog::debug("[Gateway]     {} last_seen={}ms",
                                              n.value("neigh", ""), n.value("last_seen_ms", 0));
                            }
                        }

                        // Debug: net_stats
                        if (msg->payload.contains("net_stats")) {
                            const auto& ns = msg->payload["net_stats"];
                            spdlog::debug("[Gateway]   net_stats iface={} tx_bytes={} rx_bytes={} "
                                          "tx_pkts={} rx_pkts={} tx_drop={} rx_drop={} tx_err={} rx_err={}",
                                          ns.value("iface", ""), ns.value("tx_bytes", 0), ns.value("rx_bytes", 0),
                                          ns.value("tx_packets", 0), ns.value("rx_packets", 0),
                                          ns.value("tx_dropped", 0), ns.value("rx_dropped", 0),
                                          ns.value("tx_errors", 0), ns.value("rx_errors", 0));
                        }
                    }
                    pub.send(zmq::buffer(topic), zmq::send_flags::sndmore);

                    // ZMQ downstream (zmq-bridge / backend / Grafana) consumes JSON.
                    pub.send(zmq::buffer(msg->serialize(sdr::WireFormat::JSON)),
                             zmq::send_flags::dontwait);
                    break;
                }
                default:
                    break;
            }
        });

        // Main event loop
        zmq::pollitem_t items[] = {
            { static_cast<void*>(pull), 0, ZMQ_POLLIN, 0 },
            { nullptr, kcp_server.getSocketFd(), ZMQ_POLLIN, 0 }
        };

        auto lastCleanup = std::chrono::steady_clock::now();
        auto lastStats = std::chrono::steady_clock::now();

        while (g_running) {
            kcp_server.update();
            long timeout_ms = static_cast<long>(kcp_server.getNextUpdateMs());

            // Periodic session cleanup (every 10s, remove sessions idle > 5 min)
            auto now = std::chrono::steady_clock::now();
            if (now - lastCleanup > std::chrono::seconds(10)) {
                auto removed = kcp_server.cleanupInactiveSessions(300000);  // 5 min
                if (removed > 0) {
                    // Clean up ipToConv entries for removed sessions
                    for (auto it = ipToConv.begin(); it != ipToConv.end();) {
                        if (!kcp_server.findSession(it->second)) {
                            it = ipToConv.erase(it);
                        } else {
                            ++it;
                        }
                    }
                }
                lastCleanup = now;
            }

            // Periodic stats (every 30s)
            if (now - lastStats > std::chrono::seconds(30)) {
                spdlog::info("[Gateway] Active sessions: {}, Registered drones: {}", kcp_server.sessionCount(), ipToConv.size());
                lastStats = now;
            }

            try {
                zmq::poll(items, 2, std::chrono::milliseconds(timeout_ms));
            } catch (const zmq::error_t& e) {
                if (e.num() == EINTR) {
                    continue; // Interrupted by signal, loop will check g_running and exit nicely
                }
                throw; // Rethrow other unexpected ZMQ errors
            }

            // ZMQ PULL ready (max 10 per iteration — quota)
            if (items[0].revents & ZMQ_POLLIN) {
                int quota = 10;
                while (quota-- > 0) {
                    zmq::message_t zmq_msg;
                    auto res = pull.recv(zmq_msg, zmq::recv_flags::dontwait);
                    if (!res) break;

                    auto msg = sdr::Message::deserialize(zmq_msg.to_string());
                    if (!msg) continue;


                    // Route by target IP. Re-serialize as msgpack for the
                    // KCP wire (CLI side sends JSON over ZMQ).
                    auto it = ipToConv.find(msg->target);
                    if (it != ipToConv.end()) {
                        kcp_server.sendTo(it->second, msg->serialize());
                    } else {
                        spdlog::error("[Gateway] Unknown target: {}", msg->target);
                    }
                }
            }

            // UDP ready
            if (items[1].revents & ZMQ_POLLIN) {
                kcp_server.inputFromUDP();
            }
        }

        spdlog::info("[Gateway] Shutdown complete.");

    } catch (const std::exception& e) {
        spdlog::error("[Gateway] Error: {}", e.what());
        return 1;
    }

    return 0;
}
