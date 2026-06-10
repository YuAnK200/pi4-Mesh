#!/bin/bash
# Deploy script for batman + sdr-telemetry to multiple machines
# Usage: ./deploy_all.sh [command]

# Commands: deploy (default), start, stop, status, cleanup, start_fcs, stop_fcs

set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SOURCE_DIR="${SOURCE_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../" && pwd)}"

# ── Gateway Mesh IP (single source of truth for all ZMQ endpoints) ─────────
# Change this one variable to point all tools at a different leader drone.
GATEWAY_MESH_IP="${GATEWAY_MESH_IP:-192.168.99.15}"
export GATEWAY_MESH_IP

# Machine list: hostname, ssh_ip, batman_ip, wlan_ip, wifi_interface, wifi_bandwidth
declare -a MACHINES=(
#    "drone-10:10.101.129.10:10.0.0.10:192.168.1.10:wlan2:20"
#    "drone-11:10.101.129.11:10.0.0.11:192.168.1.11:wlan2:20"
#    "drone-05:10.101.129.5:10.0.0.5:192.168.1.5:wlan2:20"
#    "drone-15:10.101.129.15:10.0.0.15:192.168.1.15:wlan2:20"
#    "drone-16:10.101.129.16:10.0.0.16:192.168.1.16:wlan2:20"
#    "drone-150:10.101.129.150:10.0.0.150:192.168.1.150:wlan2:80"
#    "drone-151:10.101.129.151:10.0.0.151:192.168.1.151:wlan2:80"
#    "drone-152:10.101.129.152:10.0.0.152:192.168.1.152:wlan2:80"
#    "drone-153:10.101.129.153:10.0.0.153:192.168.1.153:wlan2:80"
#    "drone-154:10.101.129.154:10.0.0.154:192.168.1.154:wlan2:80"
#    "drone-155:10.101.129.155:10.0.0.155:192.168.1.155:wlan2:80"
#    "drone-156:10.101.129.156:10.0.0.156:192.168.1.156:wlan2:80"
#    "drone-157:10.101.129.157:10.0.0.157:192.168.1.157:wlan2:80"
    "drone-15:10.101.129.187:192.168.99.15:192.168.99.15:wlan0:20"
    "drone-19:10.101.129.189:192.168.99.19:192.168.99.19:wlan0:20"
    "drone-20:10.101.129.188:192.168.99.20:192.168.99.20:wlan0:20"
    "drone-21:10.101.129.186:192.168.99.21:192.168.99.13:wlan1:20"
)

SSH_USER="${SDR_SSH_USER:-k200}"
REMOTE_BIN_DIR="/usr/local/bin"
REMOTE_CONFIG_DIR="/etc/sdr-telemetry"
REMOTE_SCRIPT_DIR="/home/${SSH_USER}/scripts"

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

log_info() { echo -e "${GREEN}[INFO]${NC} $1"; }
log_warn() { echo -e "${YELLOW}[WARN]${NC} $1"; }
log_error() { echo -e "${RED}[ERROR]${NC} $1"; }

# SSH command helper
ssh_cmd() {
    ssh -o StrictHostKeyChecking=no -o ConnectTimeout=10 "${SSH_USER}@$1" "$2"
}

# SCP helper
scp_to() {
    scp -o StrictHostKeyChecking=no -o ConnectTimeout=10 "$1" "${SSH_USER}@$2:$3"
}

