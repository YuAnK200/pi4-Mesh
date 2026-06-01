# Software Design Specification (SDS)
## Project: SDR Mesh Network (fy115_mesh)
**Version:** 0.1 (Draft)
**Date:** 2026-01-29

---

## 1. Introduction

### 1.1 Purpose
The Software Design Specification (SDS) details the implementation strategy for the **SDR Mesh Network**. It translates the requirements from the SRS into specific software structures, interfaces, and algorithms. This document serves as the blueprint for developers implementing the `mesh_mac` driver and the User Space Management Application.

### 1.2 Scope
The design covers:
*   **Kernel Space**: `mesh_mac` driver architecture, Netlink interface definition, and SoftIRQ data path.
*   **User Space**: Management Application (`mesh_svc`) architecture, Batman-adv integration, and BMS communication.
*   **Interfaces**: Netlink attributes, hardware register maps (logical), and air interface frame formats.

---

## 2. System Architecture Design

### 2.1 High-Level Architecture
The system follows a strict **Split MAC** design with a clear Kernel/User boundary.

```mermaid
graph TD
    subgraph UserSpace["User Space (Control Plane)"]
        BMS_Agent["BMS Agent / Mgmt App"]
        Bat_Ctrl["Batman-adv Control (batctl)"]
    end

    subgraph KernelSpace["Kernel Space (Data Path)"]
        Bat_Mod["Batman-adv Module"]
        MacSec_Mod["MACsec Module"]
        Mesh_Drv["High MAC Driver (mesh_mac)"]
    end

    subgraph Hardware["Hardware"]
        FPGA["SDR PHY / Low MAC"]
    end

    BMS_Agent <-->|"Netlink (Genetlink)"| Mesh_Drv
    BMS_Agent <-->|"Netlink (Genetlink)"| Bat_Mod
    Bat_Mod <-->|net_device| MacSec_Mod
    MacSec_Mod <-->|net_device| Mesh_Drv
    Mesh_Drv <-->|DMA / Regs| FPGA
```

### 2.2 Component Decompostion

#### 2.2.1 Management Application (`mesh_svc`)
*   **Responsibility**: Orchestrates the mesh node.
*   **Modules**:
    *   **TopologyMonitor**: Periodically fetches `batman-adv` originators.
    *   **HealthCheck**: Monitors RSSI/Throughput from `mesh_mac` via Netlink.
    *   **ConfigManager**: Persists settings (IP, Role, Freq) to `/etc/mesh/config.json`.
    *   **AlarmDispatcher**: Pushes events to the external BMS.

#### 2.2.2 High MAC Driver (`mesh_mac`)
*   **Responsibility**: Links standard Linux Networking with Custom SDR Hardware.
*   **Sub-components**:
    *   **Netlink Server**: Handles `FY115_MESH_CTRL` commands from User Space.
    *   **LAA Mapper**: Maintains the lookup table for `Ethernet MAC <-> Short ID`.
    *   **Tx Path (`ndo_start_xmit`)**: Encapsulates frames with Vendor Headers.
    *   **Rx Path (`rx_handler`)**: Decapsulates Vendor Headers, restores Ethernet Headers.

---

## 3. Detailed Component Design

### 3.1 Data Structures (Kernel)

#### 3.1.1 Main Device Structure
```c
struct sdr_mesh_dev {
    struct net_device *netdev;
    struct device *dev;

    // Low MAC Hardware Interface
    void __iomem *mmio_base;
    int irq;

    // LAA Mapping
    struct hashtable *mac_map; // Hash: ShortID -> EthMAC

    // Statistics
    struct sdr_mesh_stats stats;

    // Configuration
    u32 frequency;
    u8 tx_power;
    bool role_gateway;
};
```

#### 3.1.2 Vendor Frame Header (Air Interface)
```c
struct vendor_header {
    __le16 dst_id;   // Destination Short ID
    __le16 src_id;   // Source Short ID
    u8 type;         // Frame Type (Data, ACK, Beacon)
    u8 seq_num;      // Sequence Number
    __le16 payload_len;
} __packed;
```

### 3.2 Netlink Interface Design (`FY115_MESH_CTRL`)

#### 3.2.1 Commands
| Command ID | Name | Direction | Description |
| :--- | :--- | :--- | :--- |
| 1 | `MESH_CMD_SET_CONFIG` | User->Kernel | Set Freq, Power, Role |
| 2 | `MESH_CMD_GET_CONFIG` | User<->Kernel | Get current config |
| 3 | `MESH_CMD_GET_STATS` | User<->Kernel | Get RSSI, Throughput, Temp |
| 4 | `MESH_CMD_EVENT` | Kernel->User | Async Hardware Failure / High Temp |

#### 3.2.2 Attributes
| Attribute ID | Name | Type | Description |
| :--- | :--- | :--- | :--- |
| 1 | `MESH_ATTR_FREQ` | U32 | Center Frequency in Hz |
| 2 | `MESH_ATTR_TX_POWER` | U8 | Tx Power in dBm |
| 3 | `MESH_ATTR_ROLE` | U8 | 0=Follower, 1=Leader |
| 4 | `MESH_ATTR_RSSI` | S32 | Average RSSI in dBm |
| 5 | `MESH_ATTR_TEMP` | U32 | SDR Temperature in milli-Celsius |

