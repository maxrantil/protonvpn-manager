#!/bin/bash
# ABOUTME: End-to-end test for #294: real OpenVPN client and server in throwaway namespaces, a simulated resume, the real 41 hook
# ABOUTME: Runs only inside unshare -rmn (no host network, no root); skips with a reason where namespaces or openvpn are missing

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
HOOK="$PROJECT_ROOT/etc/NetworkManager/dispatcher.d/41-vpn-server-route"
UTILS="$PROJECT_ROOT/src/vpn-utils"

T_GREEN='\033[1;32m'
T_RED='\033[1;31m'
T_YELLOW='\033[1;33m'
T_NC='\033[0m'

skip() {
    echo -e "${T_YELLOW}SKIP: $1${T_NC}"
    # Loud in CI, where a skip hides the end-to-end check
    [[ -n ${CI:-} ]] && echo "::warning title=server route lab skipped::$1"
    echo "Results: 0/0 passed (skipped)"
    exit 0
}

command -v openvpn > /dev/null 2>&1 || skip "openvpn is not installed"
command -v openssl > /dev/null 2>&1 || skip "openssl is not installed"
[[ -c /dev/net/tun && -r /dev/net/tun && -w /dev/net/tun ]] || skip "/dev/net/tun is not usable"
unshare -rmn true 2> /dev/null || skip "unprivileged user namespaces are not available (unshare -rmn)"

LAB=$(mktemp -d)
trap 'rm -rf "$LAB"' EXIT
cd "$LAB" || exit 1

# Throwaway certificates; each side pins the other's fingerprint
for side in server client; do
    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes \
        -keyout "$side.key" -out "$side.crt" -days 1 -subj "/CN=$side" > /dev/null 2>&1 < /dev/null ||
        skip "openssl could not make a test certificate"
done
fingerprint() { openssl x509 -in "$1" -noout -fingerprint -sha256 | cut -d= -f2; }

cat > server.conf << EOF
dev tun
proto udp
local 198.51.100.1
port 1194
topology subnet
server 10.8.0.0 255.255.255.0
push "redirect-gateway def1"
keepalive 2 8
cert $LAB/server.crt
key $LAB/server.key
dh none
peer-fingerprint $(fingerprint client.crt)
disable-dco
verb 3
EOF
# As the Proton profiles: client, persist-tun, the server by IP
cat > client.conf << EOF
client
dev tun
proto udp
remote 198.51.100.1 1194
remote 198.51.100.1 1194
nobind
persist-tun
cert $LAB/client.crt
key $LAB/client.key
peer-fingerprint $(fingerprint server.crt)
disable-dco
verb 3
EOF

# Everything below runs as the namespace's root, on its own network and
# its own /run and /usr/local/bin (tmpfs). Results: "ok <name>" or
# "fail <name>: <detail>" lines in $LAB/results.
cat > inner.sh << 'INNER'
set -u
LAB=$1 HOOK=$2 UTILS=$3
result() { echo "$1" >> "$LAB/results"; }
# The suite's ip hides tun0 (test_framework.sh); here it is the lab's own
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
pids=()
cleanup() {
    [[ -f /var/run/openvpn.pid ]] && kill "$(cat /var/run/openvpn.pid)" 2> /dev/null
    kill "${pids[@]}" 2> /dev/null
}
trap cleanup EXIT

mount -t tmpfs -o mode=755 tmpfs /run || { result "fail namespace: cannot mount /run"; exit 1; }
mount -t tmpfs -o mode=755 tmpfs /usr/local/bin || { result "fail namespace: cannot mount /usr/local/bin"; exit 1; }
install -m 755 "$UTILS" /usr/local/bin/vpn-utils

# The VPN server lives in its own network namespace behind the "router" 10.0.0.1
ip link set lo up
unshare -n sleep 600 &
server_ns=$!
pids+=("$server_ns")
# Wait (bounded) until the child is in its own network namespace
for _ in $(seq 50); do
    [[ $(readlink "/proc/$server_ns/ns/net" 2> /dev/null) != "$(readlink /proc/self/ns/net)" ]] &&
        [[ -n $(readlink "/proc/$server_ns/ns/net" 2> /dev/null) ]] && break
    sleep 0.1
done
S() { nsenter -t "$server_ns" -n -- "$@"; }
ip link add wl0 type veth peer name gw0 netns "$server_ns"
S ip link set lo up
S ip addr add 10.0.0.1/24 dev gw0
S ip link set gw0 up
S ip addr add 198.51.100.1/32 dev lo
ip addr add 10.0.0.2/24 dev wl0
ip link set wl0 up
ip route add default via 10.0.0.1 dev wl0

S openvpn --config "$LAB/server.conf" --log "$LAB/server.log" --daemon --writepid "$LAB/server.pid"
for _ in $(seq 50); do
    grep -q 'Initialization Sequence Completed' "$LAB/server.log" 2> /dev/null && [[ -s $LAB/server.pid ]] && break
    sleep 0.1