# Generate batman setup script with custom IP
generate_batman_script() {
    local batman_ip="$1"
    local wlan_ip="$2"
    local interface="${3:-wlan0}"
    local bandwidth="${4:-20}"
    cat << EOF
#!/bin/bash
# Auto-generated batman setup script
# Batman IP: ${batman_ip}
# WLAN IP: ${wlan_ip}
# Bandwidth: ${bandwidth}MHz

set -e

INTERFACE="${interface}"
WLAN_IP="${wlan_ip}"
WLAN_NETMASK="255.255.255.0"
ESSID="PiMeshNet"
CHANNEL="48"
FREQ="5240"
BANDWIDTH="${bandwidth}"
BATMAN_IFACE="bat0"
BATMAN_IP="${batman_ip}"
BATMAN_NETMASK="255.255.255.0"

CLEANUP=false
if [ "\$1" = "cleanup" ]; then
    CLEANUP=true
fi

echo "=== Batman Mesh Point Setup ==="
if \$CLEANUP; then
    echo "Mode: CLEANUP"
else
    echo "Mode: SETUP"
    echo "  Batman IP: \$BATMAN_IP"
    echo "  WLAN IP: \$WLAN_IP"
fi
echo ""

if [[ \$EUID -ne 0 ]]; then
    echo "This script must be run as root (use sudo)"
    exit 1
fi

if \$CLEANUP; then
    echo "Cleaning up batman-adv configuration..."
    ip link set "\$BATMAN_IFACE" down 2>/dev/null || true
    batctl -m "\$BATMAN_IFACE" if del "\$INTERFACE" 2>/dev/null || true
    ip link del "\$BATMAN_IFACE" 2>/dev/null || true
    iw dev "\$INTERFACE" mesh leave 2>/dev/null || true
    ip link set "\$INTERFACE" down 2>/dev/null || true
    rmmod batman-adv 2>/dev/null || true
    echo "✓ Cleanup completed"
    exit 0
fi


    if ! ip link show "\$INTERFACE" &> /dev/null; then
        echo "Error: Interface \$INTERFACE not found"
        exit 1
    fi

    # Stop wpa_supplicant if managing this interface
    echo "Stopping wpa_supplicant on \$INTERFACE..."
    pkill -f "wpa_supplicant.*-i\$INTERFACE" 2>/dev/null || true
    sleep 1

    if ! lsmod | grep -q "batman_adv"; then
        echo "Loading batman-adv module..."
        modprobe batman_adv
    fi

    echo "Bringing down \$INTERFACE..."
    ip link set "\$INTERFACE" down

    echo "Setting regulatory domain to TW..."
    iw reg set TW 2>/dev/null || true
    sleep 1

    echo "Setting mesh point mode on 5GHz..."
    if ! iw dev "\$INTERFACE" set type ibss 2>/dev/null; then
        echo "Error: Failed to set \$INTERFACE to Mesh Point mode"
        echo "Possible reasons:"
        echo "  - Interface is busy (wpa_supplicant still running?)"
        echo "  - Hardware/driver doesn't support mesh point"
        exit 1
    fi

    echo "Bringing up \$INTERFACE..."
    ip link set "\$INTERFACE" up

    echo "Joining IBSS network..."
    # Build IBSS join command with bandwidth (interface is in ibss/ad-hoc mode)
    IBSS_JOIN_CMD="iw dev \$INTERFACE ibss join \$ESSID \$FREQ"
    case "\$BANDWIDTH" in
        20)  IBSS_JOIN_CMD="\$IBSS_JOIN_CMD HT20"
            ;;
        40)  IBSS_JOIN_CMD="\$IBSS_JOIN_CMD HT40+"
            ;;
        80)  IBSS_JOIN_CMD="\$IBSS_JOIN_CMD 80MHz"
            ;;
        *)   echo "Warning: Unknown bandwidth \$BANDWIDTH, using HT20 default"
             IBSS_JOIN_CMD="\$IBSS_JOIN_CMD HT20"
            ;;
    esac
    if ! \$IBSS_JOIN_CMD 2>/dev/null; then
        echo "Error: Failed to join IBSS on \$FREQ MHz with \${BANDWIDTH}MHz bandwidth"
        exit 1
    fi
    sleep 1

echo "Configuring \$INTERFACE IP address..."
ip addr add "\$WLAN_IP/\$WLAN_NETMASK" dev "\$INTERFACE" 2>/dev/null || true

if ! ip link show "\$BATMAN_IFACE" &> /dev/null; then
    echo "Creating Batman interface \$BATMAN_IFACE..."
    ip link add name "\$BATMAN_IFACE" type batadv
fi

echo "Adding \$INTERFACE to \$BATMAN_IFACE..."
batctl -m "\$BATMAN_IFACE" if add "\$INTERFACE" 2>/dev/null || true

echo "Bringing up \$BATMAN_IFACE..."
ip link set "\$BATMAN_IFACE" up

echo "Configuring \$BATMAN_IFACE IP address..."
ip addr add "\$BATMAN_IP/\$BATMAN_NETMASK" dev "\$BATMAN_IFACE" 2>/dev/null || true

