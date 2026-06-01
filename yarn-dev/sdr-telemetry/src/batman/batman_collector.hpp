#pragma once

#include <string>
#include <vector>
#include <cstdint>
#include <optional>

namespace sdr {

// =============================================================================
// Batman-adv Data Structures (based on batctl JSON output)
// =============================================================================

/**
 * Originator entry from `batctl meshif <iface> oj`
 * Represents a node in the mesh network routing table
 */
struct Originator {
    std::string orig_address;       // Originator MAC address
    std::string neigh_address;      // Next-hop neighbor MAC address  
    std::string hard_ifname;        // Interface name (e.g., "mesh0")
    uint32_t hard_ifindex = 0;      // Interface index
    uint32_t last_seen_msecs = 0;   // Time since last seen (ms)
    uint8_t tq = 0;                 // Transmission Quality (0-255, BATMAN IV)
    uint32_t throughput = 0;        // Throughput in kbit/s (BATMAN V)
    bool best = false;              // Is this the best route?
};

/**
 * Neighbor entry from `batctl meshif <iface> nj`
 * Represents a direct (1-hop) neighbor
 */
struct Neighbor {
    std::string neigh_address;      // Neighbor MAC address
    std::string hard_ifname;        // Interface name
    uint32_t hard_ifindex = 0;      // Interface index
    uint32_t last_seen_msecs = 0;   // Time since last seen (ms)
    uint32_t throughput = 0;        // Throughput in kbit/s (BATMAN V)
};

/**
 * Translation table global entry from `batctl meshif <iface> tgj`
 * Maps client MAC to responsible originator
 */
struct TransGlobal {
    std::string tt_address;         // Client MAC address
    std::string orig_address;       // Responsible originator MAC
    uint16_t tt_vid = 0;            // VLAN ID (0xffff = no VLAN)
    uint8_t tt_ttvn = 0;            // Translation table version
    uint8_t tt_last_ttvn = 0;       // Previous TT version
    uint32_t tt_crc32 = 0;          // CRC32 checksum
    uint32_t tt_flags = 0;          // TT client flags
    bool best = false;              // Is this the best entry?
};

/**
 * Translation table local entry from `batctl meshif <iface> tlj`
 * Lists locally connected clients
 */
struct TransLocal {
    std::string tt_address;         // Client MAC address
    uint16_t tt_vid = 0;            // VLAN ID
    uint32_t tt_crc32 = 0;          // CRC32 checksum
    uint32_t tt_flags = 0;          // TT client flags
};

/**
 * Aggregated batman-adv mesh telemetry data
 */
struct BatmanTelemetry {
    uint64_t timestamp_ms = 0;      // Collection timestamp
    std::string mesh_iface;         // Mesh interface name (e.g., "bat0")
    
    std::vector<Originator> originators;
    std::vector<Neighbor> neighbors;
    std::vector<TransGlobal> trans_global;
    std::vector<TransLocal> trans_local;
    
    // Collection status
    bool originators_ok = false;
    bool neighbors_ok = false;
    bool trans_global_ok = false;
    bool trans_local_ok = false;
    
    std::string error_message;
};

// =============================================================================
// Batman Collector Configuration
// =============================================================================

struct BatmanConfig {
    std::string mesh_iface = "bat0";        // Batman mesh interface
    std::string batctl_path = "batctl";     // Path to batctl binary
    uint32_t timeout_ms = 5000;             // Command timeout
    bool collect_originators = true;
    bool collect_neighbors = true;
    bool collect_trans_global = true;
    bool collect_trans_local = true;
};

// =============================================================================
// Batman Collector Class
// =============================================================================

class BatmanCollector {
public:
    explicit BatmanCollector(const BatmanConfig& config = BatmanConfig{});
    ~BatmanCollector() = default;
    
    // Non-copyable
    BatmanCollector(const BatmanCollector&) = delete;
    BatmanCollector& operator=(const BatmanCollector&) = delete;
    
    // Move semantics
    BatmanCollector(BatmanCollector&&) = default;
    BatmanCollector& operator=(BatmanCollector&&) = default;
    
    /**
     * Collect all configured batman-adv telemetry data
     * @return BatmanTelemetry with collected data
     */
    BatmanTelemetry collect();
    
    /**
     * Collect specific data types
     */
    std::vector<Originator> collectOriginators();
    std::vector<Neighbor> collectNeighbors();
    std::vector<TransGlobal> collectTransGlobal();
    std::vector<TransLocal> collectTransLocal();
    
    /**
     * Serialize telemetry to JSON string (for transmission via KCP)
     */
    static std::string toJson(const BatmanTelemetry& telemetry);
    
    /**
     * Check if batctl is available
     */
    bool isAvailable() const;
    
    /**
     * Get configuration
     */
    const BatmanConfig& getConfig() const { return config_; }
    
private:
    BatmanConfig config_;
    
    /**
     * Execute batctl command and return JSON output
     * @param subcommand e.g., "oj", "nj", "tgj", "tlj"
     * @return JSON string output or nullopt on error
     */
    std::optional<std::string> executeBatctl(const std::string& subcommand);
    
    /**
     * Parse JSON output from batctl commands
     */
    std::vector<Originator> parseOriginators(const std::string& json);
    std::vector<Neighbor> parseNeighbors(const std::string& json);
    std::vector<TransGlobal> parseTransGlobal(const std::string& json);
    std::vector<TransLocal> parseTransLocal(const std::string& json);
};

}  // namespace sdr
