#!/bin/bash
# ABOUTME: Tests for vpn status: the external IP comes last (#197), is an IP (#447) and never the previous connection's (#444, #446)
# ABOUTME: Runs vpn-manager's show_status functions with every dependency stubbed; nothing real is queried

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
MANAGER="$PROJECT_ROOT/src/vpn-manager"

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

# Run show_status or show_status_accessible with stubs.
# Args: $1 = function, $2 = yes | no (VPN running). Prints the output, then
# the notify_event calls as "NOTIFY: <args>".
run_status() {
    env -i PATH=/usr/bin:/bin WORK="$WORK" MANAGER="$MANAGER" RUNNING="$2" FN="$1" "$BASH" -c '
        # shellcheck disable=SC1090
        source <(sed -n "/^show_status() {\$/,/^}\$/p; /^show_status_accessible() {\$/,/^}\$/p" "$MANAGER")
        NO_COLOR=1
        RED="" GREEN="" YELLOW="" CYAN="" BOLD="" NC=""
        VPN_PID_FILE=$WORK/none.pid
        VPN_LOG_FILE=$WORK/none.log
        check_process_health() { return 2; }
        is_vpn_running() { [[ $RUNNING == yes ]]; }
        get_vpn_pid() { echo 4242; }
        get_vpn_interface() { echo tun0; }
        get_interface_ip() { echo 10.96.0.26; }
        get_vpn_gateway() { echo 10.96.0.1; }
        get_cached_external_ip() { echo 203.0.113.7; }
        show_dns_state() { echo "  DNS guard: on"; }
        show_watch_state() { :; }
        count_tunnels() { echo 1; }
        log_message() { :; }
        notify_event() { echo "NOTIFY: $*" >> "$WORK/notify"; }
        ps() { echo " 01:02"; }
        : > "$WORK/notify"
        "$FN"
        cat "$WORK/notify"
    ' 2>&1
}

# The last line of the report (before the NOTIFY lines), blank lines skipped
last_report_line() { grep -v '^NOTIFY: ' <<< "$1" | grep -v '^[[:space:]]*$' | tail -1; }

echo -e "${T_BLUE}vpn status: the external IP comes last (#197)${T_NC}"
for fn in show_status show_status_accessible; do
    for running in yes no; do
        out=$(run_status "$fn" "$running")
        check "$fn, VPN running=$running: the external IP is the last line" "$(tr '\n' '|' <<< "$out")" \
            bash -c '[[ $0 == *"203.0.113.7"* && $0 == *"External IP"* ]]' "$(last_report_line "$out")"
        check "$fn, VPN running=$running: the external IP is shown once" "" \
            test "$(grep -c '203.0.113.7' <<< "$(grep -v '^NOTIFY: ' <<< "$out")")" -eq 1
        check "$fn, VPN running=$running: the DNS state is shown" "" grep -q 'DNS guard' <<< "$out"
    done
done
out=$(run_status show_status yes)
check "show_status, connected: notify_event still gets the external IP" "$out" \
    grep -q '^NOTIFY: connection_established VPN 203.0.113.7$' <<< "$out"
out=$(run_status show_status no)
check "show_status, disconnected: notify_event still gets the external IP" "$out" \
    grep -q '^NOTIFY: status_check DISCONNECTED 203.0.113.7$' <<< "$out"
out=$(run_status show_status yes)
check "show_status, connected: process, interface and uptime are still shown" "" \
    bash -c 'grep -q "Process ID: 4242" <<< "$0" && grep -q "Interface: tun0" <<< "$0" && grep -q "Uptime: 01:02" <<< "$0"' "$out"

# --- the saved external IP belongs to one connection (#444) ---
IPT="$WORK/ip-cache"
mkdir -p "$IPT/bin" "$IPT/cache" "$IPT/net/wlan0"
echo 14 > "$IPT/net/wlan0/carrier_changes"
CACHE_FILE="$IPT/cache/external_ip.cache"
# Fake ip: route_line is the route traffic takes, links the interfaces
cat > "$IPT/bin/ip" << 'EOF'
#!/bin/bash
d=$(dirname "$0")/..
case " $* " in
    *" route get "*) [[ -s $d/route_line ]] || exit 2; cat "$d/route_line" ;;
    *" link show "*) cat "$d/links" ;;