echo ""
echo "=== Batman Network Status ==="
echo "Batman IP: \$BATMAN_IP"
echo "WLAN IP: \$WLAN_IP"
echo ""
echo "Batman mesh nodes:"
batctl -m "\$BATMAN_IFACE" o 2>/dev/null || echo "No originators"
echo ""
echo "Setup completed!"
EOF
}

# Generate client config with unique drone_id
generate_client_config() {
    local drone_id="${1#drone-}"
    local wifi_iface="${2:-wlan0}"
    cat << EOF
{
  "kcp": {
    "mtu": 1200,
    "nodelay": 1,
    "interval_ms": 10,
    "resend": 2,
    "nc": 1,
    "sndwnd": 128,
    "rcvwnd": 128
  },
  "client": {
    "server_ip": "${GATEWAY_MESH_IP}",
    "server_port": 12345,
    "send_interval_ms": 1000,
    "mesh_interface": "bat0",
    "drone_id": "${drone_id}",
    "batctl_path": "/usr/sbin/batctl",
    "wifi_iface": "${wifi_iface}"
  }
}
EOF
}

# Deploy to single machine
deploy_one() {
    local hostname="$1"
    local ssh_ip="$2"
    local batman_ip="$3"
    local wlan_ip="$4"
    local wifi_iface="$5"
    local wifi_bw="${6:-20}"

    log_info "=== Deploying to ${hostname} (${ssh_ip}) ==="

    # Create remote directories
    log_info "Creating remote directories..."
    ssh_cmd "$ssh_ip" "sudo mkdir -p ${REMOTE_BIN_DIR} ${REMOTE_CONFIG_DIR} ${REMOTE_SCRIPT_DIR}"

    # Generate and copy batman script with correct interface
    log_info "Generating batman script (batman_ip: ${batman_ip}, wlan_ip: ${wlan_ip}, iface: ${wifi_iface}, bw: ${wifi_bw})..."
    generate_batman_script "$batman_ip" "$wlan_ip" "$wifi_iface" "$wifi_bw" > /tmp/batman_${hostname}.sh
    scp_to /tmp/batman_${hostname}.sh "$ssh_ip" "/home/${SSH_USER}/batman_setup.sh"
    ssh_cmd "$ssh_ip" "sudo mv /home/${SSH_USER}/batman_setup.sh ${REMOTE_SCRIPT_DIR}/ && sudo chmod +x ${REMOTE_SCRIPT_DIR}/batman_setup.sh"

    # For drone-15 and drone-16, copy wifi_connect_ap.sh and vxlan.sh (hybrid mode)
    if [ "$hostname" = "drone-15" ] || [ "$hostname" = "drone-16" ]; then
        log_info "Deploying wifi_connect_ap.sh and vxlan.sh for ${hostname} (hybrid mode)..."
        scp_to "${SOURCE_DIR}/scripts/wifi_connect_ap.sh" "$ssh_ip" "/home/${SSH_USER}/wifi_connect_ap.sh"
        ssh_cmd "$ssh_ip" "sudo mv /home/${SSH_USER}/wifi_connect_ap.sh ${REMOTE_SCRIPT_DIR}/ && sudo chmod +x ${REMOTE_SCRIPT_DIR}/wifi_connect_ap.sh"

        # Generate vxlan.sh with correct IP based on hostname
        local vxlan_ip="192.168.2.16"
        if [ "$hostname" = "drone-15" ]; then
            vxlan_ip="192.168.2.15"
        fi
        cat > /tmp/vxlan_${hostname}.sh << EOF
# VXLAN setup script for ${hostname}
REMOTE_IP="192.168.2.1"
LOCAL_IP="${vxlan_ip}"
VXLAN_ID="42"
VXLAN_PORT="4789"

ip link add vxlan0 type vxlan id \$VXLAN_ID remote \$REMOTE_IP local \$LOCAL_IP dstport \$VXLAN_PORT
ip link set vxlan0 up
batctl if add vxlan0
ip link set bat0 up
EOF
        scp_to "/tmp/vxlan_${hostname}.sh" "$ssh_ip" "/home/${SSH_USER}/vxlan.sh"
        ssh_cmd "$ssh_ip" "sudo mv /home/${SSH_USER}/vxlan.sh ${REMOTE_SCRIPT_DIR}/ && sudo chmod +x ${REMOTE_SCRIPT_DIR}/vxlan.sh"
    fi

    # For drone-15 and drone-16, deploy udev rules to fix interface names
    if [ "$hostname" = "drone-15" ] || [ "$hostname" = "drone-16" ]; then
        log_info "Deploying udev rules for fixed wireless interface names..."
        scp_to "${SOURCE_DIR}/scripts/udev-wireless.rules" "$ssh_ip" "/home/${SSH_USER}/udev-wireless.rules"
        ssh_cmd "$ssh_ip" "sudo mv /home/${SSH_USER}/udev-wireless.rules /etc/udev/rules.d/72-wireless-names.rules && sudo udevadm control --reload-rules"
    fi

    # Copy batman systemd service (all use batman.service now)
    scp_to "${SOURCE_DIR}/deploy/batman.service" "$ssh_ip" "/home/${SSH_USER}/batman.service"

    # Copy sdr-telemetry binaries
    log_info "Copying sdr-telemetry binaries from build_arm..."
    scp_to "${SOURCE_DIR}/build_arm/bin/sdr_client" "$ssh_ip" "/home/${SSH_USER}/sdr_client"
    ssh_cmd "$ssh_ip" "sudo mv /home/${SSH_USER}/sdr_client ${REMOTE_BIN_DIR}/ && sudo chmod +x ${REMOTE_BIN_DIR}/sdr_client"


    # Copy fake_fc_sender (C++ tool — drone-side e2e GPS/Battery injector)
    log_info "Copying fake_fc_sender binary..."
    scp_to "${SOURCE_DIR}/build_arm/bin/fake_fc_sender" "$ssh_ip" "/home/${SSH_USER}/fake_fc_sender"
    ssh_cmd "$ssh_ip" "sudo mv /home/${SSH_USER}/fake_fc_sender ${REMOTE_BIN_DIR}/ && sudo chmod +x ${REMOTE_BIN_DIR}/fake_fc_sender"

    # Deploy sdr_server for gateway (drone-15 or drone-155)
    if [ "$hostname" = "drone-15" ] || [ "$hostname" = "drone-155" ]; then
        log_info "Deploying sdr_server to ${hostname} (gateway)..."
        scp_to "${SOURCE_DIR}/build_arm/bin/sdr_server" "$ssh_ip" "/home/${SSH_USER}/sdr_server"
        ssh_cmd "$ssh_ip" "sudo mv /home/${SSH_USER}/sdr_server ${REMOTE_BIN_DIR}/ && sudo chmod +x ${REMOTE_BIN_DIR}/sdr_server"

        # Generate and copy server config
        scp_to "${SOURCE_DIR}/configs/server.json" "$ssh_ip" "/home/${SSH_USER}/server.json"
        ssh_cmd "$ssh_ip" "sudo mv /home/${SSH_USER}/server.json ${REMOTE_CONFIG_DIR}/server.json"

        # Copy and install sdr-server systemd service
        scp_to "${SOURCE_DIR}/deploy/sdr-server.service" "$ssh_ip" "/home/${SSH_USER}/sdr-server.service"
        ssh_cmd "$ssh_ip" "sudo mv /home/${SSH_USER}/sdr-server.service /etc/systemd/system/ && sudo chmod 644 /etc/systemd/system/sdr-server.service && sudo systemctl daemon-reload && sudo systemctl enable sdr-server"

        # Create log file with proper permissions for root
        ssh_cmd "$ssh_ip" "sudo touch /tmp/sdr-server.log && sudo chown root:root /tmp/sdr-server.log"
    fi

    # Deploy gateway.env so remote tools know the gateway IP
    echo "GATEWAY_MESH_IP=${GATEWAY_MESH_IP}" > /tmp/gateway.env
    scp_to /tmp/gateway.env "$ssh_ip" "/home/${SSH_USER}/gateway.env"
    ssh_cmd "$ssh_ip" "sudo mv /home/${SSH_USER}/gateway.env ${REMOTE_CONFIG_DIR}/gateway.env"

    log_info "Copying configs..."
    # Generate unique client config for this drone
    generate_client_config "$hostname" "$wifi_iface" > /tmp/client_${hostname}.json
    scp_to "/tmp/client_${hostname}.json" "$ssh_ip" "/home/${SSH_USER}/client.json"
    ssh_cmd "$ssh_ip" "sudo mv /home/${SSH_USER}/client.json ${REMOTE_CONFIG_DIR}/client.json"

    # Copy iperf2 server script
    log_info "Copying iperf2 server script..."
    scp_to "${SOURCE_DIR}/scripts/iperf2_server.sh" "$ssh_ip" "/home/${SSH_USER}/iperf2_server.sh"
    ssh_cmd "$ssh_ip" "sudo chmod +x /home/${SSH_USER}/iperf2_server.sh"

    # Create log file with proper permissions for root
    ssh_cmd "$ssh_ip" "sudo touch /tmp/sdr-client.log && sudo chown root:root /tmp/sdr-client.log"

    log_info "✓ ${hostname} deployed successfully"
}

