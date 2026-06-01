#include "batman_collector.hpp"
#include <nlohmann/json.hpp>

#include <array>
#include <chrono>
#include <cstdio>
#include <spdlog/spdlog.h>
#include <memory>

namespace sdr {

namespace {

uint64_t currentTimeMs() {
    auto now = std::chrono::system_clock::now();
    auto duration = now.time_since_epoch();
    return std::chrono::duration_cast<std::chrono::milliseconds>(duration).count();
}

std::optional<std::string> executeCommand(const std::string& cmd, uint32_t timeout_ms) {
    (void)timeout_ms;
    std::array<char, 4096> buffer;
    std::string result;

    std::unique_ptr<FILE, decltype(&pclose)> pipe(popen(cmd.c_str(), "r"), pclose);
    if (!pipe) return std::nullopt;

    while (fgets(buffer.data(), buffer.size(), pipe.get()) != nullptr) {
        result += buffer.data();
    }
    return result;
}

}  // anonymous namespace

BatmanCollector::BatmanCollector(const BatmanConfig& config) : config_(config) {}

bool BatmanCollector::isAvailable() const {
    std::string cmd = config_.batctl_path + " -v 2>/dev/null";
    auto result = executeCommand(cmd, 1000);
    return result.has_value() && !result->empty();
}

std::optional<std::string> BatmanCollector::executeBatctl(const std::string& subcommand) {
    std::string cmd = config_.batctl_path + " meshif " + config_.mesh_iface
                    + " " + subcommand + " 2>&1";
    auto result = executeCommand(cmd, config_.timeout_ms);
    if (result) {
        spdlog::debug("[BatmanCollector] `{} meshif {} {}` => {} bytes: {}",
                      config_.batctl_path, config_.mesh_iface, subcommand,
                      result->size(), result->substr(0, 200));
    } else {
        spdlog::warn("[BatmanCollector] `{} meshif {} {}` => popen failed",
                     config_.batctl_path, config_.mesh_iface, subcommand);
    }
    return result;
}

BatmanTelemetry BatmanCollector::collect() {
    BatmanTelemetry telemetry;
    telemetry.timestamp_ms = currentTimeMs();
    telemetry.mesh_iface = config_.mesh_iface;

    if (config_.collect_originators) {
        telemetry.originators = collectOriginators();
        telemetry.originators_ok = true;
    }
    if (config_.collect_neighbors) {
        telemetry.neighbors = collectNeighbors();
        telemetry.neighbors_ok = true;
    }
    if (config_.collect_trans_global) {
        telemetry.trans_global = collectTransGlobal();
        telemetry.trans_global_ok = true;
    }
    if (config_.collect_trans_local) {
        telemetry.trans_local = collectTransLocal();
        telemetry.trans_local_ok = true;
    }
    return telemetry;
}

std::vector<Originator> BatmanCollector::collectOriginators() {
    auto raw = executeBatctl("oj");
    if (!raw) return {};
    return parseOriginators(*raw);
}

std::vector<Neighbor> BatmanCollector::collectNeighbors() {
    auto raw = executeBatctl("nj");
    if (!raw) return {};
    return parseNeighbors(*raw);
}

std::vector<TransGlobal> BatmanCollector::collectTransGlobal() {
    auto raw = executeBatctl("tgj");
    if (!raw) return {};
    return parseTransGlobal(*raw);
}

std::vector<TransLocal> BatmanCollector::collectTransLocal() {
    auto raw = executeBatctl("tlj");
    if (!raw) return {};
    return parseTransLocal(*raw);
}

std::vector<Originator> BatmanCollector::parseOriginators(const std::string& raw) {
    try {
        auto j = nlohmann::json::parse(raw, nullptr, false);
        if (!j.is_array()) return {};

        std::vector<Originator> result;
        for (const auto& item : j) {
            Originator o;
            o.orig_address   = item.value("orig_address", "");
            o.neigh_address  = item.value("neigh_address", "");
            o.hard_ifname    = item.value("hard_ifname", "");
            o.hard_ifindex   = item.value("hard_ifindex", 0u);
            o.last_seen_msecs = item.value("last_seen_msecs", 0u);
            o.tq             = item.value("tq", static_cast<uint8_t>(0));
            o.throughput     = item.value("throughput", 0u);
            o.best           = item.value("best", false);
            if (!o.orig_address.empty()) result.push_back(std::move(o));
        }
        return result;
    } catch (const std::exception& e) {
        spdlog::error("[BatmanCollector] parseOriginators error: {}", e.what());
        return {};
    }
}

std::vector<Neighbor> BatmanCollector::parseNeighbors(const std::string& raw) {
    try {
        auto j = nlohmann::json::parse(raw, nullptr, false);
        if (!j.is_array()) return {};

        std::vector<Neighbor> result;
        for (const auto& item : j) {
            Neighbor n;
            n.neigh_address  = item.value("neigh_address", "");
            n.hard_ifname    = item.value("hard_ifname", "");
            n.hard_ifindex   = item.value("hard_ifindex", 0u);
            n.last_seen_msecs = item.value("last_seen_msecs", 0u);
            n.throughput     = item.value("throughput", 0u);
            if (!n.neigh_address.empty()) result.push_back(std::move(n));
        }
        return result;
    } catch (const std::exception& e) {
        spdlog::error("[BatmanCollector] parseNeighbors error: {}", e.what());
        return {};
    }
}

std::vector<TransGlobal> BatmanCollector::parseTransGlobal(const std::string& raw) {
    try {
        auto j = nlohmann::json::parse(raw, nullptr, false);
        if (!j.is_array()) return {};

        std::vector<TransGlobal> result;
        for (const auto& item : j) {
            TransGlobal tg;
            tg.tt_address    = item.value("tt_address", "");
            tg.orig_address  = item.value("orig_address", "");
            tg.tt_vid        = static_cast<uint16_t>(item.value("tt_vid", 0));
            tg.tt_ttvn       = item.value("tt_ttvn", static_cast<uint8_t>(0));
            tg.tt_last_ttvn  = item.value("tt_last_ttvn", static_cast<uint8_t>(0));
            tg.tt_crc32      = item.value("tt_crc32", 0u);
            if (item.contains("tt_flags") && item["tt_flags"].is_object()) {
                tg.tt_flags  = item["tt_flags"].value("raw", 0u);
            } else {
                tg.tt_flags  = item.value("tt_flags", 0u);
            }
            tg.best          = item.value("best", false);
            if (!tg.tt_address.empty()) result.push_back(std::move(tg));
        }
        return result;
    } catch (const std::exception& e) {
        spdlog::error("[BatmanCollector] parseTransGlobal error: {}", e.what());
        return {};
    }
}

std::vector<TransLocal> BatmanCollector::parseTransLocal(const std::string& raw) {
    try {
        auto j = nlohmann::json::parse(raw, nullptr, false);
        if (!j.is_array()) return {};

        std::vector<TransLocal> result;
        for (const auto& item : j) {
            TransLocal tl;
            tl.tt_address = item.value("tt_address", "");
            tl.tt_vid     = static_cast<uint16_t>(item.value("tt_vid", 0));
            tl.tt_crc32   = item.value("tt_crc32", 0u);
            if (item.contains("tt_flags") && item["tt_flags"].is_object()) {
                tl.tt_flags = item["tt_flags"].value("raw", 0u);
            } else {
                tl.tt_flags = item.value("tt_flags", 0u);
            }
            if (!tl.tt_address.empty()) result.push_back(std::move(tl));
        }
        return result;
    } catch (const std::exception& e) {
        spdlog::error("[BatmanCollector] parseTransLocal error: {}", e.what());
        return {};
    }
}

std::string BatmanCollector::toJson(const BatmanTelemetry& t) {
    nlohmann::json j;
    j["timestamp_ms"] = t.timestamp_ms;
    j["mesh_iface"]   = t.mesh_iface;

    // Originators
    j["originators"] = nlohmann::json::array();
    for (const auto& o : t.originators) {
        j["originators"].push_back({
            {"orig_address",   o.orig_address},
            {"neigh_address",  o.neigh_address},
            {"hard_ifname",    o.hard_ifname},
            {"hard_ifindex",   o.hard_ifindex},
            {"last_seen_msecs", o.last_seen_msecs},
            {"tq",             o.tq},
            {"throughput",     o.throughput},
            {"best",           o.best}
        });
    }

    // Neighbors
    j["neighbors"] = nlohmann::json::array();
    for (const auto& n : t.neighbors) {
        j["neighbors"].push_back({
            {"neigh_address",  n.neigh_address},
            {"hard_ifname",    n.hard_ifname},
            {"hard_ifindex",   n.hard_ifindex},
            {"last_seen_msecs", n.last_seen_msecs},
            {"throughput",     n.throughput}
        });
    }

    // Translation table global
    j["trans_global"] = nlohmann::json::array();
    for (const auto& tg : t.trans_global) {
        j["trans_global"].push_back({
            {"tt_address",    tg.tt_address},
            {"orig_address",  tg.orig_address},
            {"tt_vid",        tg.tt_vid},
            {"tt_ttvn",       tg.tt_ttvn},
            {"tt_last_ttvn",  tg.tt_last_ttvn},
            {"tt_crc32",      tg.tt_crc32},
            {"tt_flags",      tg.tt_flags},
            {"best",          tg.best}
        });
    }

    // Translation table local
    j["trans_local"] = nlohmann::json::array();
    for (const auto& tl : t.trans_local) {
        j["trans_local"].push_back({
            {"tt_address",  tl.tt_address},
            {"tt_vid",      tl.tt_vid},
            {"tt_crc32",    tl.tt_crc32},
            {"tt_flags",    tl.tt_flags}
        });
    }

    // Status flags
    j["originators_ok"]  = t.originators_ok;
    j["neighbors_ok"]    = t.neighbors_ok;
    j["trans_global_ok"] = t.trans_global_ok;
    j["trans_local_ok"]  = t.trans_local_ok;

    if (!t.error_message.empty()) {
        j["error_message"] = t.error_message;
    }

    return j.dump();
}

}  // namespace sdr
