# Software Requirements Specification (SRS)
## Project: SDR Mesh Network (fy115_mesh)
**Version:** 0.1 (Draft)
**Date:** 2026-01-29

---

## 1. Introduction

### 1.1 Purpose
The purpose of this document is to define the software requirements for the **SDR Mesh Network** system. This system aims to provide a robust, self-healing, and secure wireless mesh network for UAV swarms using Software Defined Radio (SDR) technology. This SRS specifies the functional and non-functional requirements for the High MAC software and its integration with the Vendor-provided Low MAC and hardware.

### 1.2 Scope
The software solution implements a **Split MAC architecture**:
*   **High MAC (ITRI Responsibility)**: Handles mesh routing, address mapping (LAA), network management, security (MACsec), and user-space control APIs.
*   **Low MAC (Vendor Responsibility)**: Handles real-time medium access (CSMA/CA), physical transmission, ACK/Retransmission, and hardware control.

The scope includes the kernel-level `mesh_mac` driver, the integration of `batman-adv` routing protocol, the MACsec security layer, and the User Space Management Application.

### 1.3 Definitions, Acronyms, and Abbreviations
*   **SDR**: Software Defined Radio
*   **SRS**: Software Requirements Specification
*   **UAV**: Unmanned Aerial Vehicle
*   **LAA**: Locally Administered Address
*   **MACsec**: Media Access Control Security (IEEE 802.1AE)
*   **CSMA/CA**: Carrier Sense Multiple Access with Collision Avoidance
*   **BMS**: Battlefield Management System
*   **L2**: Layer 2 (Data Link Layer)
*   **TQ**: Transmit Quality

### 1.4 References
1.  `docs/20260129_project_consolidation_brief.md`: Project Mission Brief
2.  `docs/20260116_sdr_requirement.md`: Contract Requirements (Source of Truth)
3.  `docs/20260121_high_mac_architecture.md`: High MAC Architecture Specification
4.  `docs/20260128_netlink_app_plan.md`: Control Plane Design

### 1.5 System Architecture
The following diagram illustrates the relationship between the external actors (Operator, BMS) and the internal software stack within a Mesh Node.

```mermaid
graph TD
    subgraph External["External Environment"]
        User((Operator))
        BMS[Battlefield Mgmt System]
    end

    subgraph Node["UAV Mesh Node (Linux)"]
        subgraph UserSpace["User Space"]
            MgmtApp[Management App]
        end

        subgraph KernelSpace["Kernel Space"]
            Batman[batman-adv Routing]
            MacSec[MACsec Encryption]
            HighMAC[mesh_mac Driver]
        end

        subgraph Hardware["Hardware"]
            LowMAC[Vendor Low MAC / FPGA]
        end
    end

    User -->|View/Control| BMS
    BMS <-->|API/Telemetry| MgmtApp
    MgmtApp <-->|"Netlink (Genetlink)"| Batman
    MgmtApp <-->|"Netlink (FY115_CTRL)"| HighMAC
    Batman <-->|Frame Flow| MacSec
    MacSec <-->|Frame Flow| HighMAC
    HighMAC <-->|SoftIRQ / DMA| LowMAC
```

---

## 2. Overall Description

### 2.1 Product Perspective
This system operates as the communication backbone for a swarm of UAVs. Ideally, it interfaces with an external Battlefield Management System (BMS) for monitoring and control. The software runs on an embedded Linux environment within the UAV's flight computer or communication payload.

**System Architecture Stack:**
1.  **Application Layer**: BMS / UDP Data / Management App
2.  **Network Layer**: IP (IPv4)
3.  **Routing Layer**: Batman-adv (`bat0`)
4.  **Security Layer**: MACsec (`macsec0`)
5.  **Link Layer (High MAC)**: `mesh_mac` (`mesh0`) - *SoftIRQ Context*
6.  **Physical/Link Layer (Low MAC)**: Vendor Driver / FPGA - *HardIRQ/Process Context*

### 2.2 Actors and Roles
Based on the architecture, we define the following primary actors:

1.  **Operator (Human)**:
    *   **Role**: Mission commander watching the mesh status.
    *   **Interaction**: Interacts with the **BMS GUI**, not directly with the nodes.
    *   **Goal**: Ensure network connectivity and monitor link health.

