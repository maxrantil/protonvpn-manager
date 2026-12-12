#!/bin/bash
# ABOUTME: Tests for vpn_restore_server_route (vpn-utils): after a wifi reconnect, re-add the VPN server's host route (#294)
# ABOUTME: Runs against a fake ip; nothing touches the real routing table

# Background (#294): the wifi reconnect on resume drops OpenVPN's
# "<server>/32 via <gateway>" route. With persist-tun, OpenVPN keeps tun0 and
# its 0/1 + 128/1 routes across its restart and never re-adds that route, so
# its own packets to the server loop into tun0 and nothing comes back.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
VPN_UTILS="$PROJECT_ROOT/src/vpn-utils"

TESTS_RUN=0
TESTS_PASSED=0
TESTS_FAILED=0
declare -a FAILED_TESTS=()

T_GREEN='\033[1;32m'
T_RED='\033[1;31m'
T_BLUE='\033[1;34m'
T_NC='\033[0m'

test_pass() {
    TESTS_RUN=$((TESTS_RUN + 1))
    TESTS_PASSED=$((TESTS_PASSED + 1))
    echo -e "  ${T_GREEN}✓${T_NC} $1"
}

test_fail() {
    TESTS_RUN=$((TESTS_RUN + 1))
    TESTS_FAILED=$((TESTS_FAILED + 1))
    FAILED_TESTS+=("$1")
    echo -e "  ${T_RED}✗${T_NC} $1"
    [[ -n "${2:-}" ]] && echo -e "    $2"
}

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# Sandbox: the fake ip plus every system tool except those that touch the
# network, the firewall or privileges
FAKES="$WORK/fakes"
SYSBIN="$WORK/sysbin"
STATE="$WORK/state"
mkdir -p "$FAKES" "$SYSBIN"
ln -s /usr/bin/* "$SYSBIN"/ 2> /dev/null
for tool in ip iptables ip6tables nft sudo doas su pkexec openvpn nmcli resolvconf; do
    rm -f "$SYSBIN/$tool"
done

# ip: "route get" prints $STATE/route_get; a route change (add/replace) is
# recorded in $STATE/calls; any other route listing prints $STATE/routes
cat > "$FAKES/ip" << 'EOF'
#!/bin/bash
args=" $* "
if [[ $args == *" get "* ]]; then
    cat "$STATE/route_get" 2> /dev/null
elif [[ $args == *" replace "* || $args == *" add "* ]]; then
    echo "ip $*" >> "$STATE/calls"
elif [[ $args == *" route "* ]]; then
    cat "$STATE/routes" 2> /dev/null
fi
exit 0
EOF
chmod +x "$FAKES/ip"

# Fresh state as after a resume: the session profile names the server, the
# server routes into the dead tunnel, wlan0 is back with a default route
reset_state() {
    rm -rf "$STATE"
    mkdir -p "$STATE"
    touch "$STATE/calls"
    printf 'client\ndev tun\nremote 91.90.123.50 51820\nremote 91.90.123.50 1194\npersist-tun\n' > "$WORK/profile.ovpn"
    printf '91.90.123.50 via 10.96.0.1 dev tun0 src 10.96.0.26 uid 0\n    cache\n' > "$STATE/route_get"
    printf 'default via 172.20.10.1 dev wlan0 proto dhcp src 172.20.10.5 metric 600\n' > "$STATE/routes"
}

# Run vpn_restore_server_route <iface> under set -euo pipefail with the
# session profile and tunnel pointed into the sandbox. Prints "rc=<status>".
run_restore() {
    env -i PATH="$FAKES:$SYSBIN" STATE="$STATE" VPN_UTILS="$VPN_UTILS" WORK="$WORK" \
        IFACE="$1" "$BASH" -c '
        set -euo pipefail
        # shellcheck disable=SC1090
        source "$VPN_UTILS"
        VPN_SESSION_PROFILE="$WORK/profile.ovpn"
        VPN_TUNNEL_INTERFACE=tun0
        rc=0
        vpn_restore_server_route "$IFACE" || rc=$?
        echo "rc=$rc"
    ' 2>&1
}

calls() { cat "$STATE/calls"; }

echo -e "${T_BLUE}vpn_restore_server_route (#294)${T_NC}"

# 1. The bug: server routed into tun0 after the wifi came back
reset_state
out=$(run_restore wlan0)
if grep -qE '^ip (-4 )?route replace 91\.90\.123\.50(/32)? via 172\.20\.10\.1 dev wlan0' "$STATE/calls"; then
    test_pass "re-adds the server host route via the new gateway when it routes into tun0"
else
    test_fail "re-adds the server host route via the new gateway when it routes into tun0" \
        "out: $out | calls: $(calls)"
fi

# 2. Duplicate remote lines (Proton lists one IP per port) give one route
if [[ $(grep -c ' replace ' "$STATE/calls") -eq 1 ]]; then
    test_pass "one route per server address, not one per remote line"
else
    test_fail "one route per server address, not one per remote line" "calls: $(calls)"
fi

# 3. Nothing to do: the server already routes outside the tunnel
reset_state
printf '91.90.123.50 via 172.20.10.1 dev wlan0 src 172.20.10.5 uid 0\n' > "$STATE/route_get"
out=$(run_restore wlan0)
if [[ ! -s $STATE/calls && $out == *rc=0* ]]; then
    test_pass "leaves routing alone when the server is reachable outside the tunnel"
else
    test_fail "leaves routing alone when the server is reachable outside the tunnel" "out: $out | calls: $(calls)"
fi

# 4. No gateway on the interface yet: nothing to route through
reset_state
: > "$STATE/routes"
out=$(run_restore wlan0)
if [[ ! -s $STATE/calls && $out == *rc=0* ]]; then
    test_pass "adds nothing when the interface has no default gateway"
else
    test_fail "adds nothing when the interface has no default gateway" "calls: $(calls)"
fi

# 5. No session profile (VPN not started by this tool): nothing to do
reset_state
rm -f "$WORK/profile.ovpn"
out=$(run_restore wlan0)
if [[ ! -s $STATE/calls && $out == *rc=0* ]]; then
    test_pass "adds nothing without a session profile"
else
    test_fail "adds nothing without a session profile" "calls: $(calls)"
fi

# 6. Only IPv4 literals from the profile reach ip (it runs as root)
reset_state
printf 'remote node.example.com 1194\nremote 1.2.3.4;id 80\nremote 999.1.1.1 80\nremote -x 80\n' > "$WORK/profile.ovpn"
out=$(run_restore wlan0)
if [[ ! -s $STATE/calls && $out == *rc=0* ]]; then
    test_pass "ignores remote lines that are not IPv4 addresses"
else
    test_fail "ignores remote lines that are not IPv4 addresses" "calls: $(calls)"
fi

# 7. A hostile interface name is refused
reset_state
out=$(run_restore 'wlan0;x')
if [[ ! -s $STATE/calls && $out == *rc=* && $out != *rc=127* ]]; then
    test_pass "refuses an invalid interface name"
else
    test_fail "refuses an invalid interface name" "calls: $(calls)"
fi

echo
echo "Tests run: $TESTS_RUN, passed: $TESTS_PASSED, failed: $TESTS_FAILED"
if [[ $TESTS_FAILED -gt 0 ]]; then
    printf '  failed: %s\n' "${FAILED_TESTS[@]}"
    exit 1
fi
exit 0
