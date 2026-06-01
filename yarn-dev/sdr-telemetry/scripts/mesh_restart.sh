#!/bin/bash
# mesh_restart.sh — On-demand batman-adv mesh restart
# Triggered remotely via Angular UI → CommandExecutor
#
# Usage:
#   bash /opt/sdr/mesh_restart.sh [IFACE] [BAT_IFACE] [BAT_IP] [DELAY_S]
#
# Defaults:
#   IFACE     = eth0          (underlying physical interface)
#   BAT_IFACE = bat0          (batman-adv virtual interface)
#   BAT_IP    = 10.0.0.10    (static IP to re-assign after restart)
#   DELAY_S   = 3             (wait before restart, allows CMD_RESPONSE to return first)

IFACE="${1:-wlan0}"
BAT_IFACE="${2:-bat0}"
DELAY_S="${3:-3}"
BAT_NETMASK="255.255.255.0"
LOG="/tmp/mesh_restart.log"

log() { echo "[$(date '+%F %T')] $*"; }

# Read current IP from bat0 before bringing it down
BAT_IP=$(ip addr show "$BAT_IFACE" 2>/dev/null | awk '/inet / {split($2,a,"/"); print a[1]; exit}')
if [ -z "$BAT_IP" ]; then
    log "ERROR: cannot read current IP from $BAT_IFACE — aborting"
    exit 1
fi

log "=== mesh_restart.sh triggered (iface=$IFACE bat=$BAT_IFACE ip=$BAT_IP delay=${DELAY_S}s) ==="

# Detach into background so CommandExecutor can return CMD_RESPONSE before mesh drops
(
    sleep "$DELAY_S"
    log "Starting mesh restart..."

    # Step 1: bring down bat0
    log "Step 1: ip link set $BAT_IFACE down"
    ip link set "$BAT_IFACE" down 2>>"$LOG" || true

    # Step 2: detach underlying interface from batman-adv
    log "Step 2: batctl meshif $BAT_IFACE interface del $IFACE"
    batctl meshif "$BAT_IFACE" interface del "$IFACE" 2>>"$LOG" || true

    # Step 3: delete bat0 interface
    log "Step 3: ip link del $BAT_IFACE"
    ip link del "$BAT_IFACE" 2>>"$LOG" || true

    sleep 1

    # Step 4: ensure batman-adv module is loaded
    log "Step 4: modprobe batman-adv"
    if ! lsmod | grep -q "batman_adv"; then
        modprobe batman-adv 2>>"$LOG"
    fi

    # Step 5: recreate bat0 interface
    log "Step 5: ip link add name $BAT_IFACE type batadv"
    if ! ip link add name "$BAT_IFACE" type batadv 2>>"$LOG"; then
        log "ERROR: failed to create $BAT_IFACE — watchdog will attempt recovery"
        exit 1
    fi

    # Step 6: re-attach underlying interface
    log "Step 6: batctl meshif $BAT_IFACE interface add $IFACE"
    if ! batctl meshif "$BAT_IFACE" interface add "$IFACE" 2>>"$LOG"; then
        log "ERROR: failed to add $IFACE to $BAT_IFACE — watchdog will attempt recovery"
        exit 1
    fi

    # Step 7: bring up bat0
    log "Step 7: ip link set $BAT_IFACE up"
    ip link set "$BAT_IFACE" up

    # Step 8: re-assign static IP
    log "Step 8: ip addr add $BAT_IP/$BAT_NETMASK dev $BAT_IFACE"
    ip addr add "$BAT_IP/$BAT_NETMASK" dev "$BAT_IFACE" 2>>"$LOG" || true

    sleep 2

    # Step 9: restart sdr-client so it re-registers with gateway
    log "Step 9: systemctl restart sdr-client"
    systemctl restart sdr-client

    sleep 3

    # Step 10: verify
    if ip link show "$BAT_IFACE" | grep -qE "state (UP|UNKNOWN)"; then
        log "SUCCESS: $BAT_IFACE is back up ($(ip addr show $BAT_IFACE | grep 'inet ' | awk '{print $2}'))"
    else
        log "WARNING: $BAT_IFACE state unclear — watchdog will monitor"
    fi

    log "=== mesh_restart.sh done ==="
) >> "$LOG" 2>&1 &

# Return immediately so CommandExecutor sends CMD_RESPONSE before mesh drops
echo "Mesh restart scheduled in ${DELAY_S}s. Monitor: tail -f $LOG"
exit 0