# Start batman on single machine
start_batman_one() {
    local hostname="$1"
    local ssh_ip="$2"
    local wifi_iface="${3:-wlan0}"

    log_info "Starting batman on ${hostname}..."

    # Drone-15 and drone-16 have special setup: mesh + AP + VXLAN
    # NOTE: if re-enabled, the secondary interface below must match the udev
    # naming scheme (currently even-MAC → wlan3, odd-MAC → wlan2 per 80-persistent-wifi.rules).
    if [ "$hostname" = "drone-15" ] || [ "$hostname" = "drone-16" ]; then
        log_info "Setting up ${hostname} hybrid mode..."

        # Cleanup first
        ssh_cmd "$ssh_ip" "sudo ${REMOTE_SCRIPT_DIR}/batman_setup.sh cleanup 2>/dev/null || true"

        # Setup batman on mesh interface
        log_info "Setting up batman on ${wifi_iface}..."
        ssh_cmd "$ssh_ip" "sudo INTERFACE=${wifi_iface} ${REMOTE_SCRIPT_DIR}/batman_setup.sh"

        # Connect to AP via secondary wifi interface
        log_info "Connecting to AP via secondary interface..."
        local client_ip="192.168.2.16"
        if [ "$hostname" = "drone-15" ]; then
            client_ip="192.168.2.15"
        fi
        # Secondary interface name depends on hardware; adjust per-drone as needed
        local ap_iface="wlan3"
        ssh_cmd "$ssh_ip" "sudo ${REMOTE_SCRIPT_DIR}/wifi_connect_ap.sh ${ap_iface} batman-2g 12345678 $client_ip"

        # Setup VXLAN tunnel
        log_info "Setting up VXLAN tunnel..."
        ssh_cmd "$ssh_ip" "sudo ${REMOTE_SCRIPT_DIR}/vxlan.sh 2>/dev/null || true"
        ssh_cmd "$ssh_ip" "sudo batctl if add vxlan0 2>/dev/null || true"
        ssh_cmd "$ssh_ip" "sudo ip link set bat0 up 2>/dev/null || true"

        return 0
    fi

    # Cleanup existing batman first
    ssh_cmd "$ssh_ip" "sudo ${REMOTE_SCRIPT_DIR}/batman_setup.sh cleanup 2>/dev/null || true"

    # Unblock RF-kill if needed
    ssh_cmd "$ssh_ip" "sudo rfkill unblock wifi 2>/dev/null || true"

    # All drones use batman_setup.sh for mesh point (interface baked in at generation time)
    log_info "Setting up batman on ${wifi_iface}..."
    ssh_cmd "$ssh_ip" "sudo ${REMOTE_SCRIPT_DIR}/batman_setup.sh"
}

