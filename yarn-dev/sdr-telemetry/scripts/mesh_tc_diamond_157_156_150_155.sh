#!/bin/bash
# TC ingress flower filter setup for diamond topology:
#
#        B(156) TQ~253
#       /              \
#  A(157)               C(150)
#       \              /
#        D(155) TQ~220   ← 40% netem egress loss
#
# Adjacent pairs: A↔B, B↔C, A↔D, D↔C
# Blocked pairs:  A-C (non-adjacent), B-D (non-adjacent)
#
# Usage:
#   ./mesh_tc_diamond_157_156_150_155.sh setup   # apply diamond rules
#   ./mesh_tc_diamond_157_156_150_155.sh clear    # remove all rules
#   ./mesh_tc_diamond_157_156_150_155.sh status   # show current rules
#   ./mesh_tc_diamond_157_156_150_155.sh netem    # apply 40% loss on D's egress
#   ./mesh_tc_diamond_157_156_150_155.sh netem-clear  # remove netem from D

SSH_USER="k200"
TC="/sbin/tc"

# wlan0 MAC addresses
MAC_157="2c:cf:67:d6:2d:40"   # A
MAC_156="2c:cf:67:d6:2d:b1"   # B
MAC_150="2c:cf:67:d6:2e:a6"   # C
MAC_155="2c:cf:67:d6:2e:93"   # D
MAC_154="88:a2:9e:6d:9d:41"   # chain node (not in diamond, block everywhere)
MAC_153="88:a2:9e:6e:45:56"   # chain node (not in diamond, block everywhere)
MAC_LOCAL1="00:c0:ca:b9:6b:ed"
MAC_LOCAL2="00:c0:ca:ba:9e:72"

MGMT_157="10.101.129.157"
MGMT_156="10.101.129.156"
MGMT_150="10.101.129.150"
MGMT_155="10.101.129.155"

NETEM_LOSS="40%"

ssh_run() {
    ssh -o ConnectTimeout=5 -o StrictHostKeyChecking=no "${SSH_USER}@${1}" "${2}"
}

flush_tc() {
    ssh_run "$1" "sudo ${TC} qdisc del dev wlan0 handle ffff: ingress 2>/dev/null || true"
}

add_block() {
    local ip="$1"; shift
    ssh_run "$ip" "sudo ${TC} qdisc add dev wlan0 handle ffff: ingress 2>/dev/null || true"
    for mac in "$@"; do
        ssh_run "$ip" \
            "sudo ${TC} filter add dev wlan0 parent ffff: protocol all flower src_mac ${mac} action drop 2>/dev/null || true"
    done
}

show_rules() {
    echo "=== ${2} (${1}) ==="
    ssh_run "$1" "sudo ${TC} filter show dev wlan0 ingress 2>/dev/null | grep src_mac || echo '  no rules'"
    echo ""
}

CMD="${1:-setup}"

case "$CMD" in
    setup)
        echo "=== Diamond TC rules: A(157)↔B(156)↔C(150)↔D(155)↔A ==="

        echo "[A=157] allow: B(156), D(155) — block: C(150), 154, 153, local"
        flush_tc "$MGMT_157"
        add_block "$MGMT_157" "$MAC_150" "$MAC_154" "$MAC_153" "$MAC_LOCAL1" "$MAC_LOCAL2"

        echo "[B=156] allow: A(157), C(150) — block: D(155), 154, 153, local"
        flush_tc "$MGMT_156"
        add_block "$MGMT_156" "$MAC_155" "$MAC_154" "$MAC_153" "$MAC_LOCAL1" "$MAC_LOCAL2"

        echo "[C=150] allow: B(156), D(155) — block: A(157), 154, 153, local"
        flush_tc "$MGMT_150"
        add_block "$MGMT_150" "$MAC_157" "$MAC_154" "$MAC_153" "$MAC_LOCAL1" "$MAC_LOCAL2"

        echo "[D=155] allow: A(157), C(150) — block: B(156), 154, 153, local"
        flush_tc "$MGMT_155"
        add_block "$MGMT_155" "$MAC_156" "$MAC_154" "$MAC_153" "$MAC_LOCAL1" "$MAC_LOCAL2"

        echo ""
        echo "Done. Diamond topology enforced."
        ;;

    clear)
        echo "=== Removing TC rules from all diamond nodes ==="
        for ip in "$MGMT_157" "$MGMT_156" "$MGMT_150" "$MGMT_155"; do
            flush_tc "$ip" && echo "  cleared $ip"
        done
        echo "Done."
        ;;

    status)
        echo "=== Diamond TC ingress rules ==="
        show_rules "$MGMT_157" "A=drone-157"
        show_rules "$MGMT_156" "B=drone-156"
        show_rules "$MGMT_150" "C=drone-150"
        show_rules "$MGMT_155" "D=drone-155"
        ;;

    netem)
        echo "[D=155] applying netem ${NETEM_LOSS} egress loss on wlan0..."
        ssh_run "$MGMT_155" \
            "sudo ${TC} qdisc del dev wlan0 root 2>/dev/null || true; \
             sudo ${TC} qdisc add dev wlan0 root netem loss ${NETEM_LOSS}"
        echo "Done. D egress loss = ${NETEM_LOSS}"
        ssh_run "$MGMT_155" "sudo ${TC} qdisc show dev wlan0 | grep netem"
        ;;

    netem-clear)
        echo "[D=155] removing netem from wlan0..."
        ssh_run "$MGMT_155" \
            "sudo ${TC} qdisc del dev wlan0 root 2>/dev/null || true"
        echo "Done."
        ;;

    *)
        echo "Usage: $0 {setup|clear|status|netem|netem-clear}"
        exit 1
        ;;
esac
