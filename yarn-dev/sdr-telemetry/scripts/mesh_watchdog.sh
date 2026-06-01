#!/bin/bash
# mesh_watchdog.sh — batman-adv mesh health monitor and auto-recovery
# Called by mesh-watchdog.service (triggered by mesh-watchdog.timer every 30s)
#
# Recovery levels:
#   Level 1 (soft) — ip link set bat0 up + re-assign IP
#   Level 2 (hard) — batctl if del/add + ip link set bat0 up + re-assign IP
#   Level 3 (full) — del bat0 entirely, recreate from scratch + restart sdr-client

IFACE="${IFACE:-wlan0}"
BAT_IFACE="${BAT_IFACE:-bat0}"
BAT_NETMASK="255.255.255.0"

# Read current IP from bat0, or fall back to env var if bat0 is already down
BAT_IP=$(ip addr show "$BAT_IFACE" 2>/dev/null | awk '/inet / {split($2,a,"/"); print a[1]; exit}')
BAT_IP="${BAT_IP:-${BAT_IP_FALLBACK:-}}"
if [ -z "$BAT_IP" ]; then
    log "ERROR: cannot determine IP for $BAT_IFACE — set BAT_IP_FALLBACK in service environment"
    exit 1
fi
LOG="/tmp/mesh_watchdog.log"
STATE_FILE="/tmp/mesh_watchdog.state"

log() { echo "[$(date '+%F %T')] $*" >> "$LOG"; }

# ---- Health check ----
bat0_healthy() {
    # bat0 must exist and be UP or UNKNOWN (batman-adv uses UNKNOWN when active)
    ip link show "$BAT_IFACE" 2>/dev/null | grep -qE "state (UP|UNKNOWN)" || return 1
    # bat0 must have an IP address assigned
    ip addr show "$BAT_IFACE" 2>/dev/null | grep -q "inet " || return 1
    return 0
}

# ---- Recovery Level 1: soft ----
recover_soft() {
    log "[L1] Soft recovery: bring up $BAT_IFACE and re-assign IP"
    ip link set "$BAT_IFACE" up 2>>"$LOG"
    ip addr add "$BAT_IP/$BAT_NETMASK" dev "$BAT_IFACE" 2>/dev/null || true
    sleep 3
}

# ---- Recovery Level 2: hard ----
recover_hard() {
    log "[L2] Hard recovery: batctl detach/reattach $IFACE"
    ip link set "$BAT_IFACE" down 2>>"$LOG" || true
    batctl meshif "$BAT_IFACE" interface del "$IFACE" 2>>"$LOG" || true
    sleep 1
    batctl meshif "$BAT_IFACE" interface add "$IFACE" 2>>"$LOG"
    ip link set "$BAT_IFACE" up 2>>"$LOG"
    ip addr add "$BAT_IP/$BAT_NETMASK" dev "$BAT_IFACE" 2>/dev/null || true
    sleep 3
}

# ---- Recovery Level 3: full recreate ----
recover_full() {
    log "[L3] Full recovery: delete and recreate $BAT_IFACE from scratch"
    ip link set "$BAT_IFACE" down 2>>"$LOG" || true
    batctl meshif "$BAT_IFACE" interface del "$IFACE" 2>>"$LOG" || true
    ip link del "$BAT_IFACE" 2>>"$LOG" || true
    sleep 1

    # Ensure module is loaded
    if ! lsmod | grep -q "batman_adv"; then
        log "[L3] Loading batman-adv module..."
        modprobe batman-adv 2>>"$LOG"
    fi

    ip link add name "$BAT_IFACE" type batadv 2>>"$LOG"
    batctl meshif "$BAT_IFACE" interface add "$IFACE" 2>>"$LOG"
    ip link set "$BAT_IFACE" up 2>>"$LOG"
    ip addr add "$BAT_IP/$BAT_NETMASK" dev "$BAT_IFACE" 2>/dev/null || true
    sleep 3

    log "[L3] Restarting sdr-client..."
    systemctl restart sdr-client
    sleep 3
}

# ---- Main ----

# Read consecutive failure count
failures=0
[ -f "$STATE_FILE" ] && failures=$(cat "$STATE_FILE" 2>/dev/null || echo 0)

if bat0_healthy; then
    if [ "$failures" -gt 0 ]; then
        log "bat0 recovered after $failures failure(s)"
    else
        log "bat0 healthy ($(ip addr show "$BAT_IFACE" | awk '/inet / {print $2; exit}'))"
    fi
    echo 0 > "$STATE_FILE"
    exit 0
fi

# Unhealthy — escalate recovery based on failure count
failures=$((failures + 1))
echo "$failures" > "$STATE_FILE"
log "bat0 unhealthy (consecutive failures: $failures)"

if [ "$failures" -eq 1 ]; then
    recover_soft
elif [ "$failures" -eq 2 ]; then
    recover_hard
else
    recover_full
    echo 0 > "$STATE_FILE"
fi

# Verify result
if bat0_healthy; then
    log "Recovery level $failures succeeded"
    echo 0 > "$STATE_FILE"
else
    log "Recovery level $failures failed — will retry next cycle"
fi
