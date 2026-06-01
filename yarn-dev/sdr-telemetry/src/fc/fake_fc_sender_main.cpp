// Fake Flight-Controller telemetry sender (C++ port of scripts/fake_fc_sender.py).
//
// Pushes JSON UDP packets at sdr-client's FC telemetry port (default 20000),
// emulating what a MAVLink → JSON bridge would produce. Useful for local /
// drone-side e2e testing of the GPS / Battery integration described in
// docs/raw/plans/20260506_gps_udp_integration_plan.md.
//
// Usage:
//     fake_fc_sender
//     fake_fc_sender --target 127.0.0.1:20000 --rate 5
//
// The lat/lon walks slowly so the dashboard shows movement; voltage drains
// gradually so battery looks "real".

#include <arpa/inet.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <unistd.h>

#include <atomic>
#include <chrono>
#include <cmath>
#include <csignal>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <iostream>
#include <random>
#include <string>
#include <thread>

#include <nlohmann/json.hpp>

namespace {

std::atomic<bool> g_running{true};

void handleSignal(int) { g_running.store(false); }

struct Args {
    std::string target = "127.0.0.1:20000";
    double rate    = 5.0;
    double lat     = 24.77653;
    double lon     = 121.042512;
    double alt     = 110.2812;
    double voltage = 16.2;
};

void printUsage(const char* prog) {
    std::cout
        << "Usage: " << prog << " [options]\n"
        << "  --target HOST:PORT   UDP target (default 127.0.0.1:20000)\n"
        << "  --rate   HZ          packets per second (default 5)\n"
        << "  --lat    DEG         base latitude (default 24.77653)\n"
        << "  --lon    DEG         base longitude (default 121.042512)\n"
        << "  --alt    M           base altitude (default 110.2812)\n"
        << "  --voltage V          starting battery voltage (default 16.2)\n"
        << "  -h, --help           show this help and exit\n";
}

bool parseArgs(int argc, char** argv, Args& out) {
    for (int i = 1; i < argc; ++i) {
        std::string a = argv[i];
        auto need = [&](const char* name) -> const char* {
            if (i + 1 >= argc) {
                std::cerr << "missing value for " << name << "\n";
                return nullptr;
            }
            return argv[++i];
        };
        if (a == "-h" || a == "--help") {
            printUsage(argv[0]);
            std::exit(0);
        } else if (a == "--target") {
            const char* v = need("--target"); if (!v) return false; out.target = v;
        } else if (a == "--rate") {
            const char* v = need("--rate"); if (!v) return false; out.rate = std::atof(v);
        } else if (a == "--lat") {
            const char* v = need("--lat"); if (!v) return false; out.lat = std::atof(v);
        } else if (a == "--lon") {
            const char* v = need("--lon"); if (!v) return false; out.lon = std::atof(v);
        } else if (a == "--alt") {
            const char* v = need("--alt"); if (!v) return false; out.alt = std::atof(v);
        } else if (a == "--voltage") {
            const char* v = need("--voltage"); if (!v) return false; out.voltage = std::atof(v);
        } else {
            std::cerr << "unknown argument: " << a << "\n";
            printUsage(argv[0]);
            return false;
        }
    }
    return true;
}

bool parseTarget(const std::string& s, std::string& host, uint16_t& port) {
    auto pos = s.rfind(':');
    if (pos == std::string::npos) {
        host = "127.0.0.1";
        port = static_cast<uint16_t>(std::atoi(s.c_str()));
    } else {
        host = s.substr(0, pos);
        if (host.empty()) host = "127.0.0.1";
        port = static_cast<uint16_t>(std::atoi(s.substr(pos + 1).c_str()));
    }
    return port != 0;
}

double roundTo(double v, int digits) {
    double f = std::pow(10.0, digits);
    return std::round(v * f) / f;
}

}  // namespace

int main(int argc, char** argv) {
    Args args;
    if (!parseArgs(argc, argv, args)) return 1;

    std::string host;
    uint16_t port = 0;
    if (!parseTarget(args.target, host, port)) {
        std::cerr << "invalid --target '" << args.target << "'\n";
        return 1;
    }

    int sock = ::socket(AF_INET, SOCK_DGRAM, 0);
    if (sock < 0) {
        std::cerr << "socket() failed: " << std::strerror(errno) << "\n";
        return 1;
    }

    sockaddr_in addr{};
    addr.sin_family = AF_INET;
    addr.sin_port   = htons(port);
    if (::inet_pton(AF_INET, host.c_str(), &addr.sin_addr) != 1) {
        std::cerr << "invalid host '" << host << "' (must be IPv4 dotted)\n";
        ::close(sock);
        return 1;
    }

    std::signal(SIGINT,  handleSignal);
    std::signal(SIGTERM, handleSignal);

    double rate = args.rate < 0.1 ? 0.1 : args.rate;
    auto period = std::chrono::duration<double>(1.0 / rate);

    std::cout << "[fake_fc] sending FC telemetry to " << host << ":" << port
              << " at " << args.rate << " Hz" << std::endl;

    std::mt19937 rng(std::random_device{}());
    std::uniform_real_distribution<double> jitter_ll(-1e-6, 1e-6);
    std::uniform_real_distribution<double> jitter_alt(-0.2, 0.2);

    auto t0 = std::chrono::steady_clock::now();
    uint64_t n = 0;
    int log_every = static_cast<int>(rate);
    if (log_every < 1) log_every = 1;

    while (g_running.load()) {
        auto now = std::chrono::steady_clock::now();
        double t = std::chrono::duration<double>(now - t0).count();

        // Slow circular drift around base lat/lon (~30 m radius)
        double dlat = std::cos(t * 0.1) * 0.0003;
        double dlon = std::sin(t * 0.1) * 0.0003;
        double voltage = args.voltage - t * 0.001;  // ~1 mV / sec drain
        if (voltage < 13.5) voltage = 13.5;

        nlohmann::json payload = {
            {"gps", {
                {"latitude",  args.lat + dlat + jitter_ll(rng)},
                {"longitude", args.lon + dlon + jitter_ll(rng)},
                {"altitude",  args.alt + jitter_alt(rng)},
            }},
            {"battery", {
                {"voltage", roundTo(voltage, 6)},
                {"current", -1.0},
            }},
        };
        std::string buf = payload.dump();

        ssize_t sent = ::sendto(sock, buf.data(), buf.size(), 0,
                                reinterpret_cast<sockaddr*>(&addr), sizeof(addr));
        if (sent < 0) {
            std::cerr << "[fake_fc] sendto() failed: " << std::strerror(errno) << "\n";
        } else {
            ++n;
            if (n % static_cast<uint64_t>(log_every) == 0) {
                std::cout << "[fake_fc] sent " << n
                          << " packets, latest=" << buf << std::endl;
            }
        }

        std::this_thread::sleep_for(period);
    }

    std::cout << "\n[fake_fc] stopped after " << n << " packets" << std::endl;
    ::close(sock);
    return 0;
}