done
[[ -s $LAB/server.pid ]] || { result "fail setup: the server did not start"; exit 1; }
pids+=("$(cat "$LAB/server.pid")")

# This tool's session, as vpn-connector leaves it
mkdir -m 750 /run/protonvpn-manager-session
install -m 600 "$LAB/client.conf" /run/protonvpn-manager-session/profile.ovpn
openvpn --config /run/protonvpn-manager-session/profile.ovpn --writepid /var/run/openvpn.pid \
    --log "$LAB/client.log" --daemon
connected=""
for _ in $(seq 40); do
    grep -q 'Initialization Sequence Completed' "$LAB/client.log" 2> /dev/null && connected=1 && break
    sleep 0.5
done
[[ -n $connected ]] || { result "fail setup: the client never connected"; exit 1; }
result "ok the client connects through the server's host route"

route_dev() { ip -4 -o route get 198.51.100.1 2> /dev/null | sed -n 's/.* dev \([^ ]*\).*/\1/p'; }
tunnel_ok() { ping -c1 -W1 10.8.0.1 > /dev/null 2>&1; }

# The resume: wifi down (the kernel drops every route through it), back up
ip link set wl0 down
sleep 1
ip link set wl0 up
ip addr add 10.0.0.2/24 dev wl0 2> /dev/null
if [[ $(route_dev) == tun0 ]]; then
    result "ok after the resume the server routes into tun0 (#294)"
else
    result "fail after the resume the server routes into tun0 (#294): dev=$(route_dev)"
fi
# Negative control: without the hook the tunnel is dead
if tunnel_ok; then
    result "fail before the hook runs the tunnel is dead (negative control): it answered"
else
    result "ok before the hook runs the tunnel is dead (negative control)"
fi

# NetworkManager's up event, before DHCP put the default route back
bash "$HOOK" wl0 up
if [[ $(route_dev) == tun0 ]] && grep -q 'No uplink' /run/protonvpn-manager/server-route.log 2> /dev/null; then
    result "ok up before the default route: nothing restored, the wait logged"
else
    result "fail up before the default route: dev=$(route_dev) log=$(cat /run/protonvpn-manager/server-route.log 2> /dev/null)"
fi

# DHCP done: the default route is back, dhcp4-change runs the real hook
ip route add default via 10.0.0.1 dev wl0
bash "$HOOK" wl0 dhcp4-change
if [[ $(route_dev) == wl0 ]]; then
    result "ok dhcp4-change: the real hook restores the server route via the uplink"
else
    result "fail dhcp4-change: the real hook restores the server route: dev=$(route_dev)"
fi
grep -q 'Restored the VPN server route: 198.51.100.1 via 10.0.0.1 dev wl0' /run/protonvpn-manager/server-route.log 2> /dev/null &&
    result "ok the restore is in /run/protonvpn-manager/server-route.log" ||
    result "fail the restore is in the log: $(cat /run/protonvpn-manager/server-route.log 2> /dev/null)"

# OpenVPN recovers by itself: state polled, at most 24 ticks
recovered=""
for _ in $(seq 24); do
    tunnel_ok && recovered=1 && break
    sleep 1
done
[[ -n $recovered ]] && result "ok the tunnel answers again, with no reconnect" ||
    result "fail the tunnel answers again: $(tail -5 "$LAB/client.log" | tr '\n' '|')"

# Without this tool's OpenVPN the hook adds nothing
kill "$(cat /var/run/openvpn.pid)" 2> /dev/null
for _ in $(seq 20); do
    [[ -d /proc/$(cat /var/run/openvpn.pid) ]] || break
    sleep 0.25
done
ip route del 198.51.100.1/32 2> /dev/null
bash "$HOOK" wl0 up
if [[ -z $(ip -4 route show 198.51.100.1/32) ]]; then
    result "ok OpenVPN gone (stale PID file): the hook adds no route"
else
    result "fail OpenVPN gone: the hook added $(ip -4 route show 198.51.100.1/32)"
fi
INNER

timeout 150 unshare -rmn bash inner.sh "$LAB" "$HOOK" "$UTILS" > "$LAB/inner.out" 2>&1
rc=$?
passed=0
failed=0
while IFS= read -r line; do
    if [[ $line == ok\ * ]]; then
        passed=$((passed + 1))
        echo -e "  ${T_GREEN}✓${T_NC} ${line#ok }"
    else
        failed=$((failed + 1))
        echo -e "  ${T_RED}✗${T_NC} ${line#fail }"
    fi
done < "$LAB/results" 2> /dev/null
if [[ $rc -ne 0 && $failed -eq 0 && $passed -lt 8 ]]; then
    failed=$((failed + 1))
    echo -e "  ${T_RED}✗${T_NC} the lab stopped early (rc=$rc): $(tail -5 "$LAB/inner.out" | tr '\n' '|')"
fi
echo
echo "Results: $passed/$((passed + failed)) passed"
[[ $failed -eq 0 && $passed -ge 8 ]]