# Start sdr-telemetry client on single machine
start_client_one() {
    local hostname="$1"
    local ssh_ip="$2"

    log_info "Starting sdr-telemetry client on ${hostname}..."
    ssh_cmd "$ssh_ip" "sudo systemctl restart sdr-client"
}


# Start fake_fc_sender on single machine
start_fcs_one() {
    local hostname="$1"
    local ssh_ip="$2"

    log_info "Starting fake_fc_sender on ${hostname}..."
    ssh_cmd "$ssh_ip" "sudo killall -9 fake_fc_sender 2>/dev/null; sleep 1"
    ssh_cmd "$ssh_ip" "sudo nohup /usr/local/bin/fake_fc_sender --rate 5 > /tmp/fake_fc.log 2>&1 &"
}

# Stop fake_fc_sender on single machine
stop_fcs_one() {
    local hostname="$1"
    local ssh_ip="$2"

    log_info "Stopping fake_fc_sender on ${hostname}..."
    ssh_cmd "$ssh_ip" "sudo killall -9 fake_fc_sender 2>/dev/null || true"
}

# Stop services on single machine
stop_one() {
    local hostname="$1"
    local ssh_ip="$2"

    log_info "Stopping services on ${hostname}..."
    ssh_cmd "$ssh_ip" "sudo systemctl stop sdr-client 2>/dev/null || true"

    ssh_cmd "$ssh_ip" "sudo killall -9 fake_fc_sender 2>/dev/null || true"
    ssh_cmd "$ssh_ip" "sudo ${REMOTE_SCRIPT_DIR}/batman_setup.sh cleanup 2>/dev/null || true"
}

