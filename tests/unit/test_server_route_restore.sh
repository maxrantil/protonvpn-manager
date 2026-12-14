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

# ip (as the function calls it, with -4 -o):
# - "route get <addr>": prints $STATE/route_get.<addr>, else $STATE/route_get;
#   fails when $STATE/get_fails exists
# - "route show default dev <if>": the lines of $STATE/routes that use
#   "dev <if>", with that part removed, as the real ip prints them
# - "route replace ...": recorded in $STATE/calls; fails when
#   $STATE/replace_fails exists
cat > "$FAKES/ip" << 'EOF'
#!/bin/bash
args=" $* "
if [[ $args == *" get "* ]]; then
    [[ -e $STATE/get_fails ]] && exit 2
    addr=${*: -1}
    if [[ -f $STATE/route_get.$addr ]]; then
        cat "$STATE/route_get.$addr"
    else
        cat "$STATE/route_get" 2> /dev/null
    fi
elif [[ $args == *" replace "* || $args == *" add "* ]]; then
    echo "ip $*" >> "$STATE/calls"
    [[ -e $STATE/replace_fails ]] && exit 2
elif [[ $args =~ \ dev\ ([^ ]+)\ $ ]]; then
    dev=${BASH_REMATCH[1]}
    while IFS= read -r line; do
        [[ " $line " == *" dev $dev "* ]] || continue
        line=" $line "
        line=${line/ dev $dev / }
        line=${line# }
        echo "${line% }"
    done < "$STATE/routes"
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
    printf '91.90.123.50 via 10.96.0.1 dev tun0 src 10.96.0.26 uid 0 \\    cache \n' > "$STATE/route_get"
    printf 'default via 172.20.10.1 dev wlan0 proto dhcp src 172.20.10.5 metric 600\n' > "$STATE/routes"
}

# Run vpn_restore_server_route <iface> under set -euo pipefail with the
# session profile and tunnel pointed into the sandbox. Prints its output
# and "rc=<status>".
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
replaces() { grep -c ' replace ' "$STATE/calls" || true; }
TAB=$'\t'

# expect <name> <condition...>: passes when the condition holds; shows the
# output and the ip calls when it does not
expect() {
    local name=$1
    shift
    if "$@"; then
        test_pass "$name"
    else
        test_fail "$name" "out: ${out//$'\n'/ | } | calls: $(calls | tr '\n' '|')"
    fi
}

echo -e "${T_BLUE}vpn_restore_server_route (#294)${T_NC}"

# 1. The bug: server routed into tun0 after the wifi came back
reset_state
out=$(run_restore wlan0)
expect "re-adds the server host route via the new gateway when it routes into tun0" \
    grep -qxE 'ip -4 route replace 91\.90\.123\.50/32 via 172\.20\.10\.1 dev wlan0' "$STATE/calls"
expect "reports it as a tab-separated restored line" \
    grep -qx "restored${TAB}91.90.123.50${TAB}172.20.10.1${TAB}wlan0" <<< "$out"
expect "returns 10 when it restored a route" grep -qx 'rc=10' <<< "$out"

# 2. Duplicate remote lines (Proton lists one IP per port) give one route
expect "one route per server address, not one per remote line" test "$(replaces)" -eq 1

# 3. Nothing to do: the server already routes via the gateway
reset_state
printf '91.90.123.50 via 172.20.10.1 dev wlan0 src 172.20.10.5 uid 0 \\    cache \n' > "$STATE/route_get"
out=$(run_restore wlan0)
expect "leaves routing alone when the server already goes via the gateway (rc 0)" \
    bash -c '[[ ! -s $0 && $1 == *rc=0* ]]' "$STATE/calls" "$out"

# 4. No gateway on the interface yet
reset_state
: > "$STATE/routes"
out=$(run_restore wlan0)
expect "adds nothing when the interface has no default gateway, and says skip" \
    bash -c '[[ ! -s $0 && $1 == *rc=0* && $1 == *"skip"*"wlan0"* ]]' "$STATE/calls" "$out"

# 5. No session profile
reset_state
rm -f "$WORK/profile.ovpn"
out=$(run_restore wlan0)
expect "adds nothing without a session profile" bash -c '[[ ! -s $0 && $1 == *rc=0* ]]' "$STATE/calls" "$out"