esac
EOF
# Fake curl: counts lookups; "switch" makes the route change during one
cat > "$IPT/bin/curl" << 'EOF'
#!/bin/bash
d=$(dirname "$0")/..
echo x >> "$d/lookups"
echo "$1" > "$d/first_option"
cat "$d/answer"
[[ ! -e $d/fails ]] || exit 28
[[ ! -e $d/http_error || ${*%%--*} != *-sf* ]] || exit 22
[[ ! -e $d/switch ]] || { cat "$d/switch" > "$d/route_line"; mv "$d/switch" "$d/switched"; }
EOF
chmod +x "$IPT/bin/ip" "$IPT/bin/curl"

# on_route <route line> <interface index> <IP the lookup answers>
on_route() {
    echo "$1" > "$IPT/route_line"
    local dev=${1#* dev }
    printf '%s: %s: <UP> mtu 1420\n' 1 lo 3 wlan0 7 veth1@if6 > "$IPT/links"
    [[ $2 == 3 ]] || printf '%s: %s: <UP> mtu 1420\n' "$2" "${dev%% *}" >> "$IPT/links"
    echo "$3" > "$IPT/answer"
}
lookup() {
    env -i PATH="$IPT/bin:/usr/bin:/bin" CACHE_DIR="$IPT/cache" MANAGER="$MANAGER" \
        VPN_SYS_NET="$IPT/net" AS_ROOT="${1:-}" "$BASH" -c '
        set -euo pipefail
        # shellcheck disable=SC1090
        source <(sed -n "/^traffic_route() {\$/,/^}\$/p; /^is_ip_address() {\$/,/^}\$/p; /^lookup_external_ip() {\$/,/^}\$/p; /^get_cached_external_ip() {\$/,/^}\$/p" "$MANAGER")
        source <(sed -n "/^is_ipv4() {\$/,/^}\$/p" "${MANAGER%/*}/vpn-utils")
        root_for_user() { [[ -n $AS_ROOT ]]; }
        get_cached_external_ip
    ' 2>&1
}
lookups() { wc -l < "$IPT/lookups"; }
fresh_start() {
    : > "$IPT/lookups"
    [[ ! -e $CACHE_FILE ]] || mv "$CACHE_FILE" "$IPT/previous.cache"
}
is() { [[ $1 == "$2" ]]; }

WG='1.1.1.1 dev wgproton0 src 10.2.0.2 uid 1000 \    cache '
OVPN='1.1.1.1 via 10.96.0.1 dev tun0 src 10.96.0.12 uid 1000 \    cache '
HOME_NET='1.1.1.1 via 192.0.2.1 dev wlan0 src 192.0.2.20 uid 1000 \    cache '

echo -e "${T_BLUE}vpn status: the saved external IP is only used for the connection it was looked up on (#444)${T_NC}"
fresh_start
on_route "$OVPN" 40 203.0.113.1
out="$(lookup) $(lookup)"
check "an unchanged connection uses the saved IP" "out=$out lookups=$(lookups)" \
    is "$out $(lookups)" "203.0.113.1 203.0.113.1 1"

on_route "$WG" 41 203.0.113.2
out=$(lookup)
check "after a switch from OpenVPN to WireGuard: the new IP" "out=$out" is "$out" 203.0.113.2

on_route "$WG" 42 203.0.113.3
out=$(lookup)
check "after a switch between WireGuard servers (same interface name and address): the new IP" "out=$out" is "$out" 203.0.113.3

on_route "$HOME_NET" 3 198.51.100.9
out=$(lookup)
check "after a disconnect, or a tunnel that died: your own IP, not the VPN's" "out=$out" is "$out" 198.51.100.9

# Connected during the lookup, then disconnected: the VPN's IP must not be
# saved for the home network
fresh_start
on_route "$HOME_NET" 3 203.0.113.2
echo "$WG" > "$IPT/switch"
lookup > /dev/null
on_route "$HOME_NET" 3 198.51.100.9
out=$(lookup)
check "a lookup during which the connection changed isn't saved" "out=$out" \
    is "$out $([[ -e $IPT/switched ]] && echo switched)" "198.51.100.9 switched"

# A fixed route for the probed address hides the change in the default route
fresh_start
on_route "$HOME_NET" 3 203.0.113.2
echo '42: wgproton0: <UP> mtu 1420' >> "$IPT/links"
lookup > /dev/null
on_route "$HOME_NET" 3 198.51.100.9
out=$(lookup)
check "1.1.1.1 has its own route outside the VPN: a disconnect still counts" "out=$out" is "$out" 198.51.100.9

fresh_start
on_route "$OVPN" 40 203.0.113.1
lookup > /dev/null
echo '1.1.1.1 via 10.96.0.1 dev tun0 src 10.96.0.12 uid 1000 \    cache expires 590sec mtu 1400 ' > "$IPT/route_line"
lookup > /dev/null
check "the kernel's path MTU note is not a new connection" "lookups=$(lookups)" is "$(lookups)" 1

fresh_start
: > "$IPT/route_line"
out="$(lookup) $(lookup)"
check "no route known: looked up every time, nothing saved" "out=$out lookups=$(lookups)" \
    is "$out $(lookups) $([[ -e $CACHE_FILE ]] && echo saved)" "203.0.113.1 203.0.113.1 2 "

fresh_start
on_route "$WG" 42 203.0.113.3
echo 203.0.113.1 > "$CACHE_FILE"
out=$(lookup)
check "a cache file from an earlier version is not used" "out=$out" is "$out" 203.0.113.3

touch -d '40 seconds ago' "$CACHE_FILE"
echo 203.0.113.4 > "$IPT/answer"
out=$(lookup)
check "after 30 seconds the IP is looked up again" "out=$out" is "$out" 203.0.113.4

fresh_start
on_route "$HOME_NET" 3 198.51.100.9
lookup > /dev/null
echo 16 > "$IPT/net/wlan0/carrier_changes"
echo 198.51.100.77 > "$IPT/answer"
out=$(lookup)
check "another Wi-Fi with the same router and local address: looked up again (#446)" "out=$out" is "$out" 198.51.100.77

echo -e "${T_BLUE}vpn status: only an IP address is shown as the external IP (#447)${T_NC}"
for ip in 203.0.113.9 2001:db8::7 2001:db8:1:2:3:4:5:6 ::ffff:203.0.113.9; do
    fresh_start
    on_route "$OVPN" 40 "$ip"
    out="$(lookup) $(lookup) $(lookups)"
    check "$ip is shown and saved" "out=$out" is "$out" "$ip $ip 1"
done
for bad in '' '<html>Too many requests</html>' $'{\n  "status": 429\n}' $'203.0.113.9\e[31m' $'203.0.113.9\n203.0.113.10' \
    1.2.3 1.2.3.4.5 999.1.1.1 dead beef: 12345::1 1:2:3::4:5:6:7:8 1:2:3:4:5:6:7 1::2::3 ::ffff:999.1.1.1 1:::2 :1::2 1::2: ..... :::::; do
    fresh_start
    on_route "$OVPN" 40 "$bad"
    out="$(lookup)/$(lookup)/$(lookups)"
    check "$(printf '%q' "$bad") is neither shown nor saved" "$(printf '%q' "$out")" \
        is "$out" "Unable to determine/Unable to determine/2"
    out=$(lookup root)
    check "$(printf '%q' "$bad") isn't shown as root for a user either" "$(printf '%q' "$out")" is "$out" "Unable to determine"
done
fresh_start
on_route "$OVPN" 40 203.0.113.2
: > "$IPT/fails"
out=$(lookup)
check "an answer cut off by the timeout isn't shown" "out=$out" is "$out" "Unable to determine"
mv "$IPT/fails" "$IPT/failed"
echo 203.0.113.1 > "$IPT/answer"
out=$(lookup)
check "after a failed lookup the next one is tried at once" "out=$out" is "$out" 203.0.113.1
fresh_start
on_route "$OVPN" 40 203.0.113.5
: > "$IPT/http_error"
out=$(lookup)
check "an HTTP error counts as a failed lookup, whatever its text" "out=$out" is "$out" "Unable to determine"
mv "$IPT/http_error" "$IPT/had_http_error"
check "curl's first option is -q: it doesn't read ~/.curlrc" "$(cat "$IPT/first_option")" is "$(cat "$IPT/first_option")" -q

for body in $'\e[31mx' $'203.0.113.6\n203.0.113.7' ''; do
    fresh_start
    on_route "$OVPN" 40 203.0.113.5
    lookup > /dev/null
    printf '%s\n%s\n' "$(head -1 "$CACHE_FILE")" "$body" > "$CACHE_FILE"
    out=$(lookup)
    check "a saved $(printf '%q' "$body") isn't shown" "$(printf '%q' "$out")" is "$out $(lookups)" "203.0.113.5 2"
done
fresh_start
lookup > /dev/null
touch -d '1 hour' "$CACHE_FILE"
lookup > /dev/null
check "a saved IP dated in the future isn't used" "lookups=$(lookups)" is "$(lookups)" 2

echo
echo "Results: $TESTS_PASSED/$TESTS_RUN passed"
if [[ $TESTS_FAILED -gt 0 ]]; then
    printf '  failed: %s\n' "${FAILED_TESTS[@]}"
    exit 1
fi
exit 0
