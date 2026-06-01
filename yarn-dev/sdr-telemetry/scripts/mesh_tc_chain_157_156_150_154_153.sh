#!/bin/bash
# TC ingress flower filter setup for linear chain: 157 → 156 → 150 → 154 → 153
#
# Each node only accepts frames from its adjacent neighbors.
# Usage:
#   ./mesh_tc_chain_157_156_150_154_153.sh setup   # apply rules to all nodes
#   ./mesh_tc_chain_157_156_150_154_153.sh clear    # remove rules from all nodes
#   ./mesh_tc_chain_157_156_150_154_153.sh status   # show current rules

SSH_USER="k200"
TC="/sbin/tc"

# wlan0 MAC addresses
MAC_157="2c:cf:67:d6:2d:40"
MAC_156="2c:cf:67:d6:2d:b1"
MAC_150="2c:cf:67:d6:2e:a6"
MAC_154="88:a2:9e:6d:9d:41"
MAC_153="88:a2:9e:6e:45:56"
MAC_155="2c:cf:67:d6:2e:93"  # old diamond node, still in RF range
MAC_LOCAL1="00:c0:ca:b9:6b:ed"  # control station wlan (prevents shortcut routes)
MAC_LOCAL2="00:c0:ca:ba:9e:72"  # control station wlan (second interface)

MGMT_157="10.101.129.157"
MGMT_156="10.101.129.156"
MGMT_150="10.101.129.150"
MGMT_154="10.101.129.154"
MGMT_153="10.101.129.153"

ssh_run() {
    local ip="$1"
    local cmd="$2"
    ssh -o ConnectTimeout=5 -o StrictHostKeyChecking=no "${SSH_USER}@${ip}" "$cmd"
}

flush_tc() {
    local ip="$1"
    ssh_run "$ip" "sudo ${TC} qdisc del dev wlan0 handle ffff: ingress 2>/dev/null || true"
}

add_block() {
    local ip="$1"
    shift
    local macs=("$@")
    ssh_run "$ip" "sudo ${TC} qdisc add dev wlan0 handle ffff: ingress 2>/dev/null || true"
    for mac in "${macs[@]}"; do
        ssh_run "$ip" \
            "sudo ${TC} filter add dev wlan0 parent ffff: protocol all flower src_mac ${mac} action drop 2>/dev/null || true"
    done
}

show_rules() {
    local ip="$1"
    local name="$2"
    echo "=== ${name} (${ip}) ==="
    ssh_run "$ip" "sudo ${TC} -s filter show dev wlan0 ingress 2>/dev/null || echo '  no rules'"
    echo ""
}

CMD="${1:-setup}"

case "$CMD" in
    setup)
        echo "=== Applying TC chain rules: 157 → 156 → 150 → 154 → 153 ==="

        echo "[drone-157] allow: 156 only — block: 150, 154, 153, 155, local"
        flush_tc "$MGMT_157"
        add_block "$MGMT_157" "$MAC_150" "$MAC_154" "$MAC_153" "$MAC_155" "$MAC_LOCAL1" "$MAC_LOCAL2"

        echo "[drone-156] allow: 157, 150 — block: 154, 153, 155, local"
        flush_tc "$MGMT_156"
        add_block "$MGMT_156" "$MAC_154" "$MAC_153" "$MAC_155" "$MAC_LOCAL1" "$MAC_LOCAL2"

        echo "[drone-150] allow: 156, 154 — block: 157, 153, 155, local"
        flush_tc "$MGMT_150"
        add_block "$MGMT_150" "$MAC_157" "$MAC_153" "$MAC_155" "$MAC_LOCAL1" "$MAC_LOCAL2"

        echo "[drone-154] allow: 150, 153 — block: 157, 156, 155, local"
        flush_tc "$MGMT_154"
        add_block "$MGMT_154" "$MAC_157" "$MAC_156" "$MAC_155" "$MAC_LOCAL1" "$MAC_LOCAL2"

        echo "[drone-153] allow: 154 only — block: 157, 156, 150, 155, local"
        flush_tc "$MGMT_153"
        add_block "$MGMT_153" "$MAC_157" "$MAC_156" "$MAC_150" "$MAC_155" "$MAC_LOCAL1" "$MAC_LOCAL2"

        echo ""
        echo "Done. Chain topology enforced."
        ;;

    clear)
        echo "=== Removing TC rules from all nodes ==="
        for ip in "$MGMT_157" "$MGMT_156" "$MGMT_150" "$MGMT_154" "$MGMT_153"; do
            flush_tc "$ip"
            echo "  cleared $ip"
        done
        echo "Done."
        ;;

    status)
        echo "=== TC ingress rules (chain: 157→156→150→154→153) ==="
        show_rules "$MGMT_157" "drone-157"
        show_rules "$MGMT_156" "drone-156"
        show_rules "$MGMT_150" "drone-150"
        show_rules "$MGMT_154" "drone-154"
        show_rules "$MGMT_153" "drone-153"
        ;;

    154)
        echo "[drone-154] allow: 150, 153 — block: 157, 156, 155, local"
        flush_tc "$MGMT_154"
        add_block "$MGMT_154" "$MAC_157" "$MAC_156" "$MAC_155" "$MAC_LOCAL1" "$MAC_LOCAL2"
        echo "Done."
        ;;

    153)
        echo "[drone-153] allow: 154 only — block: 157, 156, 150, 155, local"
        flush_tc "$MGMT_153"
        add_block "$MGMT_153" "$MAC_157" "$MAC_156" "$MAC_150" "$MAC_155" "$MAC_LOCAL1" "$MAC_LOCAL2"
        echo "Done."
        ;;

    *)
        echo "Usage: $0 {setup|clear|status|154|153}"
        exit 1
        ;;
esac