# 6. Only IPv4 unicast literals from the profile reach ip (it runs as root)
reset_state
printf 'remote node.example.com 1194\nremote 1.2.3.4;id 80\nremote 999.1.1.1 80\nremote -x 80\nremote 2001:db8::1 1194\nremote 127.0.0.1 80\nremote 0.1.2.3 80\nremote 169.254.1.1 80\nremote 224.0.0.1 80\nremote 255.255.255.255 80\n' > "$WORK/profile.ovpn"
out=$(run_restore wlan0)
expect "ignores remote lines that are not IPv4 unicast addresses, and says skip" \
    bash -c '[[ ! -s $0 && $1 == *rc=0* && $1 == *skip* ]]' "$STATE/calls" "$out"

# 7. A hostile interface name is refused before any ip call
for bad in 'wlan0;x' '-x' 'abcdefghijklmnop' '' tun0; do
    reset_state
    out=$(run_restore "$bad")
    expect "refuses the interface name '$bad' with rc 1 and no ip call" \
        bash -c '[[ ! -s $0 && $1 == *rc=1* ]]' "$STATE/calls" "$out"
done
reset_state
out=$(run_restore abcdefghijklmno)
expect "accepts a 15-character interface name" bash -c '[[ $0 != *rc=1* ]]' "$out"

# 8. A stale route through an old gateway is replaced
reset_state
printf '91.90.123.50 via 192.168.1.1 dev wlan0 src 192.168.1.5 uid 0 \\    cache \n' > "$STATE/route_get"
out=$(run_restore wlan0)
expect "replaces a stale route through an old gateway" \
    grep -qx 'ip -4 route replace 91.90.123.50/32 via 172.20.10.1 dev wlan0' "$STATE/calls"

# 9. A route through another link is replaced
reset_state
printf '91.90.123.50 via 10.0.0.1 dev eth0 src 10.0.0.5 uid 0 \\    cache \n' > "$STATE/route_get"
out=$(run_restore wlan0)
expect "replaces a route through another link" \
    grep -qx 'ip -4 route replace 91.90.123.50/32 via 172.20.10.1 dev wlan0' "$STATE/calls"

# 10. Untrusted gateways from ip output are never used
for gw in '1.2.3.4;x' 0.0.0.0 127.0.0.1 224.0.0.1 256.1.1.1 '' 010.1.1.1x; do
    reset_state
    printf 'default via %s dev wlan0 proto dhcp metric 600\n' "$gw" > "$STATE/routes"
    out=$(run_restore wlan0)
    expect "never routes via the gateway '$gw' from ip output" \
        bash -c '[[ ! -s $0 && $1 == *rc=0* ]]' "$STATE/calls" "$out"
done

# 11. The lowest metric wins; a missing metric counts as 0
reset_state
printf 'default via 10.1.1.1 dev wlan0 proto dhcp metric 700\ndefault via 10.2.2.2 dev wlan0 proto dhcp metric 600\n' > "$STATE/routes"
out=$(run_restore wlan0)
expect "uses the default route with the lowest metric" \
    grep -q ' via 10.2.2.2 dev wlan0$' "$STATE/calls"
reset_state
printf 'default via 10.1.1.1 dev wlan0 proto dhcp metric 50\ndefault via 10.2.2.2 dev wlan0 proto static\n' > "$STATE/routes"
out=$(run_restore wlan0)
expect "a default route without a metric counts as metric 0" \
    grep -q ' via 10.2.2.2 dev wlan0$' "$STATE/calls"

# 12. A default route without a gateway (point-to-point link)
reset_state
printf 'default dev wlan0 proto static scope link metric 600\n' > "$STATE/routes"
out=$(run_restore wlan0)
expect "a default route without via means skip, no route" \
    bash -c '[[ ! -s $0 && $1 == *skip* ]]' "$STATE/calls" "$out"
reset_state
printf 'default via 172.20.10.1 dev wlan0 proto dhcp onlink metric 600\n' > "$STATE/routes"
out=$(run_restore wlan0)
expect "an onlink default route is accepted" grep -q ' via 172.20.10.1 dev wlan0$' "$STATE/calls"

# 13. Several addresses: only the one that needs it
reset_state
printf 'remote 91.90.123.50 1194\nremote 185.159.157.10 1194\n' > "$WORK/profile.ovpn"
printf '185.159.157.10 via 172.20.10.1 dev wlan0 src 172.20.10.5 uid 0 \\    cache \n' > "$STATE/route_get.185.159.157.10"
out=$(run_restore wlan0)
expect "with two servers, restores only the one that routes into the tunnel" \
    bash -c '[[ $(grep -c " replace " "$0") -eq 1 ]] && grep -q "replace 91.90.123.50/32" "$0"' "$STATE/calls"

