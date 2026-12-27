#!/bin/bash
# ABOUTME: Tests for the WireGuard connect, disconnect and cleanup paths (#358, PDR-WIREGUARD D4/D9) against fakes
# ABOUTME: The real connector and vpn-manager with fake ip, wg, sudo, stat and DNS helper; nothing touches a real interface

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
SRC="$PROJECT_ROOT/src"

TESTS_RUN=0
TESTS_PASSED=0
TESTS_FAILED=0
declare -a FAILED_TESTS=()
T_GREEN='\033[1;32m'
T_RED='\033[1;31m'
T_BLUE='\033[1;34m'
T_NC='\033[0m'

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
STATE="$WORK/state"
LOG="$STATE/calls"
SESSION="$WORK/session"
LOC="$WORK/home/.config/vpn/locations"
mkdir -p "$FAKES"
PRIV="cHJpdmF0ZS1rZXktZm9yLXRlc3RzLW9ubHktMDAwMDA="
PUB="cHVibGljLWtleS1mb3ItdGVzdHMtb25seS0wMDAwMDA="

# sudo: drops -n; "install ... /dev/stdin <dst>" writes the file (the
# owner and group options are logged, not applied); anything else runs
cat > "$FAKES/sudo" << 'EOF'
#!/bin/bash
[[ $1 == -n ]] && shift
if [[ $1 == install ]]; then
    echo "sudo $*" >> "$LOG"
    shift
    mode="" dir=0 args=()
    while [[ $# -gt 0 ]]; do
        case "$1" in
            -d) dir=1 ;;
            -m) mode=$2; shift ;;
            -o | -g) shift ;;
            *) args+=("$1") ;;
        esac
        shift
    done
    if [[ $dir == 1 ]]; then mkdir -p "${args[0]}"; chmod "$mode" "${args[0]}"; exit; fi
    rm -f -- "${args[1]}"
    cat "${args[0]}" > "${args[1]}" && chmod "$mode" "${args[1]}"
    exit
fi
exec "$@"
EOF
printf '#!/bin/bash\nexit 0\n' > "$FAKES/ping"
printf '#!/bin/bash\nexit 1\n' > "$FAKES/pgrep"
# openvpn: only for the dependency check (Ubuntu keeps it in /usr/sbin,
# outside this test's PATH)
printf '#!/bin/bash\nexit 0\n' > "$FAKES/openvpn"
# resolvconf: -i lists the entries in $STATE/dns_entries; -d removes one
# (recorded in the log); anything else succeeds
cat > "$FAKES/resolvconf" << 'EOF'
#!/bin/bash
case $1 in
    -i) cat "$STATE/dns_entries" 2> /dev/null ;;
    -f) [[ $2 == -d ]] && echo "resolvconf -d $3" >> "$LOG" && sed -i "/^$3\$/d" "$STATE/dns_entries" 2> /dev/null ;;
esac
exit 0
EOF
chmod +x "$FAKES/resolvconf"
# ip: $STATE/link = wgproton0 exists; $STATE/foreign = another program's
# wireguard link wg0 exists; $STATE/link_sticks = wgproton0 can't be deleted;
# routes in $STATE/routes
cat > "$FAKES/ip" << 'EOF'
#!/bin/bash
args="$*"
echo "ip $args" >> "$LOG"
case "$args" in
    "link add wgproton0 type wireguard") [[ -e $STATE/link ]] && exit 2; touch "$STATE/link" ;;
    "link show wgproton0" | "link show dev wgproton0") [[ -e $STATE/link ]]; exit ;;
    "-o link show dev wgproton0 type wireguard")
        [[ -e $STATE/link && ! -e $STATE/not_wg ]] && echo "9: wgproton0: <UP>"
        exit 0
        ;;
    "-4 route show 149.50.216.205/32")
        grep '^149.50.216.205' "$STATE/routes" | head -1
        exit 0
        ;;
    "-d link show wgproton0")
        [[ -e $STATE/link ]] || exit 1
        if [[ -e $STATE/not_wg ]]; then echo "9: wgproton0: <UP> mtu 1500 dummy"; else echo "9: wgproton0: <UP> mtu 1420
    wireguard addrgenmode none"; fi
        exit 0
        ;;
    "link show tun0") exit 1 ;;
    "-o link show type wireguard")
        [[ -e $STATE/link ]] && echo "9: wgproton0: <POINTOPOINT,NOARP,UP> mtu 1420"
        [[ -e $STATE/foreign ]] && echo "8: wg0: <POINTOPOINT,NOARP,UP> mtu 1420"
        exit 0
        ;;
    "link del wgproton0") [[ -e $STATE/link && ! -e $STATE/link_sticks ]] || exit 1; rm -f "$STATE/link" ;;
    "link del wg0") rm -f "$STATE/foreign" ;;
    "-4 route show default" | "-4 -o route show default") echo "default via 192.0.2.1 dev wlan0 metric 600" ;;
    "-4 route replace "*) echo "${args#-4 route replace }" >> "$STATE/routes" ;;
    "-4 route del "*)
        r=${args#-4 route del }
        grep -vF -- "${r%% *}" "$STATE/routes" > "$STATE/routes.new" 2> /dev/null
        mv -f "$STATE/routes.new" "$STATE/routes"
        ;;
    "-4 -o route get "*) echo "${args##* } dev wgproton0 src 10.2.0.2" ;;
