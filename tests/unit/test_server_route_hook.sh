#!/bin/bash
# ABOUTME: Tests for the 41-vpn-server-route dispatcher hook (#294): events, trust, locks, uplink, rate limit, logging
# ABOUTME: The hook's functions run against a stateful fake ip, fake stat/logger and a real flock; no network is touched

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
HOOK="$PROJECT_ROOT/etc/NetworkManager/dispatcher.d/41-vpn-server-route"
UTILS="$PROJECT_ROOT/src/vpn-utils"
RECONNECT_HOOK="$PROJECT_ROOT/etc/NetworkManager/dispatcher.d/50-vpn-reconnect"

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

# check <name> <detail> <command...>: passes when the command succeeds
check() {
    local name=$1 detail=$2
    shift 2
    if "$@"; then
        test_pass "$name"
    else
        test_fail "$name" "$detail"
    fi
}

if [[ ! -f $HOOK ]]; then
    test_fail "the hook exists at etc/NetworkManager/dispatcher.d/41-vpn-server-route"
    echo "Results: $TESTS_PASSED/$TESTS_RUN passed"
    exit 1
fi

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# Sandbox: the fakes plus every system tool except those that touch the
# network, the firewall or privileges
FAKES="$WORK/fakes"
SYSBIN="$WORK/sysbin"
STATE="$WORK/state"
mkdir -p "$FAKES" "$SYSBIN"
ln -s /usr/bin/* "$SYSBIN"/ 2> /dev/null
for tool in iptables ip6tables nft ip sudo doas su pkexec resolvconf nmcli tailscale openvpn \
    logger stat runuser setpriv; do
    rm -f "$SYSBIN/$tool"
done

# ip: tests/fakes/fake-ip-routes, a stateful routing table in $STATE/routes
# ($STATE/tunnel: OpenVPN's /1 routes send everything into tun0; replaces
# are recorded in $STATE/calls, with "fd9-open" when the lock fd leaked)
ln -s "$PROJECT_ROOT/tests/fakes/fake-ip-routes" "$FAKES/ip"
# stat: tests/fakes/fake-stat-root, owner 0 unless the path is in $STATE/not_root
ln -s "$PROJECT_ROOT/tests/fakes/fake-stat-root" "$FAKES/stat"
# logger: appends the message to $STATE/syslog
cat > "$FAKES/logger" << 'EOF'
#!/bin/bash
[[ $1 == -t ]] && shift 2
[[ $1 == -- ]] && shift
echo "$*" >> "$STATE/syslog"
EOF
chmod +x "$FAKES/logger"
SANDBOX_PATH="$FAKES:$SYSBIN"

# Fresh state as after a resume: this tool's OpenVPN runs, the session is
# trusted, the server routes into the dead tunnel, wlan0 is back with its
# gateway; docker0 is up too (virtual)
reset_state() {
    rm -rf "${STATE:?}" "${WORK:?}/run" "${WORK:?}/session" "${WORK:?}/sys"
    mkdir -p "$STATE" "$WORK/sys" "$WORK/sys/docker0" "$WORK/sys/tun0" "$WORK/sys/lo"
    mkdir -m 750 "$WORK/session"
    printf 'client\nremote 91.90.123.50 1194\nremote 91.90.123.50 80\npersist-tun\n' > "$WORK/session/profile.ovpn"
    chmod 600 "$WORK/session/profile.ovpn"
    printf 'default via 172.20.10.1 dev wlan0 proto dhcp metric 600\ndefault via 172.17.0.1 dev docker0 metric 50\n' > "$STATE/routes"
    touch "$STATE/tunnel" "$STATE/ours" "$STATE/calls" "$STATE/syslog"
    echo 4242 > "$WORK/openvpn.pid"
}

# Run the hook's run_hook as the hook does (set -euo pipefail), with its
# constants pointed into the sandbox and openvpn_is_ours stubbed by
# $STATE/ours. $1 (optional): a command run first in the same shell.
# Prints "rc=<status>".
run_hook_fn() {
    env -i PATH="$SANDBOX_PATH" STATE="$STATE" WORK="$WORK" HOOK="$HOOK" UTILS="$UTILS" \
        PRE="${1:-:}" "$BASH" -c '
        set -euo pipefail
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
        eval "$PRE"
        rc=0
        run_hook || rc=$?
        echo "rc=$rc"
    ' 2>&1
}

# Call one of the hook's functions in the sandbox: fn <name> [args...]
fn() {
    env -i PATH="$SANDBOX_PATH" STATE="$STATE" WORK="$WORK" HOOK="$HOOK" UTILS="$UTILS" \
        "$BASH" -c '
        set -euo pipefail
        # shellcheck disable=SC1090
        source "$UTILS"
        # shellcheck disable=SC1090
        source <(sed -n "/^[a-z_]*() {\$/,/^}\$/p" "$HOOK")
        SYS_VIRTUAL_NET=$WORK/sys
        VPN_TUNNEL_INTERFACE=tun0
        "$@"
    ' _ "$@" 2>&1
}

restores() { grep -c ' replace ' "$STATE/calls" || true; }
server_route() { grep '^91.90.123.50 via ' "$STATE/routes" || true; }

echo -e "${T_BLUE}Shape of the hook${T_NC}"
test_shape() {
    check "the hook is executable" "" test -x "$HOOK"
    check "it starts with the ABOUTME pair" "" test "$(sed -n '2,3p' "$HOOK" | grep -c '^# ABOUTME:')" -eq 2
    check "it runs under set -euo pipefail" "" grep -qx 'set -euo pipefail' "$HOOK"
    check "it sets a fixed PATH" "" grep -qx 'PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin' "$HOOK"
    check "it sources vpn-utils only from /usr/local/bin" "" \
        bash -c 'grep -qx "VPN_DIR=/usr/local/bin" "$0" && [[ $(grep -c "^source " "$0") -eq 1 ]] && grep -qx "source \"\$VPN_DIR/vpn-utils\"" "$0"' "$HOOK"
    check "vpn-utils is sourced only when root-owned and not writable by others" "" \
        grep -qx 'root_owned_safe "$VPN_DIR" \&\& root_owned_safe "$VPN_DIR/vpn-utils" || exit 0' "$HOOK"
    check "it has no environment overrides (no \${VAR:-...} but \$1 and \$2)" "$(grep -n '\${[A-Za-z_]*:-' "$HOOK")" \
        bash -c '[[ -z $(grep -E "\\$\\{[A-Za-z_][A-Za-z0-9_]*:-" "$0" | grep -vE "^(INTERFACE|ACTION)=\"\\$\\{[12]:-\\}\"$") ]]' "$HOOK"
    local event_line gate_line source_line guard_line
    event_line=$(grep -n '^event_ok ' "$HOOK" | head -1 | cut -d: -f1)
    gate_line=$(grep -n '^pre_gate ' "$HOOK" | head -1 | cut -d: -f1)
    source_line=$(grep -n '^source ' "$HOOK" | head -1 | cut -d: -f1)
    guard_line=$(grep -nE '^(if ! )?declare -F ' "$HOOK" | head -1 | cut -d: -f1)
    check "the event is checked, then the pre-gate, before vpn-utils is sourced" \
        "event=$event_line gate=$gate_line source=$source_line" \
        test -n "$event_line" -a -n "$gate_line" -a -n "$source_line" \
        -a "${event_line:-0}" -lt "${gate_line:-0}" -a "${gate_line:-0}" -lt "${source_line:-0}"
    check "the pre-gate uses the fixed PID file, session dir and /proc" "" \
        grep -qx 'pre_gate /var/run/openvpn.pid /run/protonvpn-manager-session /proc || exit 0' "$HOOK"
    check "the version-skew guard names every vpn-utils function the hook needs" "" \
        bash -c 'g=$(sed -n "/^if ! declare -F /,/> \/dev\/null/p" "$0"); for f in openvpn_is_ours vpn_restore_server_route default_routes path_private run_dir_private rate_exceeded rate_record is_unicast_ipv4 is_ipv4 ipv4_canonical root_log_append; do grep -qw "$f" <<< "$g" || exit 1; done' "$HOOK"
    check "logger runs under a timeout (a stalled syslog can't hold up NetworkManager)" "" \
        bash -c 'grep -q "timeout [0-9] logger " "$0" && ! grep -qE "^\s+logger " "$0"' "$HOOK"
    check "a version-skew guard follows the source line" "guard=$guard_line source=$source_line" \
        test -n "$guard_line" -a "${guard_line:-0}" -gt "${source_line:-0}" -a "${guard_line:-0}" -le "$((${source_line:-0} + 3))"
    local name value line
    for name in RUN_DIR=/run/protonvpn-manager SESSION_DIR=/run/protonvpn-manager-session \
        VPN_PID_FILE=/var/run/openvpn.pid VPN_TUNNEL_INTERFACE=tun0 VPN_PROC_DIR=/proc \
        SYS_VIRTUAL_NET=/sys/devices/virtual/net; do
        value=${name#*=}
        line=$(grep -nxF "${name%%=*}=$value" "$HOOK" | head -1 | cut -d: -f1)
        check "the hook sets ${name%%=*}=$value" "line=$line" test -n "$line"
    done
    for name in RUN_DIR SESSION_DIR VPN_PID_FILE VPN_TUNNEL_INTERFACE VPN_PROC_DIR; do
        line=$(grep -n "^$name=" "$HOOK" | head -1 | cut -d: -f1)
        check "$name is set after sourcing vpn-utils" "line=$line source=$source_line" \
            test -n "$line" -a "${line:-0}" -gt "${source_line:-0}"
    done
    check "the hook ends by running run_hook and exiting 0" "" \
        bash -c '[[ $(grep -vE "^\s*(#|$)" "$0" | tail -2 | tr "\n" " ") == "run_hook exit 0 " ]]' "$HOOK"
}
test_shape

echo -e "${T_BLUE}Events (event_ok)${T_NC}"
test_events() {
    reset_state
    local ev
    for ev in up dhcp4-change; do
        check "$ev on wlan0 is handled" "" fn event_ok wlan0 "$ev"
    done
    check "connectivity-change is handled, whatever \$1 holds" "" fn event_ok '' connectivity-change
    check "connectivity-change with a hostile \$1 is still only a trigger" "" fn event_ok 'x;id' connectivity-change
    for ev in down pre-down pre-up dhcp6-change reapply vpn-up vpn-down hostname dns-change ''; do
        check "the event '$ev' is ignored" "" bash -c '! fn event_ok wlan0 "$0" > /dev/null' "$ev"
    done
    local ifc
    for ifc in lo tun0 tun1 tap0 docker0 'wlan0;x' -x '' abcdefghijklmnop; do
        check "up on '$ifc' is ignored" "" bash -c '! fn event_ok "$0" up > /dev/null' "$ifc"
    done
    check "up on eth0 (not virtual) is handled" "" fn event_ok eth0 up
}
export -f fn
export HOOK UTILS STATE WORK SANDBOX_PATH
test_events

echo -e "${T_BLUE}Pre-gate (before sourcing)${T_NC}"
test_pre_gate() {
    reset_state
    echo 4242 > "$WORK/pid"
    mkdir -p "$WORK/proc/4242"
    check "passes with a live PID in the PID file and the session dir" "" \
        fn pre_gate "$WORK/pid" "$WORK/session" "$WORK/proc"
    echo 4343 > "$WORK/dead.pid"
    check "stops when the PID file names a process that is gone (stale)" "" \
        bash -c '! fn pre_gate "$0/dead.pid" "$0/session" "$0/proc" > /dev/null' "$WORK"
    printf '4242;id\n' > "$WORK/odd.pid"
    check "stops when the PID file holds more than a number" "" \
        bash -c '! fn pre_gate "$0/odd.pid" "$0/session" "$0/proc" > /dev/null' "$WORK"
    check "stops without a PID file" "" bash -c '! fn pre_gate "$0/nopid" "$0/session" "$0/proc" > /dev/null' "$WORK"
    : > "$WORK/empty.pid"
    check "stops with an empty PID file" "" bash -c '! fn pre_gate "$0/empty.pid" "$0/session" "$0/proc" > /dev/null' "$WORK"
    check "stops without the session dir" "" bash -c '! fn pre_gate "$0/pid" "$0/nosession" "$0/proc" > /dev/null' "$WORK"
    ln -sf "$WORK/pid" "$WORK/link.pid"
    check "stops with a symlinked PID file" "" bash -c '! fn pre_gate "$0/link.pid" "$0/session" "$0/proc" > /dev/null' "$WORK"
    check "the pre-gate forks nothing (bash tests only)" "" \
        bash -c '! sed -n "/^pre_gate() {\$/,/^}\$/p" "$0" | grep -qE "\\$\\(|stat|cat |head "' "$HOOK"
}
test_pre_gate

echo -e "${T_BLUE}Uplink (pick_uplink)${T_NC}"
test_uplink() {
    reset_state
    check "wlan0 is the uplink (docker0 has a lower metric but is virtual)" "" \
        test "$(fn pick_uplink)" = wlan0
    printf 'default via 172.20.10.1 dev wlan0 proto dhcp metric 600\ndefault via 192.168.1.1 dev eth0 proto dhcp metric 100\n' > "$STATE/routes"
    check "wifi and Ethernet both up: the lowest metric wins (eth0)" "" test "$(fn pick_uplink)" = eth0
    printf 'default via 192.168.1.1 dev eth0 proto dhcp metric 100\ndefault via 172.20.10.1 dev wlan0 proto dhcp metric 600\n' > "$STATE/routes"
    check "the same with the routes listed the other way round" "" test "$(fn pick_uplink)" = eth0
    check "pick_uplink uses the shared default_routes parser" "" \
        bash -c 'sed -n "/^pick_uplink() {\$/,/^}\$/p" "$0" | grep -q default_routes' "$HOOK"
    printf 'default via 172.20.10.1 dev wlan0 proto dhcp metric 600\ndefault dev ppp0 scope link metric 10\n' > "$STATE/routes"
    check "a default route without a gateway is not an uplink" "" test "$(fn pick_uplink)" = wlan0
    printf 'default via 10.96.0.1 dev tun0 metric 1\ndefault via 1.2.3.4;x dev eth0 metric 5\n' > "$STATE/routes"
    check "the tunnel and a hostile gateway are never the uplink" "" bash -c '[[ -z $(fn pick_uplink) ]]'
    : > "$STATE/routes"
    check "no default route: no uplink" "" bash -c '[[ -z $(fn pick_uplink) ]]'
}
test_uplink

echo -e "${T_BLUE}run_hook: the resume case${T_NC}"
test_resume() {
    local out
    reset_state
    out=$(run_hook_fn)
    check "restores the server route via the wifi gateway" "$out; $(cat "$STATE/calls")" \
        test "$(server_route)" = "91.90.123.50 via 172.20.10.1 dev wlan0"
    check "exactly one replace for the duplicate remote lines" "$(cat "$STATE/calls")" test "$(restores)" -eq 1
    check "the lock fd does not leak into ip" "$(cat "$STATE/calls")" bash -c '! grep -q fd9-open "$0"' "$STATE/calls"
    check "the restore is logged to syslog" "$(cat "$STATE/syslog")" \
        grep -q 'Restored the VPN server route: 91.90.123.50 via 172.20.10.1 dev wlan0' "$STATE/syslog"
    check "and to the private log file, mode 600" "$(cat "$WORK/run/server-route.log" 2> /dev/null)" \
        bash -c 'grep -q "Restored the VPN server route" "$0" && [[ $(stat -c %a "$0") == 600 ]]' "$WORK/run/server-route.log"
    check "the restore is recorded for the rate limit" "" test -s "$WORK/run/server-route.times"
    check "run_hook returns 0" "$out" grep -qx 'rc=0' <<< "$out"

    out=$(run_hook_fn)
    check "a second event finds nothing to do: no replace, no log line" \
        "$(cat "$STATE/calls")" \
        bash -c '[[ $(grep -c " replace " "$0") -eq 1 && $(grep -c "Restored" "$1") -eq 1 ]]' "$STATE/calls" "$STATE/syslog"
    check "a no-op run is not recorded" "" test "$(wc -l < "$WORK/run/server-route.times")" -eq 1
}
test_resume

echo -e "${T_BLUE}run_hook: the restore record for 50-vpn-reconnect (#308)${T_NC}"
test_restore_record() {
    local out rec="$WORK/run/server-route.restored"
    reset_state
    out=$(run_hook_fn)
    check "a restore writes \"<epoch> <OpenVPN PID>\" to server-route.restored, mode 600" "$(cat "$rec" 2> /dev/null)" \
        bash -c '[[ $(cat "$0") =~ ^[0-9]+\ 4242$ && $(stat -c %a "$0") == 600 ]]' "$rec"
    # With a session record (#356), the record names the session's start,
    # which 50 compares the same way, whatever the protocol
    reset_state
    out=$(run_hook_fn 'session_record_load() { SESSION_RECORD=([version]=1 [protocol]=openvpn [interface]=tun0 [started]=1797400000 [state]=up); }')
    check "with a session record, the restore names the session's start, not the PID" "$(cat "$rec" 2> /dev/null)" \
        bash -c '[[ $(cat "$0") =~ ^[0-9]+\ 1797400000$ ]]' "$rec"
    # ...and the hook watches the record's tunnel: routes through tun0 do not
    # count for a session on tun3
    reset_state
    out=$(run_hook_fn 'session_record_load() { SESSION_RECORD=([version]=1 [protocol]=openvpn [interface]=tun3 [started]=1797400000 [state]=up); }')
    check "the tunnel watched is the record's (tun3), not a fixed tun0" "$out $(restores)" test "$(restores)" = 0
    # A WireGuard session (#360): trusted through its record (no
    # profile.ovpn), the endpoint restored
    reset_state
    rm -f "$WORK/session/profile.ovpn"
    touch "$STATE/wg_tunnel"
    out=$(run_hook_fn 'session_record_load() { SESSION_RECORD=([version]=1 [protocol]=wireguard [interface]=wgproton0 [started]=1797400000 [state]=up [endpoint]=91.90.123.77 [port]=51820 [address]=10.2.0.2/32 [dns]=10.2.0.1); }; wg_is_ours() { true; }')
    check "a WireGuard session: its endpoint is restored (trusted through the record)" "$out $(grep replace "$STATE/calls")" \
        grep -q 'replace 91.90.123.77/32 via 172.20.10.1 dev wlan0' "$STATE/calls"
    reset_state
    rm -f "$WORK/session/profile.ovpn"
    touch "$STATE/wg_tunnel"
    out=$(run_hook_fn "session_record_load() { SESSION_RECORD=([version]=1 [protocol]=wireguard [interface]=wgproton0 [started]=\$(date +%s) [state]=pending [endpoint]=91.90.123.77 [port]=51820 [address]=10.2.0.2/32 [dns]=10.2.0.1); }; wg_is_ours() { true; }")
    check "a WireGuard setup in progress (pending, under 15 s) is left alone" "$out $(restores)" test "$(restores)" = 0
    rm -f "$STATE/wg_tunnel"
    reset_state
    out=$(run_hook_fn)
    local first
    first=$(cat "$rec")
    rm -f "$WORK/run/server-route.times"
    suspend_route() { grep -v '^91.90.123.50 ' "$STATE/routes" > "$STATE/routes.new" || true; mv "$STATE/routes.new" "$STATE/routes"; }
    suspend_route
    out=$(run_hook_fn)
    check "a second restore soon after, same OpenVPN: the record is not re-armed" "" test "$(cat "$rec")" = "$first"
    reset_state
    touch "$STATE/replace_fails"
    out=$(run_hook_fn)
    check "a failed restore (rc 2) writes no record" "" test ! -e "$rec"
    check "a failed restore (rc 2) logs its failure once, and no 'returned 2' error" "$(cat "$STATE/syslog")" \
        bash -c '[[ $(grep -c "Could not restore" "$0") -eq 1 ]] && ! grep -q "returned 2" "$0"' "$STATE/syslog"
    reset_state
    rm -f "$STATE/tunnel"
    echo '91.90.123.50 via 172.20.10.1 dev wlan0' >> "$STATE/routes"
    out=$(run_hook_fn)
    check "nothing to restore (rc 0) writes no record" "" test ! -e "$rec"
}
test_restore_record

echo -e "${T_BLUE}run_hook: gating${T_NC}"
test_gating() {
    local out
    reset_state
    rm -f "$STATE/ours"
    out=$(run_hook_fn)
    check "not this tool's OpenVPN: nothing happens" "$out" \
        bash -c '[[ ! -s $0 && ! -e $1 ]]' "$STATE/calls" "$WORK/run"

    reset_state
    chmod 640 "$WORK/session/profile.ovpn"
    out=$(run_hook_fn)
    check "a profile others may read (not 077-private): nothing happens" "" test ! -s "$STATE/calls"

    reset_state
    echo "$WORK/session/profile.ovpn" > "$STATE/not_root"
    out=$(run_hook_fn)
    check "a profile not owned by root: nothing happens" "" test ! -s "$STATE/calls"

    reset_state
    chmod 770 "$WORK/session"
    out=$(run_hook_fn)
    check "a session dir others may write: nothing happens" "" test ! -s "$STATE/calls"

    reset_state
    mv "$WORK/session/profile.ovpn" "$WORK/real.ovpn"
    ln -s "$WORK/real.ovpn" "$WORK/session/profile.ovpn"
    out=$(run_hook_fn)
    check "a symlinked profile: nothing happens" "" test ! -s "$STATE/calls"

    reset_state
    mkdir -p "$WORK/run" && chmod 777 "$WORK/run"
    out=$(run_hook_fn)
    check "a run dir others may write: nothing happens, a warning in syslog" "$(cat "$STATE/syslog")" \
        bash -c '[[ ! -s $0 ]] && grep -q "Refusing to use" "$1"' "$STATE/calls" "$STATE/syslog"

    reset_state
    mkdir -p "$WORK/elsewhere"
    ln -s "$WORK/elsewhere" "$WORK/run"
    out=$(run_hook_fn)
    check "a symlinked run dir: nothing happens" "" test ! -s "$STATE/calls"
}
test_gating

echo -e "${T_BLUE}run_hook: only while the VPN's own routes remain${T_NC}"
test_vpn_routes() {
    local out
    reset_state
    touch "$STATE/no_vpn_routes"
    out=$(run_hook_fn)
    check "tun0 lost its 0/1 and 128/1 routes: no restore, a warning with the fix" "$(cat "$STATE/syslog")" \
        bash -c '[[ -f $0 && ! -s $0 ]] && grep -q "routes through the tunnel are gone.*vpn reconnect" "$1"' \
        "$STATE/calls" "$STATE/syslog"
}
test_vpn_routes

echo -e "${T_BLUE}run_hook: locks${T_NC}"
test_locks() {
    local out
    reset_state
    mkdir -p "$WORK/run" && chmod 700 "$WORK/run"
    touch "$WORK/run/reconnect.lock"
    out=$(run_hook_fn 'exec 7< "$RECONNECT_LOCK"; flock -n 7')
    check "50-vpn-reconnect holds its lock: nothing happens" "$out" test ! -s "$STATE/calls"

    reset_state
    out=$(run_hook_fn)
    check "the reconnect lock is never created" "" test ! -e "$WORK/run/reconnect.lock"

    reset_state
    mkdir -p "$WORK/run" && chmod 700 "$WORK/run"
    mkfifo "$WORK/run/reconnect.lock"
    out=$(timeout 10 env STATE="$STATE" WORK="$WORK" HOOK="$HOOK" UTILS="$UTILS" SANDBOX_PATH="$SANDBOX_PATH" \
        bash -c "$(declare -f run_hook_fn); run_hook_fn" 2>&1) || out="timeout or error: $out"
    check "a FIFO planted as the reconnect lock is skipped without hanging" "$out" \
        bash -c '[[ $0 == *rc=0* ]] && grep -q " replace " "$1"' "$out" "$STATE/calls"

    reset_state
    mkdir -p "$WORK/run" && chmod 700 "$WORK/run"
    ln -s "$WORK/elsewhere.lock" "$WORK/run/reconnect.lock"
    out=$(run_hook_fn)
    check "a symlinked reconnect lock is not followed (no file created behind it)" "" \
        test ! -e "$WORK/elsewhere.lock"

    reset_state
    out=$(run_hook_fn 'mkdir -m 700 -p "$RUN_DIR"; exec 8> "$LOCK_FILE"; flock -n 8')
    check "another run holds the hook's own lock: nothing happens" "$out" test ! -s "$STATE/calls"
}
test_locks

echo -e "${T_BLUE}run_hook: uplink and gateway timing${T_NC}"
test_timing() {
    local out
    reset_state
    grep -v wlan0 "$STATE/routes" > "$STATE/routes.new" && mv "$STATE/routes.new" "$STATE/routes"
    out=$(run_hook_fn)
    check "up before the default route exists: nothing restored, skip logged" "$(cat "$STATE/syslog")" \
        bash -c '[[ ! -s $0 ]] && grep -q "No uplink" "$1"' "$STATE/calls" "$STATE/syslog"
    echo 'default via 172.20.10.1 dev wlan0 proto dhcp metric 600' >> "$STATE/routes"
    out=$(run_hook_fn)
    check "the next event (dhcp4-change) restores it" "" \
        test "$(server_route)" = "91.90.123.50 via 172.20.10.1 dev wlan0"

    reset_state
    echo '91.90.123.50 via 192.168.1.1 dev wlan0' >> "$STATE/routes"
    rm -f "$STATE/tunnel"
    out=$(run_hook_fn)
    check "a stale route from the previous network is replaced" "$(cat "$STATE/routes")" \
        test "$(server_route)" = "91.90.123.50 via 172.20.10.1 dev wlan0"
}
test_timing

echo -e "${T_BLUE}run_hook: rate limit${T_NC}"
test_rate() {
    local out now
    reset_state
    mkdir -p "$WORK/run" && chmod 700 "$WORK/run"
    now=$(date +%s)
    printf '%s\n' $((now - 3)) $((now - 2)) $((now - 1)) > "$WORK/run/server-route.times"
    out=$(run_hook_fn)
    check "a 4th restore within the window is skipped and logged" "$(cat "$STATE/syslog")" \
        bash -c '[[ ! -s $0 ]] && grep -q "rate limit" "$1"' "$STATE/calls" "$STATE/syslog"
    printf '%s\n' $((now - 100)) $((now - 90)) $((now - 80)) > "$WORK/run/server-route.times"
    out=$(run_hook_fn)
    check "after the window, it restores again" "" test "$(restores)" -eq 1
}
test_rate

echo -e "${T_BLUE}run_hook: logging${T_NC}"
test_logging() {
    local out
    reset_state
    mkdir -p "$WORK/run" && chmod 700 "$WORK/run"
    ln -s "$WORK/target.log" "$WORK/run/server-route.log"
    out=$(run_hook_fn)
    check "a symlinked log file is never written through" "" test ! -e "$WORK/target.log"

    reset_state
    mkdir -p "$WORK/run" && chmod 700 "$WORK/run"
    seq 1 250 | sed 's/^/old line /' > "$WORK/run/server-route.log"
    out=$(run_hook_fn)
    check "the log is trimmed to its last 200 lines" "$(wc -l < "$WORK/run/server-route.log")" \
        bash -c '[[ $(wc -l < "$0") -eq 200 ]] && tail -1 "$0" | grep -q "Restored"' "$WORK/run/server-route.log"
    check "no temp file is left in the run dir" "$(ls "$WORK/run")" \
        test -z "$(find "$WORK/run" -name 'server-route.log.*')"

    reset_state
    mkdir -p "$WORK/run" && chmod 700 "$WORK/run"
    seq 1 250 | sed 's/^/old line /' > "$WORK/run/server-route.log"
    : > "$STATE/routes"
    out=$(run_hook_fn)
    check "the log is trimmed on a path that restores nothing, too" "$(wc -l < "$WORK/run/server-route.log")" \
        bash -c '[[ $(wc -l < "$0") -le 200 ]] && tail -1 "$0" | grep -q "No uplink"' "$WORK/run/server-route.log"

    reset_state
    out=$(run_hook_fn 'vpn_restore_server_route() { return 7; }')
    check "an unexpected status from the restore is logged as an error" "$(cat "$STATE/syslog")" \
        bash -c 'grep -q "vpn_restore_server_route returned 7" "$1" && [[ $0 == *rc=0* ]]' "$out" "$STATE/syslog"

    reset_state
    touch "$STATE/replace_fails"
    out=$(run_hook_fn)
    check "a failed restore is logged as an error with the fix, and the hook still returns 0" \
        "$out; $(cat "$STATE/syslog")" \
        bash -c 'grep -q "Could not restore the VPN server route.*vpn reconnect" "$1" && [[ $0 == *rc=0* ]]' "$out" "$STATE/syslog"
}
test_logging

echo -e "${T_BLUE}Kill switch (PDR R5)${T_NC}"
# The kill switch lets the server through by destination only (the exact
# rule is asserted in test_hardening.sh, 13b/13c): a server route restored
# through a new gateway is not blocked by a rule tied to the old one
check "the kill switch's server rules match the destination only (no -o, no -s)" "" \
    bash -c 'r=$(grep -E "CHAIN_NAME -d \\\$allow_ip" "$0"); [[ -n $r ]] && ! grep -qE " -[os] " <<< "$r"' \
    "$PROJECT_ROOT/src/vpn-kill-switch"

check "41 writes its log file through the shared root_log_append (vpn-utils, #300)" "" \
    bash -c 'grep -q "root_log_append \"\$LOG_FILE\"" "$0" && ! grep -q "^trim_log() {" "$0"' "$HOOK"

echo -e "${T_BLUE}41 runs before 50${T_NC}"
test_order() {
    local out
    check "41 sorts after 40-vpn-dns-repair and before 50-vpn-reconnect" "" \
        bash -c '[[ 40-vpn-dns-repair < 41-vpn-server-route && 41-vpn-server-route < $(basename "$0") ]]' "$RECONNECT_HOOK"
    reset_state
    out=$(run_hook_fn)
    check "after 41 restores, the reconnect lock is free for 50" "" \
        bash -c 'mkdir -p "$0"; exec 7>> "$0/reconnect.lock"; flock -n 7' "$WORK/run"
}
test_order

echo
echo "Results: $TESTS_PASSED/$TESTS_RUN passed"
if [[ $TESTS_FAILED -gt 0 ]]; then
    printf '  failed: %s\n' "${FAILED_TESTS[@]}"
    exit 1
fi
exit 0
