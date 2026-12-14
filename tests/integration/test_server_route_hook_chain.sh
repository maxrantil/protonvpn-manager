#!/bin/bash
# ABOUTME: Integration tests for 41-vpn-server-route (#294): NetworkManager event sequences through the whole hook chain
# ABOUTME: event filter, pre-gate, trust, locks, uplink, vpn_restore_server_route, rate limit and log, on a stateful fake routing table

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
HOOK="$PROJECT_ROOT/etc/NetworkManager/dispatcher.d/41-vpn-server-route"
UTILS="$PROJECT_ROOT/src/vpn-utils"

TESTS_RUN=0
TESTS_PASSED=0
TESTS_FAILED=0
declare -a FAILED_TESTS=()

T_GREEN='\033[1;32m'
T_RED='\033[1;31m'
T_BLUE='\033[1;34m'
T_NC='\033[0m'

# check <name> <detail> <command...>: passes when the command succeeds
check() {
    local name=$1 detail=$2
    shift 2
    TESTS_RUN=$((TESTS_RUN + 1))
    if "$@"; then
        TESTS_PASSED=$((TESTS_PASSED + 1))
        echo -e "  ${T_GREEN}✓${T_NC} $name"
    else
        TESTS_FAILED=$((TESTS_FAILED + 1))
        FAILED_TESTS+=("$name")
        echo -e "  ${T_RED}✗${T_NC} $name"
        [[ -n $detail ]] && echo -e "    $detail"
    fi
}

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

