#!/bin/bash
# ABOUTME: End-to-end lab for WireGuard setup (#357, PDR-WIREGUARD §6): a real WireGuard server and wg_setup/wg_teardown
# ABOUTME: Runs only inside unshare -rmn (its own network, no root, nothing on the host); skips with a reason where unavailable

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
SRC="$PROJECT_ROOT/src"

T_GREEN='\033[1;32m'
T_RED='\033[1;31m'
T_YELLOW='\033[1;33m'
T_NC='\033[0m'

skip() {
    echo -e "${T_YELLOW}SKIP: $1${T_NC}"
    # Loud in CI, where a skip hides the end-to-end check
    [[ -n ${CI:-} ]] && echo "::warning title=WireGuard lab skipped::$1"
    echo "Results: 0/0 passed (skipped)"
    exit 0
}

command -v wg > /dev/null 2>&1 || skip "wireguard-tools (wg) is not installed"
command -v ping > /dev/null 2>&1 || skip "ping is not installed"
unshare -rmn true 2> /dev/null || skip "unprivileged user namespaces are not available (unshare -rmn)"
if ! unshare -rn ip link add wgprobe type wireguard 2> /dev/null; then
    # In CI, wireguard-tools is installed on purpose: a missing module there
    # would skip this lab for ever, so it fails instead (PDR §6)
    if [[ -n ${CI:-} ]]; then
        echo -e "${T_RED}FAIL: the wireguard kernel module is not available in CI${T_NC}"
        echo "Results: 0/1 passed"
        exit 1
    fi
    skip "the wireguard kernel module is not available"
fi

LAB=$(mktemp -d)
trap 'rm -rf "$LAB"' EXIT

# Everything below runs as the namespace's root, on its own network.
# Results: "ok <name>" or "fail <name>: <detail>" lines in $LAB/results.
cat > "$LAB/inner.sh" << 'INNER'
set -u
LAB=$1 SRC=$2
result() { echo "$1" >> "$LAB/results"; }
# Never on the host: this namespace must not be the one we started in
if [[ $(readlink /proc/self/ns/net) == "$(cat "$LAB/host_netns")" ]]; then
    result "fail isolation: the lab is in the host's network namespace"
    exit 1
fi
# The suite's ip hides wgproton0 (test_framework.sh); here it is the lab's own
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
pids=()
cleanup() { kill "${pids[@]}" 2> /dev/null; }
trap cleanup EXIT
umask 077

# The server in its own namespace behind the "router" 10.0.0.1; its public
# address 185.159.156.200 (nothing leaves this namespace; the session record
# refuses documentation addresses as an endpoint) sits on its loopback, with
# a second address .201 to test what the kill switch lets out
ip link set lo up
unshare -n sleep 300 &
server_ns=$!
pids+=("$server_ns")
for _ in $(seq 50); do
    [[ -n $(readlink "/proc/$server_ns/ns/net" 2> /dev/null) &&
        $(readlink "/proc/$server_ns/ns/net") != "$(readlink /proc/self/ns/net)" ]] && break
    sleep 0.1
done
S() { nsenter -t "$server_ns" -n -- "$@"; }
ip link add wl0 type veth peer name gw0 netns "$server_ns"
S ip link set lo up
S ip addr add 10.0.0.1/24 dev gw0
S ip link set gw0 up
S ip addr add 185.159.156.200/32 dev lo
S ip addr add 185.159.156.201/32 dev lo
ip addr add 10.0.0.2/24 dev wl0
ip link set wl0 up
ip route add default via 10.0.0.1 dev wl0

# Keys for both ends (throwaway)
wg genkey > "$LAB/server.key"
wg pubkey < "$LAB/server.key" > "$LAB/server.pub"
wg genkey > "$LAB/client.key"
wg pubkey < "$LAB/client.key" > "$LAB/client.pub"
wg genkey | wg pubkey > "$LAB/wrong.pub"
S ip link add wgs type wireguard
S wg set wgs private-key "$LAB/server.key" listen-port 51820 peer "$(cat "$LAB/client.pub")" allowed-ips 10.2.0.2/32
S ip addr add 10.2.0.1/24 dev wgs
S ip link set wgs up