# Stop fake_fc_sender on single machine
stop_fcs_one() {
    local hostname="$1"
    local ssh_ip="$2"

    log_info "Stopping fake_fc_sender on ${hostname}..."
    ssh_cmd "$ssh_ip" "sudo pkill -f fake_fc_sender 2>/dev/null || true"
}


install_service_one() {
    local hostname="$1"
    local ssh_ip="$2"

    log_info "Installing systemd service on ${hostname}..."

    # Copy sdr_client binary if not exists
    log_info "Copying sdr_client binary..."
    scp_to "${SOURCE_DIR}/build_arm/bin/sdr_client" "$ssh_ip" "/home/${SSH_USER}/sdr_client"
    ssh_cmd "$ssh_ip" "sudo mv /home/${SSH_USER}/sdr_client ${REMOTE_BIN_DIR}/ && sudo chmod +x ${REMOTE_BIN_DIR}/sdr_client"

    # Create service file
    ssh_cmd "$ssh_ip" "sudo tee /etc/systemd/system/sdr-client.service > /dev/null" << 'EOF'
[Unit]
Description=SDR Telemetry Client
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=root
ExecStart=/usr/local/bin/sdr_client --config /etc/sdr-telemetry/client.json
Restart=on-failure
RestartSec=5
StandardOutput=journal
StandardError=journal

[Install]
WantedBy=multi-user.target
EOF

    ssh_cmd "$ssh_ip" "sudo chmod 644 /etc/systemd/system/sdr-client.service"
    # Install batman service
    ssh_cmd "$ssh_ip" "sudo cp /home/${SSH_USER}/batman.service /etc/systemd/system/ 2>/dev/null || true"
    ssh_cmd "$ssh_ip" "sudo chmod 644 /etc/systemd/system/batman.service 2>/dev/null || true"
    ssh_cmd "$ssh_ip" "sudo systemctl daemon-reload"
    ssh_cmd "$ssh_ip" "sudo systemctl enable batman 2>/dev/null || true"

    ssh_cmd "$ssh_ip" "sudo systemctl daemon-reload"
    ssh_cmd "$ssh_ip" "sudo systemctl enable sdr-client"

    # Install sdr-server service for gateway (drone-155)
    if [ "$hostname" = "drone-155" ]; then
        log_info "Installing sdr-server service for ${hostname} (gateway)..."
        ssh_cmd "$ssh_ip" "sudo cp /home/${SSH_USER}/sdr-server.service /etc/systemd/system/ 2>/dev/null || true"
        ssh_cmd "$ssh_ip" "sudo chmod 644 /etc/systemd/system/sdr-server.service 2>/dev/null || true"
        ssh_cmd "$ssh_ip" "sudo systemctl daemon-reload"
        ssh_cmd "$ssh_ip" "sudo systemctl enable sdr-server 2>/dev/null || true"
    fi

    log_info "✓ ${hostname} systemd services installed (batman + sdr-client)"
}