---

## 4. Requirements Traceability Matrix

This matrix maps the Functional Requirements (FR) from the SRS to the Design Components (DC) in the SDS.

| SRS ID | Requirement Description | SDS Component / Section | Design verification |
| :--- | :--- | :--- | :--- |
| **FR-TOP-01** | Discover neighbors | Batman-adv (OGM) + Mgmt App (TopologyMonitor) | Verify `batctl o` output and App JSON |
| **FR-TOP-02** | Link Quality (TQ) | Batman-adv (ELP/OGM) | Verify TQ values in Netlink dump |
| **FR-TOP-03** | API Topology JSON | Mgmt App (TopologyMonitor) -> BMS API | Verify JSON output format |
| **FR-TOP-04** | GPS Reporting | Mgmt App (GPS Reader) -> BMS API | Verify GPS coordinates in API |
| **FR-ROLE-01** | Leader Role | `batman-adv` Gateway Mode (Server) | Verify `batctl gw_mode` = server |
| **FR-ROLE-02** | Follower Role | `batman-adv` Gateway Mode (Client) | Verify `batctl gw_mode` = client |
| **FR-ROLE-03** | Persistent Role | Mgmt App (ConfigManager) | Verify settings survive reboot |
| **FR-IP-01** | Static IP | Systemd-networkd / `/etc/network` | Verify `ip addr` matches config |
| **FR-IP-02** | Dynamic IP | DHCP Client (`dhclient`/`udhcpc`) | Verify IP assignment from Leader |
| **FR-RTE-01** | Multi-hop Routing | Batman-adv Data Path | Ping non-adjacent node |
| **FR-RTE-02** | Best Path Selection | Batman-adv Metric (TQ) | Check traceroute path vs TQ |
| **FR-RTE-03** | Multi-path Failover | Batman-adv Alternate Routes | Kill primary link, verify ping continuity |
| **FR-PERF-01** | RSSI Collection | `mesh_mac` Driver (Rx Path) -> Netlink | Verify `MESH_ATTR_RSSI` update |
| **FR-PERF-02** | Throughput Stats | `mesh_mac` Driver (`net_device_stats`) | Verify `ip -s link show` |
| **FR-PERF-03** | Historical Data | Mgmt App (Database/Log) | Check history log files |
| **FR-PERF-04** | Threshold Alerts | Mgmt App (HealthCheck) | Simulate low RSSI, check alarm |
| **FR-FLT-01** | Performance Alarms | Mgmt App (AlarmDispatcher) | Trigger threshold, verify BMS msg |
| **FR-FLT-02** | Device Failure | Driver (`MESH_CMD_EVENT`) -> App | Simulate HW error, check App log |
| **FR-FLT-03** | Queryable Alarms | Mgmt App API | Curl the alarm endpoint |
| **FR-AUTO-01** | Auto-Init | Systemd Service (`mesh-init.service`) | Reboot, check service status |
| **FR-AUTO-02** | Auto-Healing | Batman-adv Protocol | Move node, verify route update |
| **FR-PHY-01** | Set Freq/Power | Driver (`MESH_CMD_SET_CONFIG`) | Verify register write via logs |
| **FR-PHY-02** | Freq Hopping | Driver Logic / FPGA triggered | Verify hopping pattern (spectrum) |
| **FR-PHY-03** | Random Backoff | Vendor Low MAC Feature | Enable via Driver, verify throughput |
| **FR-PHY-04** | RTS/CTS | Vendor Low MAC Feature | Enable via Driver, verify packet sequence |
| **FR-PHY-05** | Channel Status | Driver (`MESH_CMD_GET_STATS`) | Read Idle/Busy duty cycle |

---

## 5. Security Design

### 5.1 Encryption Flow
1.  **Ingress (User -> Net)**:
    *   App sends Cleartext UDP/TCP.
    *   Kernel routes to `macsec0`.
    *   **MACsec Module**: Encrypts Payload, adds SecTag. Uses `mesh0` as lower dev.
    *   `mesh_mac`: Maps Dest MAC to Short ID, adds Vendor Header.
    *   Air Interface: `[Vendor Hdr][Ethernet Hdr (Clear)][SecTag][Encrypted Payload][ICV]`

2.  **Egress (Net -> User)**:
    *   `mesh_mac`: Strips Vendor Header, restores Ethernet Header.
    *   Passes `skb` to `macsec0` receive handler.
    *   **MACsec Module**: Validates ICV, Decrypts Payload.
    *   Passes Cleartext `skb` to IP stack.

---

## 6. Deployment View
*   **Method**: Debian Packages (`.deb`).
*   **Artifacts**:
    *   `sdr-mesh-driver-dkms`: Kernel module source.
    *   `sdr-mesh-utils`: Management App and systemd units.
    *   `batman-adv`: Upstream module (or backports).