2.  **Battlefield Management System (BMS)**:
    *   **Role**: External system (Machine).
    *   **Interaction**: Sends API requests (JSON/Netlink over UDP) to the Mesh Node's **Management App**.
    *   **Goal**: Gateway configuration, topology visualization, alarm processing.

3.  **Mesh Node (System Internal)**:
    *   **Role**: The UAV communication payload.
    *   **Interaction**: Autonomous operation (Healing, Routing) and responding to BMS.

### 2.3 Use Case View
The following diagram details how the actors interact with the system features.

```mermaid
graph LR
    subgraph External["External Actors"]
        Op((Operator))
        BMS[BMS System]
    end

    subgraph MeshNode["Mesh Node System"]
        UC1(View Topology)
        UC2(Config Role)
        UC3(Monitor Stats)
        UC4(Fault Alarms)
        UC5(Auto Healing)
    end

    Op -->|Uses| BMS
    BMS -->|Polls| UC1
    BMS -->|Sets| UC2
    BMS -->|Polls| UC3
    BMS -.->|Receive| UC4

    style UC5 stroke-dasharray: 5 5
```

#### Detailed Use Cases

**UC-01: Topology Monitoring**
*   **Actor**: BMS
*   **Description**: BMS requests the current list of neighbors and their TQ (Link Quality) metrics.
*   **Preconditions**: Mesh is active.
*   **Postconditions**: BMS renders a graph of the network.

**UC-02: Role Configuration**
*   **Actor**: BMS -> Administrator
*   **Description**: Operator sets a node to "Leader" (Gateway) or "Follower" mode.
*   **System Action**: App configures `batman-adv` gateway settings and persists config.

**UC-03: Fault Alerting**
*   **Actor**: Mesh Node (System) -> BMS
*   **Description**: Hardware detects Low MAC timeout or extreme high temp.
*   **System Action**: Driver sends Netlink multicast -> App receives -> App pushes alarm to BMS.

### 2.4 Operating Environment
*   **OS**: Linux (Embedded)
*   **Hardware**: Custom SDR Platform (Vendor supplied)
*   **Transportation**: Wireless proprietary waveform (handled by Low MAC)

### 2.5 Design and Implementation Constraints
*   **Split MAC Boundary**: Strict separation between High MAC (Routing/Mgmt) and Low MAC (CSMA/ACK) functionality.
*   **Address Mapping**: Must map standard 6-byte Ethernet MAC addresses to 2-byte Short IDs used by the Low MAC.
*   **Security**: Must use standard IEEE 802.1AE MACsec with AES-GCM. Note that the outer Ethernet header (LAA) remains cleartext for routing purposes, while the payload is encrypted.
*   **Context**: Data path must run in atomic context (SoftIRQ) for performance, while control plane operations can use process context (Netlink).

---

## 3. System Features

### 3.1 Topology Management
**Description**: The system shall maintain and visualize the dynamic graph of nodes and link qualities (TQ).
*   **FR-TOP-01**: The system shall discover neighboring nodes automatically.
*   **FR-TOP-02**: The system shall calculate link quality (TQ) for each neighbor.
*   **FR-TOP-03**: The management interface shall provide a JSON/API representation of the full network topology (Nodes + Links).
*   **FR-TOP-04**: The system shall report GPS coordinates of nodes if provided by the SDR hardware.

### 3.2 Role Management
**Description**: Nodes can be assigned specific roles such as Leader (Gateway) or Follower (Wingman).
*   **FR-ROLE-01**: The system shall support "Leader" role configuration (batman-adv Gateway Mode Client/Server).
*   **FR-ROLE-02**: The system shall support "Follower" role configuration.
*   **FR-ROLE-03**: Role configuration must be persistent across reboots.

### 3.3 IP Management
**Description**: Assignment of IP addresses to the mesh interface.
*   **FR-IP-01**: The system shall support Static IP assignment via configuration files.
*   **FR-IP-02**: The system shall support Dynamic IP assignment (e.g., via DHCP or Auto-IP mechanisms if integrated).