# A stand-in for Tailscale: rule 5270 sends 100.100.100.100 to table 52
ip rule add pref 5270 lookup 52
ip route add 100.100.100.100/32 dev lo table 52
rules_before=$(ip rule list)

# client_conf <server public key>: the root-only key file wg_setup consumes
client_conf() {
    printf '[Interface]\nPrivateKey = %s\n\n[Peer]\nPublicKey = %s\nEndpoint = 185.159.156.200:51820\nAllowedIPs = 0.0.0.0/0\nPersistentKeepalive = 1\n' \
        "$(cat "$LAB/client.key")" "$1" > "$LAB/wg.conf"
    chmod 600 "$LAB/wg.conf"
}

# shellcheck disable=SC1091
source "$SRC/vpn-utils" && source "$SRC/vpn-wireguard" || { result "fail setup: cannot load the libraries"; exit 1; }
WG_HANDSHAKE_TIMEOUT=10
dev_of() { ip -4 -o route get "$1" 2> /dev/null | sed -n 's/.* dev \([^ ]*\).*/\1/p'; }

client_conf "$(cat "$LAB/server.pub")"
if wg_setup "$LAB/wg.conf" 185.159.156.200 51820 10.2.0.2/32 1420 10.2.0.1 2> "$LAB/setup.err"; then
    result "ok wg_setup brings the tunnel up (handshake within the timeout)"
else
    result "fail wg_setup brings the tunnel up: $(cat "$LAB/setup.err")"
fi
[[ ! -e $LAB/wg.conf ]] && result "ok the key file is gone after setup" || result "fail the key file is gone after setup"
ping -c 2 -W 2 10.2.0.1 > /dev/null 2>&1 &&
    result "ok traffic passes through the tunnel (ping 10.2.0.1)" ||
    result "fail traffic passes through the tunnel (ping 10.2.0.1)"
[[ $(dev_of 8.8.8.8) == wgproton0 ]] && result "ok the internet routes into wgproton0" ||
    result "fail the internet routes into wgproton0: dev=$(dev_of 8.8.8.8)"
[[ $(dev_of 185.159.156.200) == wl0 ]] && result "ok the endpoint routes through the uplink, not the tunnel" ||
    result "fail the endpoint routes through the uplink: dev=$(dev_of 185.159.156.200)"
[[ $(dev_of 100.100.100.100) == lo ]] && result "ok Tailscale's rule 5270 still comes first (100.100.100.100 via table 52)" ||
    result "fail Tailscale's rule 5270 still comes first: dev=$(dev_of 100.100.100.100)"
[[ $(ip rule list) == "$rules_before" ]] && result "ok setup adds no policy rules" ||
    result "fail setup adds no policy rules: $(ip rule list | tr '\n' ' ')"
ping -c 1 -W 2 -M do -s 1372 10.2.0.1 > /dev/null 2>&1 &&
    result "ok a 1400-byte packet passes (MTU 1420)" ||
    result "fail a 1400-byte packet passes (MTU 1420)"
[[ -n $(wg_handshake_age) ]] && result "ok wg_handshake_age reports the handshake" ||
    result "fail wg_handshake_age reports the handshake"

# The kill switch with WireGuard (#359): the real vpn-kill-switch, as this
# namespace's root, on its own /run and firewall. Skipped where iptables
# does not work in a namespace.
if mount -t tmpfs -o mode=755 tmpfs /run 2> /dev/null && iptables -S > /dev/null 2>&1; then
    mkdir -m 750 /run/protonvpn-manager-session
    session_record_text wireguard wgproton0 "$(date +%s)" up endpoint=185.159.156.200 port=51820 \
        address=10.2.0.2/32 dns=10.2.0.1 > /run/protonvpn-manager-session/vpn.state
    chmod 640 /run/protonvpn-manager-session/vpn.state
    mkdir -p "$LAB/home"
    # A leak path: a specific route to .201 through the uplink, outside the
    # tunnel (as a stray route or a misbehaving program would make)
    ip route add 185.159.156.201/32 via 10.0.0.1 dev wl0
    if ping -c 1 -W 2 185.159.156.201 > /dev/null 2>&1; then
        result "ok control: without the kill switch, traffic out of the uplink reaches the server side"
    else
        result "fail control: without the kill switch, traffic out of the uplink reaches the server side"
    fi
    if HOME="$LAB/home" bash "$SRC/vpn-kill-switch" enable > "$LAB/ks.out" 2>&1; then
        ping -c 1 -W 2 185.159.156.201 > /dev/null 2>&1 &&
            result "fail the kill switch blocks traffic outside the tunnel" ||
            result "ok the kill switch blocks traffic outside the tunnel"
        ping -c 2 -W 2 10.2.0.1 > /dev/null 2>&1 &&
            result "ok with the kill switch on, traffic through the tunnel passes" ||
            result "fail with the kill switch on, traffic through the tunnel passes: $(iptables -S | tr '\n' ' ')"
        HOME="$LAB/home" bash "$SRC/vpn-kill-switch" disable > /dev/null 2>&1
    else
        result "fail the kill switch enables for a WireGuard session: $(tail -3 "$LAB/ks.out" | tr '\n' ' ')"
    fi
    ip route del 185.159.156.201/32 via 10.0.0.1 dev wl0 2> /dev/null
    rm -rf /run/protonvpn-manager-session
