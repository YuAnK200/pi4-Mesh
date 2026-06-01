# Remote Command System - User Manual

This manual describes how to build, configure, and operate the SDR Remote Command System.

## 1. System Requirements

- **OS**: Linux (tested on Ubuntu/Debian)
- **Compiler**: GCC or Clang with C++17 support
- **Dependencies**:
  - `cmake` (3.14+)
  - `libzmq3-dev` (ZeroMQ development headers/libs)
  - `nlohmann-json3-dev` (or provided in `third_party/`)
  - `python3` + `pyzmq` (for CLI tool)

## 2. Compiling the Project

1.  **Install Dependencies** (Ubuntu/Debian):
    ```bash
    sudo apt-get update
    sudo apt-get install cmake build-essential libzmq3-dev python3-pip
    pip3 install pyzmq
    ```

2.  **Build**:
    ```bash
    cd sdr-telemetry
    mkdir build && cd build
    cmake .. -DBUILD_TESTING=OFF  # Set ON to build tests
    make -j$(nproc)
    ```

    Binaries will be created in `build/bin/`:
    - `sdr_server` (Gateway)
    - `sdr_client` (Drone Agent)

## 3. Configuration

### Server (Gateway) Configuration
Edit `configs/server.json`:

```json
{
  "server": {
    "bind_ip": "0.0.0.0",
    "bind_port": 12345
  },
  "zmq": {
    "pull_endpoint": "tcp://127.0.0.1:5555",
    "pub_endpoint": "tcp://127.0.0.1:5556"
  },
  "kcp": {
    "mtu": 1200,
    "interval_ms": 10
  }
}
```

### Client (Drone) Configuration
Edit `configs/client.json`:

```json
{
  "client": {
    "server_ip": "192.168.1.100",  // IP of the Gateway
    "server_port": 12345,
    "drone_id": "drone-01",        // Unique text ID
    "mesh_interface": "bat0",      // Network interface to derive ID from
    "send_interval_ms": 1000       // Telemetry rate
  },
  "kcp": {
    "mtu": 1200
  }
}
```

## 4. Running the System

### Step 1: Start the Gateway
Run this on your Ground Station / Controller.

```bash
./bin/sdr_server -c ../configs/server.json
```
*Output should show:* `[Gateway] Listening on port 12345`

### Step 2: Start the Client
Run this on the Drone.

```bash
./bin/sdr_client -c ../configs/client.json
```
*Output should show:*
```
[Client] Connected to...
[Client] Sending REGISTER...
[Client] Registered OK — ready to stream
```

### Step 3: Send Commands (CLI)
Use the Python CLI tool from the Ground Station to send commands.

**Syntax**:
```bash
python3 scripts/sdr_cli.py --target <DRONE_IP> --command "<COMMAND>"
```

**Examples**:

1.  **Check network config**:
    ```bash
    python3 scripts/sdr_cli.py --target 10.0.0.101 --command "ip addr show bat0"
    ```

2.  **Listing files**:
    ```bash
    python3 scripts/sdr_cli.py --target 10.0.0.101 --command "ls -lh /var/log"
    ```

3.  **Command with timeout (5s)**:
    ```bash
    python3 scripts/sdr_cli.py --target 10.0.0.101 --command "sleep 10" --timeout 5000
    ```
    *This should return a TIMEOUT error.*

## 5. Role Management (Leader/Follower)

Drones in the mesh network can be assigned a **Leader** or **Follower** role. Leaders act as batman-adv gateways (`gw_mode server`), Followers as clients (`gw_mode client`).

### Setting Role via UI

1. Open the **Management** page (`http://<gateway>:4200/manage`)
2. Switch to the **Role Configuration** tab
3. Click **Leader** or **Follower** for a specific drone
4. Wait for the response to confirm success (exit_code=0)

### Setting Role via WebSocket API

Connect to `ws://<backend>:8765/ws/cmd` and send:

```json
{
  "action": "set_role",
  "target": "10.0.0.101",
  "role": "leader"
}
```

| Field | Type | Required | Values |
|-------|------|----------|--------|
| `action` | string | ✅ | `"set_role"` |
| `target` | string | ✅ | Drone bat0 IP |
| `role` | string | ✅ | `"leader"` or `"follower"` |

**Response (acknowledgment):**
```json
{"status": "sent", "id": "a1b2c3d4-...", "target": "10.0.0.101"}
```

**Response (completion from drone):**
```json
{"status": "completed", "id": "a1b2c3d4-...", "exit_code": 0, "stdout": "server", "stderr": "", "timed_out": false, "duration_ms": 45}
```

### Client Config Persistence

The assigned role is persisted to the client config JSON file (e.g., `configs/client.json`):

```json
{
  "client": {
    "server_ip": "192.168.1.100",
    "drone_id": "drone-01",
    "role": "leader"
  }
}
```

On restart, `sdr_client` automatically applies the persisted role via `batctl gw_mode`.

### Verifying Role

```bash
# On the drone
batctl meshif bat0 gw_mode
# Expected: "server" (leader) or "client" (follower)
```

Or use remote command:
```bash
python3 scripts/sdr_cli.py --target 10.0.0.101 --command "batctl meshif bat0 gw_mode"
```

## 6. Troubleshooting

- **"Dependencies not found" during cmake**:
  Ensure `libzmq3-dev` is installed. If using a custom path, run:
  `cmake .. -DCMAKE_PREFIX_PATH=/path/to/zmq`

- **Client not registering**:
  - Check firewall on Gateway port 12345/UDP.
  - Verify `server_ip` in `client.json` matches the Gateway's mesh IP.
  - Ensure `bat0` or specified `mesh_interface` exists on the drone.

- **CLI Timeout**:
  - Check if the drone IP (`--target`) matches the IP the drone registered with.
  - Check ZMQ ports (5555/5556) are accessible.