# Check status
status_one() {
    local hostname="$1"
    local ssh_ip="$2"

    echo "=== ${hostname} (${ssh_ip}) ==="

    # Check batman
    echo -n "Batman: "
    if ssh_cmd "$ssh_ip" "ip link show bat0" &>/dev/null; then
        ssh_cmd "$ssh_ip" "ip addr show bat0 | grep 'inet '" || echo "no IP"
    else
        echo "NOT RUNNING"
    fi

    # Check WiFi interface IP (determined by udev rules, e.g., wlan2)
    echo -n "WLAN IP: "
    ssh_cmd "$ssh_ip" "ip addr show ${wifi_iface} | grep 'inet ' | awk '{print \$2}'" 2>/dev/null || echo "N/A"

    # Check mesh bandwidth
    echo -n "Mesh BW: "
    ssh_cmd "$ssh_ip" "sudo iw dev $wifi_iface info 2>/dev/null | grep -o 'width: [0-9]* MHz' || echo 'N/A'"

    # Check sdr-telemetry
    echo -n "SDR Client: "
    if ssh_cmd "$ssh_ip" "pgrep -f sdr_client" &>/dev/null; then
        echo "RUNNING"
    else
        echo "NOT RUNNING"
    fi

    echo ""
}

# Main command handler
case "${1:-deploy}" in
    deploy)
        log_info "Starting deployment to ${#MACHINES[@]} machines..."
        for machine in "${MACHINES[@]}"; do
            IFS=':' read -r hostname ssh_ip batman_ip wlan_ip wifi_iface wifi_bw <<< "$machine"
            deploy_one "$hostname" "$ssh_ip" "$batman_ip" "$wlan_ip" "$wifi_iface" "$wifi_bw"
        done
        log_info "✓ Deployment complete!"
        ;;

    start)
        log_info "Starting batman on all machines..."
        for machine in "${MACHINES[@]}"; do
            IFS=':' read -r hostname ssh_ip batman_ip wlan_ip wifi_iface wifi_bw <<< "$machine"
            start_batman_one "$hostname" "$ssh_ip" "$wifi_iface"
        done

        log_info "Starting sdr-telemetry clients..."
        for machine in "${MACHINES[@]}"; do
            IFS=':' read -r hostname ssh_ip batman_ip wlan_ip wifi_iface wifi_bw <<< "$machine"
            start_client_one "$hostname" "$ssh_ip"
        done
        log_info "✓ All services started!"
        ;;

    start_batman)
        log_info "Starting batman on all machines..."
        for machine in "${MACHINES[@]}"; do
            IFS=':' read -r hostname ssh_ip batman_ip wlan_ip wifi_iface wifi_bw <<< "$machine"
            start_batman_one "$hostname" "$ssh_ip" "$wifi_iface"
        done
        log_info "✓ Batman started!"
        ;;

    start_client)
        log_info "Starting sdr-telemetry clients..."
        for machine in "${MACHINES[@]}"; do
            IFS=':' read -r hostname ssh_ip batman_ip wlan_ip wifi_iface wifi_bw <<< "$machine"
            start_client_one "$hostname" "$ssh_ip"
        done
        log_info "✓ SDR clients started!"
        ;;


    start_fcs)
        log_info "Starting fake_fc_sender on all machines..."
        for machine in "${MACHINES[@]}"; do
            IFS=':' read -r hostname ssh_ip batman_ip wlan_ip wifi_iface wifi_bw <<< "$machine"
            start_fcs_one "$hostname" "$ssh_ip"
        done
        log_info "✓ fake_fc_sender started on all drones!"
        ;;

    stop)
        log_info "Stopping all services..."
        for machine in "${MACHINES[@]}"; do
            IFS=':' read -r hostname ssh_ip batman_ip wlan_ip wifi_iface wifi_bw <<< "$machine"
            stop_one "$hostname" "$ssh_ip"
        done

        log_info "✓ All services stopped (including fake_fc_sender)!"
        ;;

    stop_fcs)
        log_info "Stopping fake_fc_sender on all machines..."
        for machine in "${MACHINES[@]}"; do
            IFS=':' read -r hostname ssh_ip batman_ip wlan_ip wifi_iface wifi_bw <<< "$machine"
            stop_fcs_one "$hostname" "$ssh_ip"
        done
        log_info "✓ fake_fc_sender stopped!"
        ;;

    status)
        for machine in "${MACHINES[@]}"; do
            IFS=':' read -r hostname ssh_ip batman_ip wlan_ip wifi_iface wifi_bw <<< "$machine"
            status_one "$hostname" "$ssh_ip"
        done
        ;;
    install_service)
        log_info "Installing systemd service on all machines..."
        for machine in "${MACHINES[@]}"; do
            IFS=':' read -r hostname ssh_ip batman_ip wlan_ip wifi_iface wifi_bw <<< "$machine"
            install_service_one "$hostname" "$ssh_ip"
        done
        log_info "✓ All systemd services installed!"
        ;;

    iperf_start)
        log_info "Starting iperf2 server on all machines..."
        for machine in "${MACHINES[@]}"; do
            IFS=':' read -r hostname ssh_ip batman_ip wlan_ip wifi_iface wifi_bw <<< "$machine"
            log_info "Starting iperf2 on ${hostname} (${batman_ip})..."
            ssh -o StrictHostKeyChecking=no -o ConnectTimeout=10 "$batman_ip" "sudo nohup bash ~/iperf2_server.sh > /dev/null 2>&1 &" &
        done
        wait
        log_info "✓ All iperf2 servers started!"
        ;;

    multi-hop-start)
        log_info "Applying multi-hop TC filters..."
        
        # Deploy TC filter script to all machines
        for machine in "${MACHINES[@]}"; do
            IFS=':' read -r hostname ssh_ip batman_ip wlan_ip wifi_iface wifi_bw <<< "$machine"
            scp_to "${SCRIPT_DIR}/mesh_tc_filter.sh" "$ssh_ip" "/tmp/"
            ssh_cmd "$ssh_ip" "sudo cp /tmp/mesh_tc_filter.sh ${REMOTE_SCRIPT_DIR}/ && sudo chmod +x ${REMOTE_SCRIPT_DIR}/mesh_tc_filter.sh"
        done
        
        # Apply filters
        for machine in "${MACHINES[@]}"; do
            IFS=':' read -r hostname ssh_ip batman_ip wlan_ip wifi_iface wifi_bw <<< "$machine"
            log_info "Applying TC filter on ${hostname}..."
            ssh_cmd "$ssh_ip" "sudo ${REMOTE_SCRIPT_DIR}/mesh_tc_filter.sh"
        done
        
        log_info "✓ Multi-hop filters applied!"
        log_info "Verify with: sudo batctl -m bat0 traceroute <target_ip>"
        ;;

    multi-hop-stop)
        log_info "Clearing multi-hop TC filters..."
        for machine in "${MACHINES[@]}"; do
            IFS=':' read -r hostname ssh_ip batman_ip wlan_ip wifi_iface wifi_bw <<< "$machine"
            log_info "Clearing TC filter on ${hostname}..."
            ssh_cmd "$ssh_ip" "sudo tc qdisc del dev $wifi_iface handle ffff: ingress 2>/dev/null || true"
        done
        log_info "✓ Multi-hop filters cleared!"
        ;;

    cleanup)
        log_info "Cleaning up all machines..."
        for machine in "${MACHINES[@]}"; do
            IFS=':' read -r hostname ssh_ip batman_ip wlan_ip wifi_iface wifi_bw <<< "$machine"
            stop_one "$hostname" "$ssh_ip"
        done
        log_info "✓ Cleanup complete!"
        ;;

    *)

        echo "Usage: $0 {deploy|start|stop|status|install_service|cleanup|iperf_start|multi-hop-start|multi-hop-stop|start_fcs|stop_fcs}"
        echo ""
        echo "Commands:"
        echo "  deploy         - Copy files to all machines"
        echo "  start          - Start batman and sdr-telemetry client"

        echo "  stop           - Stop all services (including fake_fc_sender)"
        echo "  status         - Check service status"
        echo "  cleanup        - Stop services and cleanup batman config"
        echo "  install_service - Install and enable systemd service"
        echo "  iperf_start    - Start iperf2 server on all drones"
        echo "  multi-hop-start - Apply TC filters for forced multi-hop path"
        echo "  multi-hop-stop  - Clear TC filters"

        echo "  start_fcs      - Start fake_fc_sender on all drones (FC telemetry injector)"
        echo "  stop_fcs       - Stop fake_fc_sender on all drones"
        exit 1
        ;;
esac
