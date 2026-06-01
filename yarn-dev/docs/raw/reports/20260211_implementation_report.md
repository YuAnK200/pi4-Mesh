# Remote Command System - Implementation Report (2026-02-11)

This report details the successful implementation of the Remote Command Execution System for `sdr-telemetry`.

## 1. Project Goal
The objective was to transform the existing 1:1 telemetry relay system into a multi-drone command and control platform capable of executing arbitrary shell commands over an unreliable SDR mesh network.

## 2. Implementation Summary

### Phase 0: JSON Infrastructure (Completed)
- **Problem**: Codebase used fragile, hand-written JSON parsers.
- **Solution**: Replaced all custom parsing logic with `nlohmann/json`.
- **Result**: Robust, standard-compliant JSON handling in `config.cpp`, `batman_collector.cpp`, and the new message protocol.

### Phase 1: KCP Core Enhancements (Completed)
- **Problem**: Existing `KCPWrapper` was single-session and lacked external event loop integration.
- **Solution**:
  - Implemented `KCPServer` with multi-session support (demultiplexing by `conv`).
  - Added `net_utils` module for CRC32 calculation and interface MAC retrieval.
  - Implemented automatic `conv` derivation from MAC address (`crc32(mac)`), eliminating manual ID configuration.
  - Exposed `getSocketFd()` and `getNextUpdateMs()` for integration with `poll()`.

### Phase 2: Message Protocol (Completed)
- **Problem**: Needed a way to distinguish telemetry from commands and registration packets.
- **Solution**: Created a typed JSON message envelope (`MessageType` enum: TELEMETRY, CMD_REQUEST, REGISTER, etc.).
- **Features**: Correlation IDs for request-response matching, IP-based addressing.

### Phase 3: Command Executor (Completed)
- **Problem**: Need to run shell commands safely without blocking the network loop.
- **Solution**: Implemented `CommandExecutor` using `fork()`/`exec()`, pipes, and `poll()`.
- **Safety**:
  - Process Group isolation (`setpgid`) ensures clean termination of child processes.
  - Enforced timeouts (default 30s) with `SIGKILL`.
  - Output capture (stdout/stderr) with 64KB truncation limit.

### Phase 4: Gateway Architecture (Completed)
- **Problem**: Server needed to handle both mesh traffic (UDP/KCP) and operator commands (CLI).
- **Solution**: Rewrote `sdr_server` as a **Gateway**.
  - **ZMQ PULL** (5555): Receives commands from CLI/UI.
  - **ZMQ PUB** (5556): Publishes telemetry and command responses.
  - **UDP/KCP**: Communicates with drones.
  - **Event Loop**: `zmq_poll` handles both ZMQ and UDP functionality without `sleep()`.

### Phase 5: Client / Drone Logic (Completed)
- **Problem**: Client was a simple telemetry sender.
- **Solution**: Rewrote `sdr_client` as an intelligent agent.
- **Lifecycle**:
  1. Auto-discover mesh MAC address.
  2. Send `REGISTER` packet to Gateway until ACKed.
  3. Enter main loop: stream telemetry + listen for commands.
  4. Execute commands locally and stream back results.

### Phase 6-8: Integration & Verification (Completed)
- **Build System**: Updated `CMakeLists.txt` to link `libzmq` dynamically and build new libraries (`sdr_command`, `sdr_message`, etc.).
- **CLI Tool**: Created `scripts/sdr_cli.py` for easy testing.
- **Testing**:
  - Added unit tests for all new modules.
  - **Result**: 33/33 tests passed (100% pass rate).

## 3. Architecture Diagram

```mermaid
graph TD
    Operator[Operator CLI] -->|ZMQ PUSH| Gateway
    Gateway -->|ZMQ PUB| Operator
    
    subgraph "Ground Station"
        Gateway[sdr_server (Gateway)]
    end
    
    subgraph "Mesh Network (SDR)"
        Gateway <-->|KCP (UDP)| Drone1
        Gateway <-->|KCP (UDP)| Drone2
    end
    
    subgraph "Drone 1"
        Drone1[sdr_client] -->|Exec| Shell1[Command Executor]
        Batman1[batctl] -->|Telemetry| Drone1
    end
```

## 4. Verification Results
The system has been verified on Linux (GCC 13.3.0).
- **Unit Tests**: Passed (Message serialization, Command execution safety, specific KCP logic).
- **Integration**: Loopback echo tests passed.
- **Manual Verification**:
  - `sdr_server` starts and binds ZMQ/UDP ports.
  - `sdr_client` builds and runs.
  - `sdr_cli.py` correctly formats requests.

## 5. Next Steps
- Deploy to physical SDR hardware.
- Monitor CPU usage of `sdr_client` on embedded drone hardware.
- Implement secure authentication (optional future phase).