# 14. An on-link server (same subnet, no via) is left alone
reset_state
printf '91.90.123.50 dev wlan0 src 172.20.10.5 uid 0 \\    cache \n' > "$STATE/route_get"
out=$(run_restore wlan0)
expect "leaves an on-link server alone" bash -c '[[ ! -s $0 && $1 == *rc=0* ]]' "$STATE/calls" "$out"

# 15. Profile parsing: CRLF, comments, exact key
reset_state
printf 'remote 91.90.123.50 1194\r\n# remote 8.8.8.8 53\n; remote 8.8.4.4 53\nremote-random\nremotes 9.9.9.9 53\n' > "$WORK/profile.ovpn"
out=$(run_restore wlan0)
expect "reads CRLF profiles; ignores comments and other keys" \
    bash -c '[[ $(grep -c " replace " "$0") -eq 1 ]] && grep -q "replace 91.90.123.50/32" "$0"' "$STATE/calls"

# 16. ip failures mean skip, never an abort
reset_state
touch "$STATE/get_fails"
out=$(run_restore wlan0)
expect "a failing route lookup skips the address (rc 0)" \
    bash -c '[[ ! -s $0 && $1 == *rc=0* ]]' "$STATE/calls" "$out"
reset_state
touch "$STATE/replace_fails"
out=$(run_restore wlan0)
expect "a failing replace reports failed and returns 2" \
    bash -c '[[ $0 == *"failed"$1"91.90.123.50"* && $0 == *rc=2* ]]' "$out" "$TAB"
reset_state
: > "$STATE/route_get"
out=$(run_restore wlan0)
expect "an empty route lookup skips the address" bash -c '[[ ! -s $0 && $1 == *rc=0* ]]' "$STATE/calls" "$out"
# 17. Leading zeros reach ip in plain decimal (ip may read "010" as octal)
reset_state
printf 'remote 091.090.123.050 1194\n' > "$WORK/profile.ovpn"
printf 'default via 172.020.010.001 dev wlan0 proto dhcp metric 600\n' > "$STATE/routes"
out=$(run_restore wlan0)
expect "addresses and gateways with leading zeros are passed in plain decimal" \
    grep -qx 'ip -4 route replace 91.90.123.50/32 via 172.20.10.1 dev wlan0' "$STATE/calls"

# 18. A metric too long to be a number is the worst, never metric 0
reset_state
printf 'default via 10.1.1.1 dev wlan0 proto dhcp metric 42949672950000000000\ndefault via 10.2.2.2 dev wlan0 proto dhcp metric 600\n' > "$STATE/routes"
out=$(run_restore wlan0)
expect "a metric of 20 digits never wins over metric 600" grep -q ' via 10.2.2.2 dev wlan0$' "$STATE/calls"

# 19. default_routes: the one parser for default routes (shared with the hook)
run_snippet() {
    env -i PATH="$FAKES:$SYSBIN" STATE="$STATE" VPN_UTILS="$VPN_UTILS" "$BASH" -c '
        set -euo pipefail
        # shellcheck disable=SC1090
        source "$VPN_UTILS"
        '"$1" 2>&1
}
reset_state
printf 'default via 172.20.10.1 dev wlan0 proto dhcp src 172.20.10.5 metric 600\ndefault via 192.168.050.001 dev eth1 proto dhcp metric 100\ndefault dev ppp0 scope link\ndefault via 1.2.3.4;x dev eth2 metric 5\ndefault via 10.0.0.1 dev -x metric 1\ndefault via 10.9.9.9 dev eth3 onlink\n' > "$STATE/routes"
out=$(run_snippet 'default_routes')
expect "default_routes lists usable routes as metric, dev, gateway (tab-separated)" \
    test "$out" = "600${TAB}wlan0${TAB}172.20.10.1"$'\n'"100${TAB}eth1${TAB}192.168.50.1"$'\n'"0${TAB}eth3${TAB}10.9.9.9"
out=$(run_snippet 'default_routes eth1')
expect "default_routes <iface> fills in the device ip leaves out" \
    test "$out" = "100${TAB}eth1${TAB}192.168.50.1"
out=$(run_snippet 'default_routes "-x"')
expect "default_routes refuses an invalid interface filter" test -z "$out"

echo
echo "Tests run: $TESTS_RUN, passed: $TESTS_PASSED, failed: $TESTS_FAILED"
if [[ $TESTS_FAILED -gt 0 ]]; then
    printf '  failed: %s\n' "${FAILED_TESTS[@]}"
    exit 1
fi
exit 0