else
    result "ok the kill switch checks (skipped: no iptables in a namespace here)"
fi

# A second setup while wgproton0 exists is refused, and leaves it up
client_conf "$(cat "$LAB/server.pub")"
if ! wg_setup "$LAB/wg.conf" 185.159.156.200 51820 10.2.0.2/32 1420 10.2.0.1 2> /dev/null &&
    ip link show wgproton0 > /dev/null 2>&1 && ping -c 1 -W 2 10.2.0.1 > /dev/null 2>&1; then
    result "ok a second setup is refused and the tunnel stays up"
else
    result "fail a second setup is refused and the tunnel stays up"
fi
rm -f "$LAB/wg.conf"

wg_teardown 185.159.156.200
if ! ip link show wgproton0 > /dev/null 2>&1 && [[ -z $(ip -4 route show 0.0.0.0/1) && -z $(ip -4 route show 185.159.156.200/32) ]]; then
    result "ok teardown leaves no interface and no routes"
else
    result "fail teardown leaves no interface and no routes: $(ip -4 route | tr '\n' ' ')"
fi
[[ $(dev_of 185.159.156.200) == wl0 && $(dev_of 8.8.8.8) == wl0 ]] && result "ok after teardown traffic takes the uplink again" ||
    result "fail after teardown traffic takes the uplink again"
wg_teardown 185.159.156.200 && result "ok a second teardown is harmless" || result "fail a second teardown is harmless"

# A wrong server key never completes a handshake: rolled back, nothing left
client_conf "$(cat "$LAB/wrong.pub")"
WG_HANDSHAKE_TIMEOUT=3
if ! wg_setup "$LAB/wg.conf" 185.159.156.200 51820 10.2.0.2/32 1420 10.2.0.1 2> "$LAB/bad.err" &&
    ! ip link show wgproton0 > /dev/null 2>&1 && [[ -z $(ip -4 route show 0.0.0.0/1) && -z $(ip -4 route show 185.159.156.200/32) ]] &&
    grep -qi handshake "$LAB/bad.err" && [[ ! -e $LAB/wg.conf ]]; then
    result "ok a wrong server key times out and rolls back completely"
else
    result "fail a wrong server key times out and rolls back: $(cat "$LAB/bad.err") $(ip -4 route | tr '\n' ' ')"
fi
INNER

readlink /proc/self/ns/net > "$LAB/host_netns"
: > "$LAB/results"
timeout 120 unshare -rmn bash "$LAB/inner.sh" "$LAB" "$SRC" > "$LAB/inner.log" 2>&1

passed=0 total=0
while IFS= read -r line; do
    total=$((total + 1))
    if [[ $line == ok\ * ]]; then
        passed=$((passed + 1))
        echo -e "  ${T_GREEN}✓${T_NC} ${line#ok }"
    else
        echo -e "  ${T_RED}✗${T_NC} ${line#fail }"
    fi
done < "$LAB/results"
if ((total == 0)); then
    echo -e "  ${T_RED}✗${T_NC} the lab produced no results"
    tail -20 "$LAB/inner.log"
    total=1
fi
echo "Results: $passed/$total passed"
((passed == total))
