#pragma once

#include <string>
#include <cstdint>

namespace sdr {

// Get MAC address of a network interface as string (e.g., "aa:bb:cc:dd:ee:ff")
std::string getInterfaceMAC(const std::string& iface_name);

// Get IP address of a network interface as string (e.g., "10.0.0.101")
std::string getInterfaceIP(const std::string& iface_name);

// CRC32 of raw bytes (standard CRC32 with lookup table)
uint32_t crc32(const void* data, size_t len);

// Derive KCP conv from interface MAC address
// Implementation: crc32(getInterfaceMAC(iface_name).c_str(), 17)
uint32_t deriveConv(const std::string& iface_name);

// Get system hostname
std::string getHostname();

}  // namespace sdr