esac
exit 0
EOF
cat > "$FAKES/wg" << 'EOF'
#!/bin/bash
echo "wg $*" >> "$LOG"
[[ -e $STATE/fail_wg ]] && exit 2
[[ $* == "show wgproton0 endpoints" ]] && printf 'PUBKEY\t149.50.216.205:51820\n' && exit 0
case "$1" in
    setconf) [[ -s $3 ]] && cp "$3" "$STATE/seen_conf" ;;
    show) [[ -e $STATE/handshake ]] && printf 'PUBKEY\t%s\n' "$(date +%s)" || printf 'PUBKEY\t0\n' ;;
esac
exit 0
EOF
ln -s "$PROJECT_ROOT/tests/fakes/fake-stat-root" "$FAKES/stat"
chmod +x "$FAKES"/*
# The DNS helper: logs how it was called
cat > "$WORK/dns-helper" << 'EOF'
#!/bin/bash
echo "dns ${script_type:-} ${dev:-} ${foreign_option_1:-}" >> "$LOG"
EOF
chmod 755 "$WORK/dns-helper"

reset() {
    rm -rf "${STATE:?}" "${SESSION:?}" "${WORK:?}/home"
    mkdir -p "$STATE" "$LOC" "$WORK/home/.local/state/vpn" "$WORK/run"
    chmod 700 "$WORK/run"
    : > "$LOG"
    : > "$STATE/routes"
    touch "$STATE/handshake"
    printf '[Interface]\nPrivateKey = %s\nAddress = 10.2.0.2/32\nDNS = 10.2.0.1\n\n[Peer]\nPublicKey = %s\nAllowedIPs = 0.0.0.0/0\nEndpoint = 149.50.216.205:51820\nPersistentKeepalive = 25\n' \
        "$PRIV" "$PUB" > "$LOC/wg-SE-67.conf"
    printf 'user\npass\n' > "$WORK/home/.config/vpn/vpn-credentials.txt"
    chmod 600 "$WORK/home/.config/vpn/vpn-credentials.txt"
}

# in_env <shell code>: run with the connector or vpn-manager environment
in_env() {
    env -i PATH="$FAKES:/usr/bin:/bin" HOME="$WORK/home" XDG_RUNTIME_DIR="$WORK/run" \
        XDG_STATE_HOME="$WORK/home/.local/state" XDG_CACHE_HOME="$WORK/home/.cache" \
        XDG_CONFIG_HOME="$WORK/home/.config" VPN_SESSION_DIR="$SESSION" LOCATIONS_DIR="$LOC" \
        VPN_DNS_HELPER="$WORK/dns-helper" VPN_LOG_DIR="$WORK/home/.local/state/vpn" \
        VPN_PID_FILE="$WORK/openvpn.pid" STATE="$STATE" LOG="$LOG" WG_HANDSHAKE_TIMEOUT=2 \
        VPN_TUNNEL_WATCH="$WORK/no-tunnel-watch" VPN_TUNNEL_WATCH_PID="$WORK/no-watch.pid" \
        VPN_WATCH_STATE_FILE="$WORK/no-watch-state" \
        "$BASH" -c "$1" 2>&1
}

# connect [extra code]: connect_wireguard_profile on the test profile
connect() {
    in_env "source '$SRC/vpn-connector' > /dev/null 2>&1; set +e
        notify_event() { :; }; pkill() { :; }; apply_leak_protection() { echo leak-protection >> \"\$LOG\"; }
        save_reconnect_state() { echo \"reconnect-state \$1\" >> \"\$LOG\"; }
        kill_switch_is_on() { [[ -e \$STATE/kill_switch ]]; }
        kill_switch_run() {
            echo \"kill-switch \$*\" >> \"\$LOG\"
            [[ -e \$STATE/ks_fails ]] && return 1
            [[ \$1 == refresh && ! -e \$STATE/ks_wrong_server ]] && echo '  Allowing VPN server: 149.50.216.205 udp 51820'
            [[ \$1 == refresh ]] && echo '  Allowing VPN server: 185.159.156.180 udp 1194'
            return 0
        }
        dns_helper_usable() { return 0; }
        start_tunnel_watch() { echo watch-start >> \"\$LOG\"; }
        ${1:-}
        rc=0; connect_wireguard_profile '$LOC/wg-SE-67.conf' 1 || rc=\$?; echo rc=\$rc"
}

rec() { grep -E "^$1=" "$SESSION/vpn.state" 2> /dev/null | cut -d= -f2-; }

echo -e "${T_BLUE}Chosen explicitly (#361)${T_NC}"
reset
out=$(
    connect_custom_profile_out() { :; }
    in_env "source '$SRC/vpn-connector' > /dev/null 2>&1; set +e
        notify_event() { :; }; pkill() { :; }; apply_leak_protection() { :; }; save_reconnect_state() { :; }
        kill_switch_is_on() { return 1; }; dns_helper_usable() { return 0; }
        rc=0; connect_custom_profile '$LOC/wg-SE-67.conf' || rc=\$?; echo rc=\$rc"
)
check "vpn custom <a .conf> connects WireGuard" "$out" \
    bash -c '[[ $0 == *rc=0* && $0 == *"Connected to WireGuard wg-SE-67"* ]] && grep -q "^protocol=wireguard" "$1/vpn.state"' "$out" "$SESSION"

echo -e "${T_BLUE}A WireGuard connect${T_NC}"
reset
out=$(connect)
check "connect succeeds" "$out" grep -q '^rc=0' <<< "$out"
got="$(rec protocol) $(rec state) $(rec interface) $(rec endpoint) $(rec dns)"
check "the record says wireguard, up, wgproton0, with the endpoint and DNS" "$got" \
    test "$got" = "wireguard up wgproton0 149.50.216.205 10.2.0.1"
check "the key file went to wg setconf and is gone" "" bash -c 'grep -qF "$0" "$1" && [[ ! -e $2/wg.conf ]]' "$PRIV" "$STATE/seen_conf" "$SESSION"
check "the key file was written root-only, group root" "$(grep 'sudo install' "$LOG")" grep -q -- "-m 600 -o root -g root /dev/stdin $SESSION/wg.conf" "$LOG"
check "DNS goes through the DNS helper for wgproton0" "$(grep '^dns' "$LOG")" grep -q '^dns up wgproton0 dhcp-option DNS 10.2.0.1$' "$LOG"
check "leak protection and the reconnect state follow, as for OpenVPN" "" \
    bash -c 'grep -q leak-protection "$0" && grep -q "reconnect-state $1" "$0"' "$LOG" "$LOC/wg-SE-67.conf"
check "a WireGuard connect starts the dead-peer watcher, after the kill switch step (#390)" "$(tr '\n' '|' < "$LOG")" \
    bash -c 'grep -q "^watch-start" "$0" && [[ $(grep -nE "^(kill-switch|watch-start)" "$0" | tail -1) == *watch-start ]]' "$LOG"
check "the private key is in no log or record" "" bash -c '! grep -rqF "$0" "$1" "$2" "$3/home/.local/state"' "$PRIV" "$LOG" "$SESSION/vpn.state" "$WORK"

reset
traps=$(in_env "source '$SRC/vpn-connector' > /dev/null 2>&1; set +e
    notify_event() { :; }; pkill() { :; }; apply_leak_protection() { :; }; save_reconnect_state() { :; }
    kill_switch_is_on() { return 1; }; dns_helper_usable() { return 0; }
    trap 'echo caller-int' INT; trap 'echo caller-term' TERM
    connect_wireguard_profile '$LOC/wg-SE-67.conf' 1 > /dev/null 2>&1; trap -p INT TERM")
check "the caller's INT/TERM handlers are back after a WireGuard connect" "$traps" \
    bash -c '[[ $0 == *caller-int* && $0 == *caller-term* ]]' "$traps"

reset
mkdir -p "$SESSION"
printf 'key\n' > "$SESSION/wg.conf"
printf 'version=1\n' > "$SESSION/vpn.state"
in_env "source '$SRC/vpn-connector' > /dev/null 2>&1; set +e; cleanup_on_exit() { :; }
    WG_CONNECT_PENDING=1; handle_connect_signal TERM" > /dev/null 2>&1
check "an interrupt while a WireGuard setup is pending removes its key file and record" "" \
    bash -c '[[ ! -e $0/wg.conf && ! -e $0/vpn.state ]]' "$SESSION"

echo -e "${T_BLUE}Refusals and failures${T_NC}"
reset
touch "$STATE/kill_switch"
out=$(connect)
order=$(grep -E '^(ip link set|kill-switch|ip -4 route replace 149)' "$LOG" | tr '\n' '|')
check "with the kill switch on: it is refreshed for wgproton0 before the routes move (#359)" "$out | $order" \
    bash -c '[[ $0 == *rc=0* && $1 == "ip link set wgproton0 mtu 1420 up|kill-switch refresh|ip -4 route replace 149.50.216.205/32 via 192.0.2.1 dev wlan0|" ]]' "$out" "$order"
reset
sed -i 's/:51820$/:518200/' "$LOC/wg-SE-67.conf"
out=$(connect)
check "an invalid profile is refused before anything changes" "$out" \
    bash -c '[[ $0 != *rc=0* ]] && ! grep -q "link add" "$1" && [[ ! -e $2/vpn.state ]]' "$out" "$LOG" "$SESSION"
reset
rm -f "$STATE/handshake"
out=$(connect)
check "no handshake: rolled back, DNS put back, no record, no link" "$out | $(grep -E '^(dns|ip link)' "$LOG" | tr '\n' ' ')" \
    bash -c '[[ $0 != *rc=0* ]] && grep -q "^dns down wgproton0" "$1" && [[ ! -e $2/vpn.state && ! -e $3/link ]]' "$out" "$LOG" "$SESSION" "$STATE"
check "no handshake: the dead-peer watcher is not started (#390)" "$(cat "$LOG")" bash -c '! grep -q "^watch-start" "$0"' "$LOG"

reset
out=$(connect 'VPN_KILL_SWITCH=1')
check "--kill-switch: enabled once WireGuard is up" "$(grep kill-switch "$LOG")" \
    bash -c '[[ $0 == *rc=0* ]] && [[ $(grep kill-switch "$1" | tail -1) == "kill-switch enable" ]]' "$out" "$LOG"

reset
touch "$STATE/kill_switch" "$STATE/ks_wrong_server"
out=$(connect)
check "with the kill switch on, a refresh that does not allow the WireGuard endpoint rolls back" "$out" \
    bash -c '[[ $0 != *rc=0* && $0 == *"kill switch"* ]] && [[ ! -e $1/link && ! -e $2/vpn.state ]]' "$out" "$STATE" "$SESSION"
reset
touch "$STATE/ks_fails"
out=$(connect 'VPN_KILL_SWITCH=1')
check "--kill-switch: a failed enable is said, in the output and the log" "$out" \
    bash -c '[[ $0 == *"kill switch could not be enabled"* ]] && grep -q "kill switch could not be enabled" "$1"/home/.local/state/vpn/vpn_connect.log' "$out" "$WORK"

echo -e "${T_BLUE}One VPN at a time${T_NC}"
reset
touch "$STATE/foreign"
out=$(in_env "source '$SRC/vpn-connector' > /dev/null 2>&1; set +e; check_vpn_processes; echo rc=\$?")
check "another program's WireGuard link does not block a connect" "$out" grep -q '^rc=0' <<< "$out"
reset
touch "$STATE/link"
out=$(in_env "source '$SRC/vpn-connector' > /dev/null 2>&1; set +e; check_vpn_processes; echo rc=\$?")
check "this tool's wgproton0 blocks a second connect" "$out" grep -q '^rc=1' <<< "$out"

echo -e "${T_BLUE}Disconnect and cleanup${T_NC}"
reset
connect > /dev/null
: > "$LOG"
out=$(in_env "source '$SRC/vpn-manager' > /dev/null 2>&1; set +e; release_vpn_network_state() { echo released >> \"\$LOG\"; }; stop_vpn; echo rc=\$?")
check "vpn disconnect tears WireGuard down: DNS, routes, link, record" "$out | $(tr '\n' ' ' < "$LOG")" \
    bash -c '[[ $0 == *rc=0* ]] && grep -q "^dns down wgproton0" "$1" && grep -q "ip link del wgproton0" "$1" && [[ ! -e $2/link && ! -s $2/routes && ! -e $3/vpn.state ]]' "$out" "$LOG" "$STATE" "$SESSION"
reset
connect > /dev/null
touch "$STATE/foreign"
: > "$LOG"
out=$(in_env "source '$SRC/vpn-manager' > /dev/null 2>&1; set +e; hierarchical_process_cleanup() { return 0; }; full_cleanup; echo rc=\$?")
check "vpn cleanup removes wgproton0 and leaves another program's wg0 alone" "$out | $(grep '^ip link' "$LOG" | tr '\n' ' ')" \
    bash -c '[[ ! -e $0/link && -e $0/foreign ]] && ! grep -q "link del wg0" "$1"' "$STATE" "$LOG"
reset
mkdir -p "$SESSION"
printf 'stale key\n' > "$SESSION/wg.conf"
out=$(in_env "source '$SRC/vpn-manager' > /dev/null 2>&1; set +e; hierarchical_process_cleanup() { return 0; }; full_cleanup")
check "vpn cleanup deletes a leftover key file" "$out" test ! -e "$SESSION/wg.conf"

reset
connect > /dev/null
: > "$LOG"
out=$(in_env "source '$SRC/vpn-manager' > /dev/null 2>&1; set +e; hierarchical_process_cleanup() { return 0; }; full_cleanup")
check "vpn cleanup after a crash also removes the endpoint route the record names" "$(cat "$STATE/routes") | $(grep 'route' "$LOG" | tr '\n' ' ')" \
    bash -c '[[ ! -s $0/routes && ! -e $0/link && ! -e $1/vpn.state ]]' "$STATE" "$SESSION"
# The dead-peer watcher's reconnect runs vpn cleanup first: a WireGuard
# session's DNS entry must go with it (#387, PDR-WIREGUARD-DEAD-PEER D5)
reset
connect > /dev/null
echo wgproton0.protonvpn > "$STATE/dns_entries"
: > "$LOG"
out=$(in_env "source '$SRC/vpn-manager' > /dev/null 2>&1; set +e; hierarchical_process_cleanup() { return 0; }; full_cleanup")
check "vpn cleanup on a WireGuard session removes its DNS entry (wgproton0.protonvpn) (#387)" \
    "$(grep -E 'resolvconf|dns' "$LOG" | tr '\n' ' ') entries: $(cat "$STATE/dns_entries")" \
    bash -c '[[ ! -s $0/dns_entries && ! -e $0/link && ! -e $1/vpn.state ]]' "$STATE" "$SESSION"
# After a network change the endpoint route a teardown restores can be
# stale: the next connect (the watcher's reconnect) replaces it with one
# through the current gateway (ip route replace; the fake ip appends) (#387)
reset
echo "149.50.216.205/32 via 192.0.2.77 dev eth9" > "$STATE/routes"
: > "$LOG"
out=$(connect)
check "a stale endpoint route from before does not stop the next connect, which replaces it (#387)" \
    "$out | $(grep 'route replace 149' "$LOG")" \
    bash -c '[[ $0 == *rc=0* ]] && grep -qx "ip -4 route replace 149.50.216.205/32 via 192.0.2.1 dev wlan0" "$1"' "$out" "$LOG"
reset
touch "$STATE/link" "$STATE/not_wg"
: > "$LOG"
out=$(in_env "source '$SRC/vpn-manager' > /dev/null 2>&1; set +e; hierarchical_process_cleanup() { return 0; }; full_cleanup")
check "a link named wgproton0 that is not WireGuard is left alone" "$(grep 'link del' "$LOG")" \
    bash -c '[[ -e $0/link ]] && ! grep -q "link del wgproton0" "$1"' "$STATE" "$LOG"
reset
touch "$STATE/fail_wg"
out=$(connect)
check "a rollback before the DNS step does not run DNS down" "$(grep '^dns' "$LOG")" \
    bash -c '[[ $0 != *rc=0* ]] && ! grep -q "^dns" "$1"' "$out" "$LOG"
reset
connect > /dev/null
rm -f "$STATE/link"
: > "$LOG"
out=$(in_env "source '$SRC/vpn-manager' > /dev/null 2>&1; set +e; release_vpn_network_state() { :; }; stop_vpn")
check "a disconnect with a stale record (link gone) touches no route" "$(grep route "$LOG")" \
    bash -c '! grep -q " route " "$0" && [[ ! -e $1/vpn.state ]]' "$LOG" "$SESSION"

# wgproton0 without a session record (#422). disconnect [extra code]:
# vpn disconnect, logging the release of the kill switch and guards
disconnect() {
    : > "$LOG"
    in_env "source '$SRC/vpn-manager' > /dev/null 2>&1; set +e
        release_vpn_network_state() { echo released >> \"\$LOG\"; }
        ${1:-}
        stop_vpn; echo rc=\$?"
}
no_record() {
    reset
    connect > /dev/null
    mv "$SESSION/vpn.state" "$WORK/record.away"
}
seen() { echo "$1 | $(tr '\n' ' ' < "$LOG") | routes: $(cat "$STATE/routes")"; }
no_record
out=$(disconnect)
check "no record: vpn disconnect takes wgproton0 down, with its routes and the endpoint's" "$(seen "$out")" \
    bash -c '[[ $0 == *rc=0* && ! -e $1/link && ! -s $1/routes ]]' "$out" "$STATE"
check "no record: it says disconnected, not that nothing was running" "$out" \
    bash -c '[[ $0 == *"WireGuard disconnected"* && $0 != *"not currently running"* ]]' "$out"
check "no record: the kill switch and guards are released after the link is gone" "$(seen "$out")" \
    bash -c '[[ $(grep -nE "^ip link del wgproton0|^released" "$0" | cut -d: -f2 | tr "\n" "|") == "ip link del wgproton0|released|" ]]' "$LOG"
no_record
sed -i 's|^149.50.216.205/32 via 192.0.2.1 dev wlan0|149.50.216.205/32 via 192.0.2.77 dev eth9|' "$STATE/routes"
out=$(disconnect)
check "no record: an endpoint route of another shape is left alone" "$(seen "$out")" \
    grep -q '^149.50.216.205/32 via 192.0.2.77 dev eth9' "$STATE/routes"
no_record
touch "$STATE/link_sticks"
out=$(disconnect)
check "no record, and the link can't be removed: rc 1, says so, nothing released" "$(seen "$out")" \
    bash -c '[[ $0 == *"vpn cleanup"*"rc=1"* && $0 != *"not currently running"* && $0 != *"WireGuard disconnected"* ]] && ! grep -q "^released" "$1"' "$out" "$LOG"
check "a link that can't be removed: says what that means for the traffic and the kill switch" "$out" \
    bash -c '[[ $0 == *"outside the VPN"* && $0 == *"kill switch was not changed"* ]]' "$out"
no_record
touch "$STATE/fail_wg"
out=$(disconnect)
check "no record, and wg can't be asked: the link still goes, the endpoint route is left" "$(seen "$out")" \
    bash -c '[[ $0 == *rc=0* && ! -e $1/link ]] && grep -q "^149.50.216.205" "$1/routes"' "$out" "$STATE"
no_record
out=$(disconnect 'notify_event() { echo "notify $*" >> "$LOG"; }')
check "no record: the status bar is told it is disconnected" "$(seen "$out")" grep -q '^notify status_check DISCONNECTED' "$LOG"
no_record
printf 'version=1\nprotocol=openvpn\n' > "$SESSION/vpn.state"
out=$(disconnect)
check "another session record beside it: wgproton0 is still taken down, then released" "$(seen "$out")" \
    bash -c '[[ $0 == *"WireGuard disconnected"*"rc=0"* && ! -e $1/link && ! -s $1/routes ]] && grep -q "^released" "$2"' "$out" "$STATE" "$LOG"
no_record
touch "$STATE/foreign"
out=$(disconnect)
check "no record: another program's wg0 is left alone" "$(seen "$out")" \
    bash -c '[[ -e $0/foreign && ! -e $0/link ]]' "$STATE"
no_record
out=$(disconnect 'is_vpn_running() { [[ ! -e $STATE/ovpn_stopped ]]; }; get_vpn_pid() { echo 4242; }
    signal_openvpn_process() { touch "$STATE/ovpn_stopped"; }; wait_for_pids_exit() { return 0; }; cleanup_routes_light() { :; }')
check "no record, with an OpenVPN running too: both are stopped" "$(seen "$out")" \
    bash -c '[[ $0 == *rc=0* && ! -e $1/link && -e $1/ovpn_stopped ]]' "$out" "$STATE"
reset
connect > /dev/null
out=$(disconnect 'is_vpn_running() { [[ ! -e $STATE/ovpn_stopped ]]; }; get_vpn_pid() { echo 4242; }
    signal_openvpn_process() { touch "$STATE/ovpn_stopped"; }; wait_for_pids_exit() { return 0; }; cleanup_routes_light() { :; }')
check "with a record, and an OpenVPN running too: both are stopped before anything is released" "$(seen "$out")" \
    bash -c '[[ $0 == *rc=0* && ! -e $1/link && -e $1/ovpn_stopped ]] && grep -q "^released" "$2"' "$out" "$STATE" "$LOG"
reset
connect > /dev/null
out=$(disconnect 'is_vpn_running() { return 0; }; get_vpn_pid() { echo 4242; }
    signal_openvpn_process() { return 1; }')
check "with a record, and an OpenVPN that won't stop: rc 1, nothing released" "$(seen "$out")" \
    bash -c '[[ $0 == *rc=1* ]] && ! grep -q "^released" "$1"' "$out" "$LOG"

# A link of that name which is not WireGuard: not this tool's to remove
reset
touch "$STATE/link" "$STATE/not_wg"
out=$(disconnect)
check "a wgproton0 that isn't WireGuard: rc 1, named, left alone, nothing released" "$(seen "$out")" \
    bash -c '[[ $0 == *"not a WireGuard"*"rc=1"* && $0 != *"not currently running"* && -e $1/link ]] && ! grep -q "^released" "$2"' "$out" "$STATE" "$LOG"

reset
connect > /dev/null
touch "$STATE/not_wg"
out=$(disconnect)
check "the same with a stale WireGuard record: not called disconnected, nothing released" "$(seen "$out")" \
    bash -c '[[ $0 == *"not a WireGuard"*"rc=1"* && $0 != *"WireGuard disconnected"* && -e $1/link ]] && ! grep -q "^released" "$2"' "$out" "$STATE" "$LOG"

# After a teardown that fails, a second disconnect finishes without the
# record; keeping it would make vpn status say "connected"
reset
connect > /dev/null
touch "$STATE/link_sticks"
out=$(disconnect)
check "a failed teardown: rc 1, the key file goes, nothing released" "$(seen "$out")" \
    bash -c '[[ $0 == *rc=1* && ! -e $1/wg.conf ]] && ! grep -q "^released" "$2"' "$out" "$SESSION" "$LOG"
out=$(in_env "source '$SRC/vpn-manager' > /dev/null 2>&1; set +e; wireguard_session_up; echo up=\$?")
check "after a failed teardown, status does not call it connected" "$out" grep -q '^up=1' <<< "$out"
out=$(disconnect)
check "a second try while it still fails: rc 1 again, nothing released" "$(seen "$out")" \
    bash -c '[[ $0 == *rc=1* ]] && ! grep -q "^released" "$1"' "$out" "$LOG"
mv "$STATE/link_sticks" "$WORK/sticks.away"
out=$(disconnect)
check "a later try finishes: link and record gone, then released" "$(seen "$out")" \
    bash -c '[[ $0 == *rc=0* && ! -e $1/link && ! -s $1/routes && ! -e $2/vpn.state ]] && grep -q "^released" "$3"' "$out" "$STATE" "$SESSION" "$LOG"
# vpn cleanup, which the message above names, must not stop halfway without a
# word or call itself completed while the link is still there
for with in "with a record" "without a record"; do
    reset
    connect > /dev/null
    [[ $with == "with a record" ]] || mv "$SESSION/vpn.state" "$WORK/record.away"
    touch "$STATE/link_sticks"
    : > "$LOG"
    out=$(in_env "source '$SRC/vpn-manager' > /dev/null 2>&1
        hierarchical_process_cleanup() { return 0; }; cleanup_routes_light() { :; }
        release_vpn_network_state() { echo released >> \"\$LOG\"; }
        trap 'echo rc=\$?' EXIT; full_cleanup")
    check "vpn cleanup $with, and the link can't be removed: rc 1, the next step, nothing released" "$(seen "$out")" \
        bash -c '[[ $0 == *"ip link del wgproton0"*"rc=1"* && $0 != *"cleanup completed"* ]] && ! grep -q "^released" "$1"' "$out" "$LOG"
done
reset
out=$(disconnect)
check "no wgproton0 and no OpenVPN: not running, rc 0, leftovers released, as before" "$(seen "$out")" \
    bash -c '[[ $0 == *"not currently running"*"rc=0"* ]] && grep -q "^released" "$1"' "$out" "$LOG"
reset
out=$(in_env "source '$SRC/vpn-connector' > /dev/null 2>&1; set +e
    notify_event() { :; }; kill_switch_is_on() { return 1; }; dns_helper_usable() { return 0; }
    set -x; connect_wireguard_profile '$LOC/wg-SE-67.conf' 1")
check "under bash -x the private key never reaches the trace" "" bash -c '! grep -qF "$0" <<< "$1"' "$PRIV" "$out"

reset
connect > /dev/null
rm -f "$STATE/link"
sed -i '/0.0.0.0\/1\|128.0.0.0\/1/d' "$STATE/routes"
out=$(in_env "source '$SRC/vpn-manager' > /dev/null 2>&1; set +e; hierarchical_process_cleanup() { return 0; }; full_cleanup")
check "after a crash that also removed the link, vpn cleanup removes the endpoint route the record names (#360)" "$(cat "$STATE/routes")" \
    bash -c '! grep -q "149.50.216.205" "$0/routes" && [[ ! -e $1/vpn.state ]]' "$STATE" "$SESSION"

reset
connect > /dev/null
rm -f "$STATE/link"
sed -i -e '/0.0.0.0\/1\|128.0.0.0\/1/d' -e 's|^149.50.216.205/32 via 192.0.2.1 dev wlan0|149.50.216.205/32 via 192.0.2.77 dev eth9|' "$STATE/routes"
out=$(in_env "source '$SRC/vpn-manager' > /dev/null 2>&1; set +e; hierarchical_process_cleanup() { return 0; }; full_cleanup")
check "a /32 to the endpoint that is not this tool's shape (another gateway) is left alone" "$(cat "$STATE/routes")" \
    grep -q '149.50.216.205/32 via 192.0.2.77 dev eth9' "$STATE/routes"

echo -e "${T_BLUE}The live gate and the reconnect hook (#361)${T_NC}"
GATE="$SRC/../tests/live/wireguard-gate.sh"
watch_line=$(grep -n 'setsid' "$GATE" | head -1 | cut -d: -f1)
connect_line=$(grep -n '"$VPN" custom' "$GATE" | head -1 | cut -d: -f1)
check "the live gate arms its root watchdog before it connects" "watchdog $watch_line, connect $connect_line" \
    test "${watch_line:-999}" -lt "${connect_line:-0}"
check "the live gate never reads the profile (no key, no server address printed)" "" \
    bash -c '! grep -qE "(cat|grep|sed|awk|read)[^|]*\\\$PROFILE" "$0"' "$GATE"
check "the live gate reads ~/vpn-wg-keep once and deletes it" "" grep -q 'rm -f "$KEEP_FILE"' "$GATE"
# 50's profile check is in src/vpn-recovery (#376)
check "the reconnect hook (50) acts on WireGuard sessions too" "" \
    bash -c '! grep -q "not available for WireGuard" "$0" "$1" && grep -q "/\*\.conf)" "$1"' "$SRC/../etc/NetworkManager/dispatcher.d/50-vpn-reconnect" "$SRC/vpn-recovery"

echo -e "${T_BLUE}vpn status (#360)${T_NC}"
reset
connect > /dev/null
# Args: $1 = the snippet, $2 = shell code run before vpn-manager is sourced
# (accessible output is decided when it sources vpn-colors, #174)
status_of() {
    in_env "${2:-} source '$SRC/vpn-manager' > /dev/null 2>&1; set +e
        get_cached_external_ip() { echo 203.0.113.99; }; show_dns_state() { :; }; count_tunnels() { echo 1; }
        check_process_health() { return 0; }; notify_event() { :; }
        $1"
}
out=$(status_of show_status)
check "vpn status reports the WireGuard session: connected, server, last handshake" "$out" \
    bash -c '[[ $0 == *"CONNECTED (WireGuard)"* && $0 == *"Server: 149.50.216.205 (UDP 51820)"* && $0 == *"Last handshake: "*"s ago"* ]]' "$out"
out=$(status_of show_status 'export VPN_ACCESSIBLE_MODE=1;')
check "the accessible status says the same in plain words" "$out" \
    bash -c '[[ $0 == *"Status: Connected (WireGuard)"* && $0 == *"Server: 149.50.216.205, UDP port 51820"* ]]' "$out"
rm -f "$STATE/handshake"
out=$(status_of show_status)
check "no handshake is said, with the likely causes" "$out" grep -q 'Last handshake: none' <<< "$out"

echo -e "${T_BLUE}vpn doctor (#360)${T_NC}"
reset
connect > /dev/null
out=$(in_env "bash '$SRC/vpn-doctor' --check=process --verbose" | sed 's/\x1b\[[0-9;]*m//g')
check "vpn doctor reports the WireGuard session and its handshake" "$out" grep -q 'WireGuard session up (wgproton0), last handshake' <<< "$out"
rm -f "$STATE/handshake"
out=$(in_env "bash '$SRC/vpn-doctor' --check=process" | sed 's/\x1b\[[0-9;]*m//g')
check "vpn doctor warns of no handshake, with the likely causes" "$out" grep -q 'no handshake: the key may be expired' <<< "$out"

echo -e "${T_BLUE}Stale state${T_NC}"
reset
touch "$STATE/foreign"
out=$(in_env "source '$SRC/vpn-utils'; VPN_DIR=/nonexistent; release_vpn_network_state() { echo released >> \"\$LOG\"; }; remove_stale_server_routes() { :; }; clear_stale_vpn_state; cat \"\$LOG\"")
check "another program's WireGuard link no longer counts as this tool's VPN" "$out" grep -q released <<< "$out"
reset
touch "$STATE/link"
out=$(in_env "source '$SRC/vpn-utils'; VPN_DIR=/nonexistent; release_vpn_network_state() { echo released >> \"\$LOG\"; }; remove_stale_server_routes() { :; }; clear_stale_vpn_state; cat \"\$LOG\"")
check "wgproton0 counts as running: the protection stays" "$out" bash -c '! grep -q released <<< "$0"' "$out"

echo ""
echo "Results: $TESTS_PASSED/$TESTS_RUN passed"
if [[ $TESTS_FAILED -gt 0 ]]; then
    for t in "${FAILED_TESTS[@]}"; do echo "  ✗ $t"; done
    exit 1
fi
exit 0