### 3.4 Routing Management
**Description**: Layer 2 Mesh Routing using batman-adv.
*   **FR-RTE-01**: The system shall forward L2 frames between non-adjacent nodes (Multi-hop).
*   **FR-RTE-02**: The system shall automatically select best paths based on TQ metrics.
*   **FR-RTE-03**: The system shall support multi-path failover; if a primary path fails, a backup path is used immediately.

### 3.5 Performance Management
**Description**: Monitoring and reporting of network health.
*   **FR-PERF-01**: The system shall collect RSSI (Received Signal Strength Indicator) for all received packets.
*   **FR-PERF-02**: The system shall collect throughput statistics (Tx/Rx bytes, packets, dropped).
*   **FR-PERF-03**: The management application shall maintain historical data of performance metrics.
*   **FR-PERF-04**: The system shall allow setting thresholds for RSSI/Throughput to trigger alerts.

### 3.6 Fault Management
**Description**: Detection and reporting of system anomalies.
*   **FR-FLT-01**: The system shall generate alarms when performance metrics cross user-defined thresholds.
*   **FR-FLT-02**: The system shall detect and report device failures (e.g., Low MAC timeout).
*   **FR-FLT-03**: Alarms must be queryable via the management API.

### 3.7 Auto-Mesh & Healing
**Description**: Zero-touch operation.
*   **FR-AUTO-01**: The system shall automatically initialize the mesh network upon power-up without user intervention.
*   **FR-AUTO-02**: The system shall automatically re-converge routing paths when a node leaves or moves (Self-healing).

### 3.8 PHY & Low MAC Control
**Description**: Control over the radio hardware.
*   **FR-PHY-01**: The system shall provide interfaces to set Frequency (Center Freq) and Tx Power.
*   **FR-PHY-02**: The system shall support Frequency Hopping configuration.
*   **FR-PHY-03**: The system shall allow enabling/disabling CSMA Random Backoff parameters.
*   **FR-PHY-04**: The system shall allow enabling/disabling RTS/CTS mechanism.
*   **FR-PHY-05**: The system shall display real-time Channel Status (Idle/Busy) if supported by hardware.

---

## 4. Interface Requirements

### 4.1 User Interfaces
*   **CLI**: Standard Linux command line tools (`batctl`, `ip`, `iw`-like custom tool) for experts.
*   **API**: A Netlink-based API for user-space applications (BMS agent).

### 4.2 Hardware Interfaces
*   **SDR Interface**: The High MAC interacts with the Vendor's Low MAC driver via:
    *   **Data Path**: `hard_start_xmit` (Tx) and `rx_handler` (Rx).
    *   **Control Path**: Netlink or ioctl calls to the vendor driver for parameter setting.

### 4.3 Software Interfaces
*   **Batman-adv**: The system integrates with the `batman-adv` kernel module via the standard kernel networking stack (net_device).
*   **MACsec**: The system integrates with the `macsec` kernel module for encryption.

### 4.4 Communications Interfaces
*   **Air Interface Protocol**: Proprietary vendor frame format (2-byte Header + Payload).
*   **LAA Addressing**:
    *   UAA (Global): `02:00:00:00:HH:LL`
    *   Short ID: `HH:LL`

---

## 5. Nonfunctional Requirements

### 5.1 Security
*   **Encryption**: AES-GCM (128-bit or 256-bit) via MACsec.
*   **Integrity**: Packet integrity verification to prevent tampering.
*   **Cleartext Headers**: Outer headers used for routing must remain unencrypted to allow intermediate nodes to forward packets without encryption keys (if utilizing hop-by-hop routing) or simply to bridge the L2 gap. *(Note: MACsec usually encrypts payload but authenticates header; specific implementation may vary based on whether hop-by-hop decryption is used. Design assumes end-to-end or link-local security model compatible with batman-adv).*

### 5.2 Performance
*   **Latency**: The High MAC processing overhead shall be minimized (SoftIRQ context).

### 5.3 Reliability
*   **Recovery Time**: Route convergence time should be minimal (< 3s for typical swarm mobility) dependent on Batman-adv OGM interval settings.
*   **Robustness**: Driver must handle Low MAC resets/crashes gracefully without kernel panic.

### 5.4 Maintainability
*   **Code Style**: Linux Kernel Coding Style.
*   **Modularity**: Clear separation between `mesh_mac` (generic) and vendor-specific glue code.