FAKES="$WORK/fakes"
SYSBIN="$WORK/sysbin"
STATE="$WORK/state"
mkdir -p "$FAKES" "$SYSBIN"
ln -s /usr/bin/* "$SYSBIN"/ 2> /dev/null
for tool in iptables ip6tables nft ip sudo doas su pkexec resolvconf nmcli tailscale openvpn \
    logger stat runuser setpriv; do
    rm -f "$SYSBIN/$tool"
done
ln -s "$PROJECT_ROOT/tests/fakes/fake-ip-routes" "$FAKES/ip"
ln -s "$PROJECT_ROOT/tests/fakes/fake-stat-root" "$FAKES/stat"
printf '#!/bin/bash\n[[ $1 == -t ]] && shift 2\n[[ $1 == -- ]] && shift\necho "$*" >> "$STATE/syslog"\n' > "$FAKES/logger"
chmod +x "$FAKES/logger"
SANDBOX_PATH="$FAKES:$SYSBIN"

# Connected over wifi: this tool's OpenVPN runs (PID file, session), the
# server's host route goes via the wifi gateway
reset_state() {
    rm -rf "${STATE:?}" "${WORK:?}/run" "${WORK:?}/session" "${WORK:?}/sys" "${WORK:?}/openvpn.pid" "${WORK:?}/proc"
    mkdir -p "$STATE" "$WORK/sys/docker0" "$WORK/sys/tun0" "$WORK/sys/lo" "$WORK/proc/4242"
    mkdir -m 750 "$WORK/session"
    printf 'client\nremote 91.90.123.50 1194\nremote 91.90.123.50 80\npersist-tun\n' > "$WORK/session/profile.ovpn"
    chmod 600 "$WORK/session/profile.ovpn"
    echo 4242 > "$WORK/openvpn.pid"
    printf 'default via 172.20.10.1 dev wlan0 proto dhcp metric 600\n91.90.123.50 via 172.20.10.1 dev wlan0\n' > "$STATE/routes"
    touch "$STATE/tunnel" "$STATE/ours" "$STATE/calls" "$STATE/syslog"
}

# The kernel on suspend: the wifi goes down, every route through it goes
suspend() {
    grep -v ' dev wlan0' "$STATE/routes" > "$STATE/routes.new" || true
    mv "$STATE/routes.new" "$STATE/routes"
}

# DHCP on the wifi: the default route via <gateway>
dhcp() { echo "default via $1 dev wlan0 proto dhcp metric 600" >> "$STATE/routes"; }

# Deliver one NetworkManager event to the hook, as the dispatcher does:
# the hook's top-level steps (event filter, pre-gate, then run_hook) with
# its paths pointed into the sandbox. Args: $1 = interface, $2 = action
dispatch() {
    env -i PATH="$SANDBOX_PATH" STATE="$STATE" WORK="$WORK" HOOK="$HOOK" UTILS="$UTILS" \
        "$BASH" -c '
        set -euo pipefail
        # shellcheck disable=SC1090
        source <(sed -n "/^[a-z_]*() {\$/,/^}\$/p" "$HOOK")
        SYS_VIRTUAL_NET=$WORK/sys
        event_ok "$1" "$2" || exit 0
        pre_gate "$WORK/openvpn.pid" "$WORK/session" "$WORK/proc" || exit 0
        # shellcheck disable=SC1090
        source "$UTILS"
        # shellcheck disable=SC1090
        source <(sed -n "/^[a-z_]*() {\$/,/^}\$/p" "$HOOK")
        # shellcheck disable=SC1090
        source <(grep -E "^(RATE_MAX|RATE_WINDOW|LOG_MAX_LINES|RESTORE_REARM)=[0-9]+\$" "$HOOK")
        SYS_VIRTUAL_NET=$WORK/sys
        RUN_DIR=$WORK/run
        LOCK_FILE=$RUN_DIR/server-route.lock
        TIMES_FILE=$RUN_DIR/server-route.times
        LOG_FILE=$RUN_DIR/server-route.log
        RECONNECT_LOCK=$RUN_DIR/reconnect.lock
        RESTORED_FILE=$RUN_DIR/server-route.restored
        VPN_PID_FILE=$WORK/openvpn.pid
        SESSION_DIR=$WORK/session
        VPN_SESSION_PROFILE=$SESSION_DIR/profile.ovpn
        VPN_TUNNEL_INTERFACE=tun0
        LOG_READY=0
        openvpn_is_ours() { [[ -e $STATE/ours ]]; }
        run_hook
        exit 0
    ' _ "$1" "$2" 2>&1
    echo "rc=$?"
}

restores() { grep -c ' replace ' "$STATE/calls" || true; }
server_route() { grep '^91.90.123.50 via ' "$STATE/routes" || true; }
logged() { grep -c -- "$1" "$WORK/run/server-route.log" 2> /dev/null || true; }

echo -e "${T_BLUE}Resume: suspend, up before DHCP, then dhcp4-change and connectivity-change${T_NC}"
reset_state
suspend
check "after suspend the server route is gone (the #294 state)" "" test -z "$(server_route)"
out=$(dispatch wlan0 up)
check "up before DHCP: nothing restored, the wait is logged" "$out" \
    bash -c '[[ $(grep -c " replace " "$0") -eq 0 && $1 == *rc=0* ]] && grep -q "No uplink" "$2"' \
    "$STATE/calls" "$out" "$STATE/syslog"
dhcp 172.20.10.1
out=$(dispatch wlan0 dhcp4-change)
check "dhcp4-change: the server route is back via the wifi gateway" "$out; $(cat "$STATE/routes")" \
    test "$(server_route)" = "91.90.123.50 via 172.20.10.1 dev wlan0"
out=$(dispatch '' connectivity-change)
check "connectivity-change after that: nothing more to do" "$(cat "$STATE/calls")" test "$(restores)" -eq 1
check "the log file tells the story: one wait, one restore" "$(cat "$WORK/run/server-route.log" 2> /dev/null)" \
    test "$(logged 'No uplink')" -eq 1 -a "$(logged 'Restored the VPN server route')" -eq 1
check "one restore recorded for the rate limit" "" test "$(wc -l < "$WORK/run/server-route.times")" -eq 1

echo -e "${T_BLUE}41's restore, then 50-vpn-reconnect's grace (#308)${T_NC}"
RECONNECT_HOOK="$PROJECT_ROOT/etc/NetworkManager/dispatcher.d/50-vpn-reconnect"
# 50's in_restore_grace on the same sandbox, with the real vpn-utils helpers
grace_says() {
    env -i PATH="$SANDBOX_PATH" STATE="$STATE" WORK="$WORK" HOOK="$RECONNECT_HOOK" UTILS="$UTILS" "$BASH" -c '
        set -euo pipefail
        # shellcheck disable=SC1090
        source "$UTILS"
        # shellcheck disable=SC1090
        source <(sed -n "/^in_restore_grace() {\$/,/^}\$/p" "$HOOK")
        RESTORED_FILE=$WORK/run/server-route.restored
        VPN_PID_FILE=$WORK/openvpn.pid
        GRACE=90
        openvpn_is_ours() { [[ -e $STATE/ours ]]; }
        if in_restore_grace; then echo grace; else echo reconnect; fi
    ' 2>&1
}
reset_state
suspend
dhcp 172.20.10.1
out=$(dispatch wlan0 up)
check "after 41 restores the route, 50 sees the grace and does not reconnect" "$(grace_says)" \
    test "$(grace_says)" = grace
echo "$(($(date +%s) - 200)) 4242" > "$WORK/run/server-route.restored"
check "once the grace is over, 50 reconnects as before" "$(grace_says)" test "$(grace_says)" = reconnect
echo "$(date +%s) 5151" > "$WORK/run/server-route.restored"
check "a record for another OpenVPN process gives no grace" "" test "$(grace_says)" = reconnect

echo -e "${T_BLUE}Network change: a stale route through the old network's gateway${T_NC}"
reset_state
printf 'default via 192.168.1.1 dev wlan0 proto dhcp metric 600\n91.90.123.50 via 192.168.1.1 dev wlan0\n' > "$STATE/routes"
rm -f "$STATE/tunnel"
suspend
dhcp 172.20.10.1
echo '91.90.123.50 via 192.168.1.1 dev wlan0' >> "$STATE/routes"
out=$(dispatch wlan0 up)
check "up on the new network replaces the stale route" "$(cat "$STATE/routes")" \
    test "$(server_route)" = "91.90.123.50 via 172.20.10.1 dev wlan0"

echo -e "${T_BLUE}Ethernet plugged in: the kernel prefers it${T_NC}"
reset_state
echo 'default via 192.168.50.1 dev eth0 proto dhcp metric 100' >> "$STATE/routes"
out=$(dispatch eth0 up)
check "the server route moves to Ethernet (lowest metric)" "$(cat "$STATE/routes")" \
    test "$(server_route)" = "91.90.123.50 via 192.168.50.1 dev eth0"
out=$(dispatch wlan0 dhcp4-change)
check "a later wifi event does not pull it back to wifi" "$(cat "$STATE/routes")" \
    test "$(server_route)" = "91.90.123.50 via 192.168.50.1 dev eth0"

echo -e "${T_BLUE}A flapping link: the rate limit${T_NC}"
reset_state
for _ in 1 2 3 4 5; do
    suspend
    dhcp 172.20.10.1
    out=$(dispatch wlan0 up)
done
check "5 flaps within the window: 3 restores, then the rate limit" "$(cat "$STATE/calls")" \
    bash -c '[[ $(grep -c " replace " "$0") -eq 3 ]] && grep -q "rate limit" "$1"' "$STATE/calls" "$STATE/syslog"

echo -e "${T_BLUE}The tunnel lost its own routes${T_NC}"
reset_state
suspend
touch "$STATE/no_vpn_routes"
dhcp 172.20.10.1
out=$(dispatch wlan0 up)
check "no 0/1 and 128/1 through tun0: the server route is not restored, vpn reconnect is advised" \
    "$(cat "$STATE/syslog")" \
    bash -c '[[ $(grep -c " replace " "$0") -eq 0 ]] && grep -q "Fix: vpn reconnect" "$1"' "$STATE/calls" "$STATE/syslog"

echo -e "${T_BLUE}No VPN of ours, or events the hook ignores${T_NC}"
reset_state
rm -f "$STATE/ours"
suspend
dhcp 172.20.10.1
out=$(dispatch wlan0 up)
check "another program's OpenVPN: no route added" "" test "$(restores)" -eq 0
reset_state
rm -f "$WORK/openvpn.pid"
suspend
dhcp 172.20.10.1
out=$(dispatch wlan0 up)
check "no PID file: the pre-gate stops it before anything is sourced" "" \
    bash -c '[[ $(grep -c " replace " "$0") -eq 0 && ! -e $1 ]]' "$STATE/calls" "$WORK/run"
reset_state
rm -rf "$WORK/proc/4242"
suspend
dhcp 172.20.10.1
out=$(dispatch wlan0 up)
check "a stale PID file (OpenVPN gone): the pre-gate stops it before anything is sourced" "" \
    bash -c '[[ $(grep -c " replace " "$0") -eq 0 && ! -e $1 ]]' "$STATE/calls" "$WORK/run"
reset_state
suspend
dhcp 172.20.10.1
for ev in down pre-down vpn-up dhcp6-change reapply; do
    out=$(dispatch wlan0 "$ev")
done
out=$(dispatch docker0 up)
check "down, pre-down, vpn-up, dhcp6-change, reapply and docker0 up do nothing" "" test "$(restores)" -eq 0

echo
echo "Results: $TESTS_PASSED/$TESTS_RUN passed"
if [[ $TESTS_FAILED -gt 0 ]]; then
    printf '  failed: %s\n' "${FAILED_TESTS[@]}"
    exit 1
fi
exit 0
