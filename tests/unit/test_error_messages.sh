#!/bin/bash
# ABOUTME: Tests that error messages say what to do next (#191, PDR-ACTIONABLE-ERRORS D1-D11): vpn_error, its helpers, the catalogue
# ABOUTME: Runs a temp copy of src/ with fakes and stubs (no root, no network, no live VPN); static checks read src/ itself
# shellcheck disable=SC2016  # snippets are expanded by the inner bash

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
    return 0
}

# has <text> <pattern>: the text contains the fixed string
has() { [[ $1 == *"$2"* ]]; }
lacks() { [[ $1 != *"$2"* ]]; }

# plain <text>: no ESC byte, none of the symbols, no blank line (PDR §5,
# accessible)
plain() {
    local line
    [[ $1 != *$'\033'* ]] || return 1
    [[ $1 != *✓* && $1 != *✗* && $1 != *⚠* && $1 != *⟳* ]] || return 1
    while IFS= read -r line; do
        [[ $line =~ [^[:space:]] ]] || return 1
    done <<< "$1"
}

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# A temp copy of src/, with vpn_error wrapped to record each call's
# argument count and 6th argument (D11 item 1). Helpers call vpn_error by
# name, so their calls are recorded too.
COPY="$WORK/src"
mkdir -p "$COPY"
command cp -a "$SRC/." "$COPY/"
CALLS="$WORK/vpn_error.calls"
: > "$CALLS"
cat >> "$COPY/vpn-error-handler" << 'EOF'

# test_error_messages.sh: record every call (count, 6th argument)
if [[ -n ${VPN_ERROR_CALLS:-} ]] && declare -F vpn_error > /dev/null; then
    eval "_recorded_$(declare -f vpn_error)"
    vpn_error() {
        # One line per call: a step of several lines keeps its newlines as \n
        local step=${6:-}
        printf '%s\t%s\n' "$#" "${step//$'\n'/\\n}" >> "$VPN_ERROR_CALLS"
        _recorded_vpn_error "$@"
    }
fi
EOF

FAKES="$WORK/fakes"
mkdir -p "$FAKES"
# sudo, pgrep, kill: never reach the real ones
printf '#!/bin/bash\nexit 1\n' > "$FAKES/sudo"
printf '#!/bin/bash\nexit 1\n' > "$FAKES/pgrep"
printf '#!/bin/bash\nexit 0\n' > "$FAKES/ping"
# openvpn: only for the dependency check, so ip is the one program missing
# (Ubuntu keeps it in /usr/sbin, outside this test's PATH)
printf '#!/bin/bash\nexit 0\n' > "$FAKES/openvpn"
chmod +x "$FAKES"/*

CASE_N=0
# fresh: a new home under WORK for one case
fresh() {
    CASE_N=$((CASE_N + 1))
    T="$WORK/c$CASE_N"
    mkdir -p "$T/home/.config/vpn/locations" "$T/home/.local/state/vpn" "$T/run" "$T/session"
    chmod 700 "$T/run"
}

# in_env <src dir> <shell code> [VAR=value...]: run with a clean environment
# in the case's home; prints stdout and stderr, then "rc=<status>"
in_env() {
    local dir=$1 code=$2
    shift 2
    env -i PATH="$FAKES:/usr/bin:/bin" HOME="$T/home" XDG_RUNTIME_DIR="$T/run" \
        XDG_STATE_HOME="$T/home/.local/state" XDG_CACHE_HOME="$T/home/.cache" \
        XDG_CONFIG_HOME="$T/home/.config" VPN_LOG_DIR="$T/home/.local/state/vpn" \
        VPN_SESSION_DIR="$T/session" LOCATIONS_DIR="$T/home/.config/vpn/locations" \
        VPN_PID_FILE="$T/openvpn.pid" VPN_ERROR_CALLS="$CALLS" D="$dir" \
        VPN_TUNNEL_WATCH="$T/no-tunnel-watch" VPN_TUNNEL_WATCH_PID="$T/no-watch.pid" \
        "$@" "$BASH" -c "$code" 2>&1
}

# handler <shell code> [VAR=value...]: the handler alone (no vpn-utils)
handler() {
    in_env "$COPY" 'source "$D/vpn-colors"; source "$D/vpn-error-handler"; set +e
        '"$1"'
        echo "rc=$?"' NO_COLOR=1 "${@:2}"
}

echo -e "${T_BLUE}========================================${T_NC}"
echo -e "${T_BLUE}Error messages say what to do next (#191)${T_NC}"
echo -e "${T_BLUE}========================================${T_NC}"

#############################################
echo -e "\n${T_BLUE}vpn_error (D1)${T_NC}"
#############################################

fresh
out=$(handler 'vpn_error 2 TEST-COMP PROCESS "It broke" "the context" "do this: vpn doctor"')
check "a call with a step prints the message" "$out" has "$out" "[ERROR] PROCESS: It broke"
check "DETAILS is printed" "$out" has "$out" "DETAILS: the context"
check "the step is printed" "$out" has "$out" "NEXT STEPS: do this: vpn doctor"
check "no COMPONENT: line on screen" "$out" lacks "$out" "COMPONENT:"
check "the component isn't on screen at all" "$out" lacks "$out" "TEST-COMP"
log=$(cat "$T/home/.local/state/vpn/vpn_errors.log" 2> /dev/null)
check "the component is in the log" "$log" has "$log" "[TEST-COMP]"

fresh
out=$(handler 'vpn_error 2 TEST PROCESS "Msg" "" "Step" "ERR-001"')
check "no ERROR ID line, even with a 7th argument" "$out" lacks "$out" "ERROR ID"
check "no vpn help error" "$out" lacks "$out" "vpn help error"
check "no DETAILS line for an empty context" "$out" lacks "$out" "DETAILS"

fresh
out=$(handler 'vpn_error 2 TEST CONFIG "No step given" "ctx"')
check "a call without a step still prints the message" "$out" has "$out" "No step given"
check "... and its details" "$out" has "$out" "DETAILS: ctx"
check "... and says no step was given" "$out" has "$out" "NEXT STEPS: none given (a bug: please report it)"
check "... returns 1 for an error" "$out" has "$out" "rc=1"
check "the category's old default step is gone" "$out" lacks "$out" "Check configuration file syntax"
out=$(handler 'vpn_error 3 TEST NETWORK "Warned"')
check "a warning without a step returns 2" "$out" has "$out" "rc=2"
check "... and says none given" "$out" has "$out" "none given"
out=$(handler 'vpn_error 4 TEST NETWORK "Info"')
check "an info without a step returns 0" "$out" has "$out" "rc=0"
out=$(handler 'vpn_error 1 TEST PROCESS "Crit"')
check "a critical without a step returns 1" "$out" has "$out" "rc=1"
out=$(handler 'vpn_error 2 TEST PROCESS ""')
check "a missing message is still an internal error" "$out" has "$out" "[INTERNAL ERROR]"

#############################################
echo -e "\n${T_BLUE}Helpers (D1, D3)${T_NC}"
#############################################

fresh
out=$(handler 'file_not_found_error TEST "The profiles directory" /no/such/dir "Make it"')
check "file_not_found_error: <what> not found" "$out" has "$out" "[ERROR] FILE_ACCESS: The profiles directory not found"
check "file_not_found_error: the path in DETAILS" "$out" has "$out" "DETAILS: /no/such/dir"
check "file_not_found_error: the caller's step" "$out" has "$out" "NEXT STEPS: Make it"
check "file_not_found_error: no 'Configuration file not found'" "$out" lacks "$out" "Configuration file not found"

out=$(handler 'process_error TEST "Could not stop it" "PID 42" "Check it: ps -p 42"')
check "process_error: the caller's message" "$out" has "$out" "[ERROR] PROCESS: Could not stop it"
check "process_error: the details" "$out" has "$out" "DETAILS: PID 42"
check "process_error: the step" "$out" has "$out" "NEXT STEPS: Check it: ps -p 42"
check "process_error: no 'Process operation failed'" "$out" lacks "$out" "Process operation failed"

out=$(handler 'network_error TEST "DNS failed"')
check "network_error: unchanged message" "$out" has "$out" "Network connection not available"
check "network_error: its default step" "$out" has "$out" "NEXT STEPS: Check network connection"

out=$(handler 'dependency_error TEST ip flock')
check "dependency_error: Required programs missing" "$out" has "$out" "[ERROR] DEPENDENCY: Required programs missing"
check "dependency_error: the programs in DETAILS" "$out" has "$out" "DETAILS: Missing: ip flock"
check "dependency_error without vpn-utils: program names" "$out" has "$out" "NEXT STEPS: sudo pacman -S ip flock"

out=$(handler 'source "$D/vpn-utils"; dependency_error TEST ip flock wg resolvconf iptables ip6tables curl')
check "dependency_error with vpn-utils: the packages, each once" "$out" \
    has "$out" "NEXT STEPS: sudo pacman -S iproute2 util-linux wireguard-tools openresolv iptables curl"
check "dependency_error with vpn-utils: the programs in DETAILS" "$out" \
    has "$out" "DETAILS: Missing: ip flock wg resolvconf iptables ip6tables curl"

out=$(handler 'dependency_error TEST')
check "dependency_error with no program never prints an empty pacman command" "$out" lacks "$out" "pacman -S "$'\n'
out=$(handler 'set -u; file_not_found_error; process_error; dependency_error; network_error; echo survived')
check "helpers without arguments don't abort under set -u" "$out" has "$out" "survived"
check "... and print no unbound variable" "$out" lacks "$out" "unbound variable"

out=$(handler 'declare -F permission_error config_error || echo none')
check "permission_error and config_error are removed" "$out" has "$out" "none"

# From here on every vpn_error call must have a step: the step-less calls
# above were on purpose
: > "$CALLS"

#############################################
echo -e "\n${T_BLUE}package_for_program (D3)${T_NC}"
#############################################

fresh
out=$(in_env "$COPY" 'source "$D/vpn-utils"; set +e
    for p in openvpn ip flock wg resolvconf iptables ip6tables curl bc; do
        printf "%s=%s:%s\n" "$p" "$(package_for_program "$p")" "$?"
    done')
for row in openvpn=openvpn ip=iproute2 flock=util-linux wg=wireguard-tools resolvconf=openresolv \
    iptables=iptables ip6tables=iptables curl=curl bc=bc; do
    check "package_for_program ${row%%=*} → ${row#*=} (returns 0)" "$out" has "$out" "$row:0"
done

#############################################
echo -e "\n${T_BLUE}vpn: unknown command, install incomplete (D2, D4)${T_NC}"
#############################################

fresh
out=$(in_env "$COPY" 'bash "$D/vpn" frobnicate; echo "rc=$?"' NO_COLOR=1)
check "vpn frobnicate: Unknown command" "$out" has "$out" "Unknown command 'frobnicate'"
check "vpn frobnicate: the step names vpn help" "$out" has "$out" "NEXT STEPS: Run 'vpn help' for the list of commands"
check "vpn frobnicate: exit status 1" "$out" has "$out" "rc=1"
check "vpn frobnicate: no COMPONENT:" "$out" lacks "$out" "COMPONENT:"
check "vpn frobnicate, NO_COLOR: plain text" "$(cat -A <<< "$out" | head -5)" plain "$out"
out=$(in_env "$COPY" 'bash "$D/vpn" --accessible frobnicate; echo "rc=$?"')
check "vpn frobnicate, --accessible: plain text" "$(cat -A <<< "$out" | head -5)" plain "$out"

# A copy without vpn-manager: vpn resolves its siblings from its own
# directory
INCOMPLETE="$WORK/incomplete"
mkdir -p "$INCOMPLETE"
command cp -a "$COPY/." "$INCOMPLETE/"
mv "$INCOMPLETE/vpn-manager" "$WORK/vpn-manager.aside"
for mode in NO_COLOR --accessible; do
    fresh
    if [[ $mode == NO_COLOR ]]; then
        out=$(in_env "$INCOMPLETE" 'bash "$D/vpn" status; echo "rc=$?"' NO_COLOR=1)
    else
        out=$(in_env "$INCOMPLETE" 'bash "$D/vpn" --accessible status; echo "rc=$?"')
    fi
    check "install incomplete ($mode): says a component is missing" "$out" has "$out" "A component of vpn not found"
    check "install incomplete ($mode): the path" "$out" has "$out" "DETAILS: $INCOMPLETE/vpn-manager"
    check "install incomplete ($mode): reinstall with ./install.sh" "$out" has "$out" "./install.sh"
    check "install incomplete ($mode): then vpn doctor" "$out" has "$out" "Then: vpn doctor"
    check "install incomplete ($mode): exit status 1" "$out" has "$out" "rc=1"
    check "install incomplete ($mode): plain text" "$(cat -A <<< "$out" | head -5)" plain "$out"
done

#############################################
echo -e "\n${T_BLUE}Connector: programs, session files (D3, D5)${T_NC}"
#############################################

# connector <shell code> [VAR=value...]: the connector sourced from the copy
connector() {
    in_env "$COPY" 'source "$D/vpn-connector" > /dev/null 2>&1; set +e
        '"$1"'
        echo "rc=$?"' "${@:2}"
}

for mode in NO_COLOR VPN_ACCESSIBLE_MODE; do
    fresh
    # ip missing: command -v answers for it as if it weren't on the PATH
    out=$(connector 'command() { if [[ $1 == -v && $2 == ip ]]; then return 1; fi; builtin command "$@"; }
        check_dependencies' "$mode=1")
    check "missing ip ($mode): DETAILS names the program" "$out" has "$out" "DETAILS: Missing: ip"
    check "missing ip ($mode): the step installs iproute2" "$out" has "$out" "NEXT STEPS: sudo pacman -S iproute2"
    check "missing ip ($mode): returns 1" "$out" has "$out" "rc=1"
    check "missing ip ($mode): plain text" "$(cat -A <<< "$out" | head -5)" plain "$out"

    fresh
    printf 'client\nremote 192.0.2.1 1194\n' > "$T/home/.config/vpn/locations/se-1.ovpn"
    printf 'user\npass\n' > "$T/home/.config/vpn/vpn-credentials.txt"
    chmod 600 "$T/home/.config/vpn/vpn-credentials.txt"
    out=$(connector 'validate_profile_content() { return 0; }; prepare_session_dir() { return 1; }
        start_openvpn_daemon "$LOCATIONS_DIR/se-1.ovpn"' "$mode=1")
    check "session files ($mode): the message" "$out" has "$out" "Cannot prepare root-owned session files in $T/session"
    check "session files ($mode): sudo -v" "$out" has "$out" "sudo -v"
    check "session files ($mode): then vpn doctor" "$out" has "$out" "vpn doctor"
    check "session files ($mode): returns 1" "$out" has "$out" "rc=1"
    check "session files ($mode): plain text" "$(cat -A <<< "$out" | head -5)" plain "$out"
done

#############################################
echo -e "\n${T_BLUE}vpn-manager: stopping a process (D4)${T_NC}"
#############################################

# manager <shell code>: vpn-manager sourced from the copy, an OpenVPN
# process 4242 that is "running"
manager() {
    in_env "$COPY" 'source "$D/vpn-manager" > /dev/null 2>&1; set +e
        is_vpn_running() { return 0; }; get_vpn_pid() { echo 4242; }
        wg_link_is_wireguard() { return 1; } # never the real one
        log_vpn_event() { :; }; cleanup_files() { :; }
        '"$1"'
        echo "rc=$?"' NO_COLOR=1
}

fresh
out=$(manager 'signal_openvpn_process() { return 1; }; stop_vpn_process')
check "no signal sent: check it with ps -p <pid>" "$out" has "$out" "ps -p 4242"
check "no signal sent: then vpn kill" "$out" has "$out" "vpn kill"
check "no signal sent: returns 1" "$out" has "$out" "rc=1"
fresh
out=$(manager 'signal_openvpn_process() { return 0; }; wait_for_pids_exit() { return 0; }; stop_vpn_process')
check "process still running: vpn kill" "$out" has "$out" "vpn kill"
check "process still running: never vpn kill-all" "$out" lacks "$out" "vpn kill-all"
check "process still running: returns 1" "$out" has "$out" "rc=1"

#############################################
echo -e "\n${T_BLUE}OpenVPN connect: the reason and its kind (D6, item 1)${T_NC}"
#############################################

# noesc <text>: no ESC byte (NO_COLOR alone keeps the marks, #174)
noesc() { [[ $1 != *$'\033'* ]]; }
# from <text> <marker>: the text from the first line with the marker on
from() { awk -v m="$2" 'index($0, m) { on = 1 } on' <<< "$1"; }

# The case functions below run inside $(...): call fresh before each
# reason_of <log line...>: openvpn_failure_reason, then the kind, on a fake
# openvpn.log written with timestamps, as OpenVPN writes it
reason_of() {
    local line
    for line in "$@"; do printf '2026-12-24 10:00:00 %s\n' "$line"; done > "$T/session/openvpn.log"
    connector 'lines=$(openvpn_failure_reason); printf "%s\n" "$lines"
        printf "kind=%s\n" "$(openvpn_reason_kind <<< "$lines")"'
}
for spec in \
    "profile|VERIFY ERROR: depth=0, error=certificate has expired: CN=node-se-01.protonvpn.net" \
    "profile|OpenSSL: error:0A000086:SSL routines::certificate verify failed" \
    "profile|Options error: Unrecognized option or missing or extra parameter(s) in profile.ovpn:12: frobnicate (2.6.12)" \
    "network|RESOLVE: Cannot resolve host address: node-se-01.protonvpn.net:1194 (Name or service not known)" \
    "network|write UDPv4 []: Network is unreachable (fd=5,code=101)" \
    "network|write UDPv4 []: No route to host (fd=5,code=113)" \
    "timeout|TLS Error: TLS key negotiation failed to occur within 60 seconds (check your network connectivity)" \
    "timeout|TCP: connect to [AF_INET]192.0.2.1:443 failed: Connection timed out" \
    "timeout|[node-se-01] Inactivity timeout (--ping-restart), restarting" \
    "other|Cannot load inline certificate file" \
    "other|Exiting due to fatal error"; do
    kind=${spec%%|*} line=${spec#*|}
    fresh
    out=$(reason_of "$line")
    check "kind $kind: ${line:0:60}" "$out" has "$out" "kind=$kind"$'\n'
    check "... the line survives the keep filter" "$out" has "$out" "$line"
done
fresh
out=$(reason_of "TLS Error: TLS key negotiation failed to occur within 60 seconds (check your network connectivity)" \
    "SIGUSR1[soft,tls-error] received, process restarting")
check "TLS key negotiation failed is timeout, not profile, with a restart notice" "$out" has "$out" "kind=timeout"
fresh
out=$(reason_of "VERIFY ERROR: depth=1, error=unable to get issuer certificate" "TLS Error: TLS key negotiation failed to occur within 60 seconds")
check "a certificate refused with a timeout after it is profile (the order of D6)" "$out" has "$out" "kind=profile"
fresh
out=$(reason_of)
check "no log lines: other" "$out" has "$out" "kind=other"

fresh
out=$(reason_of "AUTH: Received control message: AUTH_FAILED,FAKESECRET1" \
    "PUSH: Received control message: 'PUSH_REPLY,ifconfig FAKESECRET2' error" \
    "peer-info IV_HWADDR=FAKESECRET3 error" \
    "Error reading auth-user-pass file FAKESECRET4" \
    "TLS Error: TLS key negotiation failed to occur within 60 seconds")
check "the reason keeps the safe line" "$out" has "$out" "TLS key negotiation failed"
for word in FAKESECRET AUTH_FAILED PUSH peer-info auth-user-pass; do
    check "the reason drops lines with $word" "$out" lacks "$out" "$word"
done

# connect_loop <log line> [VAR=value...]: connect_openvpn_profile, 2
# attempts, the monitor stubbed to time out; the first attempt's log has
# the line, the second's is empty (the kept reason is the last one seen)
connect_loop() {
    printf '2026-12-24 10:00:00 %s\n' "$1" > "$T/session/openvpn.log"
    connector 'validate_connection_prerequisites() { return 0; }
        initialize_connection_attempt() { echo se-1; }
        n=0; start_openvpn_daemon() { n=$((n + 1)); if ((n > 1)); then : > "$OPENVPN_LOG"; fi; }
        monitor_connection_establishment_with_backoff() { return 2; }
        cleanup_failed_connection_processes() { :; }; notify_event() { :; }; sleep() { :; }
        connect_openvpn_profile "$LOCATIONS_DIR/se-1.ovpn" 2' "${@:2}"
}
TLS_LINE="TLS Error: TLS key negotiation failed to occur within 60 seconds (check your network connectivity)"
for mode in NO_COLOR VPN_ACCESSIBLE_MODE; do
    fresh
    out=$(connect_loop "$TLS_LINE" "$mode=1")
    final=$(from "$out" "Failed to connect to OpenVPN se-1")
    check "connect failed ($mode): the final message" "$out" has "$out" "Failed to connect to OpenVPN se-1 after 2 attempts"
    check "connect failed ($mode): the kept reason under it" "$final" has "$final" "Reason: $TLS_LINE"
    check "connect failed ($mode): timeout → vpn best" "$final" has "$final" "vpn best"
    check "connect failed ($mode): ... or vpn connect <cc>" "$final" has "$final" "vpn connect"
    check "connect failed ($mode): ... details in vpn logs" "$final" has "$final" "vpn logs"
    check "connect failed ($mode): returns 2" "$out" has "$out" "rc=2"
    if [[ $mode == NO_COLOR ]]; then
        check "connect failed ($mode): no escape codes" "$final" noesc "$out"
    else
        check "connect failed ($mode): plain text" "$final" plain "$final"
    fi
done
fresh
out=$(connect_loop "VERIFY ERROR: depth=0, error=certificate has expired: CN=node-se-01" NO_COLOR=1)
final=$(from "$out" "Failed to connect to OpenVPN")
check "connect failed, profile kind: download the profile again" "$final" has "$final" "account.protonvpn.com/downloads"
check "... and replace the profile file" "$final" has "$final" "se-1.ovpn"
check "... warns about untrusted networks" "$final" has "$final" "network you don't trust"
fresh
out=$(connect_loop "RESOLVE: Cannot resolve host address: node-se-01.protonvpn.net:1194" NO_COLOR=1)
final=$(from "$out" "Failed to connect to OpenVPN")
check "connect failed, network kind: vpn doctor" "$final" has "$final" "vpn doctor"
check "... check the network connection" "$final" has "$final" "network connection"
fresh
out=$(connect_loop "Exiting due to fatal error" NO_COLOR=1)
final=$(from "$out" "Failed to connect to OpenVPN")
check "connect failed, other kind: vpn best" "$final" has "$final" "vpn best"
check "connect failed, other kind: vpn logs" "$final" has "$final" "vpn logs"
check "connect failed, other kind: no download step" "$final" lacks "$final" "downloads"

#############################################
echo -e "\n${T_BLUE}Authentication failed (D7, item 2)${T_NC}"
#############################################

STUBS="$WORK/stubs"
mkdir -p "$STUBS"
printf '#!/bin/bash\nexit 0\n' > "$STUBS/vpn-manager"
chmod +x "$STUBS/vpn-manager"
for mode in NO_COLOR VPN_ACCESSIBLE_MODE; do
    fresh
    printf '2026-12-24 10:00:00 AUTH: Received control message: AUTH_FAILED\n' > "$T/session/openvpn.log"
    out=$(connector 'VPN_DIR=$STUBS; notify_event() { :; }; check_authentication_failure se-1' "$mode=1" STUBS="$STUBS")
    cred="$T/home/.config/vpn/vpn-credentials.txt"
    check "auth ($mode): Proton refused the username or password in the file" "$out" \
        has "$out" "Authentication failed: Proton refused the username or password in $cred"
    check "auth ($mode): the OpenVPN / IKEv2 credentials" "$out" has "$out" "OpenVPN / IKEv2 username and password"
    check "auth ($mode): where to get them" "$out" has "$out" "account.protonvpn.com"
    check "auth ($mode): the Account page label" "$out" has "$out" "Account → OpenVPN / IKEv2 username"
    check "auth ($mode): not the Proton login" "$out" has "$out" "not your Proton login"
    check "auth ($mode): the file's layout" "$out" has "$out" "Line 1: username. Line 2: password."
    check "auth ($mode): returns 1" "$out" has "$out" "rc=1"
    if [[ $mode == NO_COLOR ]]; then
        check "auth ($mode): no escape codes" "$out" noesc "$out"
    else
        check "auth ($mode): [ERROR] VPN connection failed: first" "$out" has "$out" "[ERROR] VPN connection failed: Authentication failed"
        check "auth ($mode): plain text" "$out" plain "$out"
    fi
done

#############################################
echo -e "\n${T_BLUE}WireGuard connect fails (D8, item 3)${T_NC}"
#############################################

printf '#!/bin/bash\nexit 0\n' > "$FAKES/wg"
chmod +x "$FAKES/wg"
for mode in NO_COLOR VPN_ACCESSIBLE_MODE; do
    fresh
    printf '[Interface]\n' > "$T/home/.config/vpn/locations/wg-SE-1.conf"
    out=$(connector 'validate_profile_path() { return 0; }
        wg_profile_parse() { printf "endpoint=192.0.2.1\nport=51820\naddress=10.2.0.2/32\nmtu=1420\ndns=10.2.0.1\n" >&3; printf "[Interface]\n" >&3; }
        check_vpn_processes() { return 0; }; prepare_session_dir() { return 0; }
        write_session_file() { cat > /dev/null; }; drop_session_record() { :; }; notify_event() { :; }
        wg_setup() { echo "WireGuard: no handshake within 20s (the key may be expired or revoked, the endpoint wrong, or UDP 51820 blocked)" >&2; return 1; }
        connect_wireguard_profile "$LOCATIONS_DIR/wg-SE-1.conf"; echo ==SECURE; cp "$LOCATIONS_DIR/wg-SE-1.conf" "$LOCATIONS_DIR/wg-ch-se-1.conf"
        connect_wireguard_profile "$LOCATIONS_DIR/wg-ch-se-1.conf"' "$mode=1")
    secure=${out#*==SECURE}
    out="${out%%==SECURE*}rc=${out##*rc=}"
    check "wireguard ($mode): after Secure Core, vpn secure and not vpn best" "$secure" \
        bash -c '[[ $0 == *"vpn secure"* && $0 != *"vpn best"* ]]' "$secure"
    check "wireguard ($mode): the failure line stays" "$out" has "$out" "Failed to connect to WireGuard wg-SE-1"
    check "wireguard ($mode): wg_setup's reason stays" "$out" has "$out" "no handshake within 20s"
    check "wireguard ($mode): the setup was rolled back" "$out" has "$out" "rolled back"
    check "wireguard ($mode): nothing is left behind" "$out" has "$out" "no interface, route or DNS"
    check "wireguard ($mode): vpn best" "$out" has "$out" "vpn best"
    check "wireguard ($mode): a new WireGuard configuration" "$out" has "$out" "account.protonvpn.com/downloads"
    check "wireguard ($mode): returns 1" "$out" has "$out" "rc=1"
    final=$(from "$out" "Failed to connect to WireGuard")
    if [[ $mode == NO_COLOR ]]; then
        check "wireguard ($mode): no escape codes" "$out" noesc "$out"
    else
        check "wireguard ($mode): plain text" "$final" plain "$final"
    fi
done

#############################################
echo -e "\n${T_BLUE}Credentials and profiles: the validators (D9, items 5, 6)${T_NC}"
#############################################

# validators <shell code>: vpn-validators alone (plain stderr, #179)
validators() {
    in_env "$COPY" 'source "$D/vpn-validators"; set +e
        '"$1"'
        echo "rc=$?"' NO_COLOR=1 "${@:2}"
}
fresh
CRED="$T/home/.config/vpn/vpn-credentials.txt"
for fn in validate_credentials_file validate_and_secure_credentials; do
    out=$(validators "$fn \"\$F\"" F="$CRED")
    check "$fn, missing: create it private: umask 077; install -D -m 600" "$out" \
        has "$out" "umask 077; install -D -m 600 /dev/null \"$CRED\""
    check "$fn, missing: the lines of the file" "$out" has "$out" "username on line 1 and the password on line 2"
    check "$fn, missing: a Fix: line" "$out" has "$out" "  Fix: "
    check "$fn, missing: returns 1" "$out" has "$out" "rc=1"
done
printf 'u\np\n' > "$T/real-cred"
chmod 600 "$T/real-cred"
ln -s "$T/real-cred" "$CRED"
for fn in validate_credentials_file validate_and_secure_credentials; do
    out=$(validators "$fn \"\$F\"" F="$CRED")
    check "$fn, symlink: check where it points" "$out" has "$out" "ls -l \"$CRED\""
    check "$fn, symlink: replace it with a private copy" "$out" has "$out" "cp --remove-destination"
    check "$fn, symlink: returns 1" "$out" has "$out" "rc=1"
done
rm -f "$CRED"
printf 'u\np\n' > "$CRED"
chmod 600 "$CRED"
for fn in validate_credentials_file validate_and_secure_credentials; do
    out=$(validators 'stat() { if [[ $2 == %U ]]; then echo mallory; else command stat "$@"; fi; }
        '"$fn"' "$F"' F="$CRED")
    check "$fn, not yours: may not be yours to trust" "$out" has "$out" "may not be yours to trust"
    check "$fn, not yours: returns 1" "$out" has "$out" "rc=1"
done
chmod 644 "$CRED"
out=$(validators 'validate_credentials_file "$F"' F="$CRED")
check "validate_credentials_file, mode 644: Fix: chmod 600" "$out" has "$out" "Fix: chmod 600 \"$CRED\""
check "validate_credentials_file, mode 644: returns 1" "$out" has "$out" "rc=1"
out=$(validators 'chmod() { return 1; }; validate_and_secure_credentials "$F"' F="$CRED")
check "chmod failed: Fix: chmod 600" "$out" has "$out" "Fix: chmod 600 \"$CRED\""
check "chmod failed: no 'Fix manually'" "$out" lacks "$out" "Fix manually"
check "chmod failed: returns 1" "$out" has "$out" "rc=1"
out=$(validators 'validate_credentials_file "$F"' F="$CRED" NO_COLOR=1)
check "the validators' text is plain (NO_COLOR)" "$out" plain "$out"

LOC="$T/home/.config/vpn/locations"
out=$(validators 'validate_profile_path "$LOCATIONS_DIR/xx-9.ovpn"')
check "profile not found: Fix: vpn list" "$out" has "$out" "Fix: vpn list"
check "profile not found: returns 1" "$out" has "$out" "rc=1"
printf 'client\n' > "$T/elsewhere.ovpn"
out=$(validators 'validate_profile_path "$F"' F="$T/elsewhere.ovpn")
check "profile outside the directory: Fix: put it in the profiles directory" "$out" has "$out" "Fix: put the profile in $LOC"
printf 'client\n' > "$LOC/se-1.txt"
out=$(validators 'validate_profile_path "$LOCATIONS_DIR/se-1.txt"')
check "profile with a wrong extension: Fix: .ovpn or .conf" "$out" has "$out" "Fix: profiles are .ovpn (OpenVPN) or .conf (WireGuard)"
printf 'client\n' > "$LOC/se-1.ovpn"
out=$(validators 'stat() { if [[ $2 == %U ]]; then echo mallory; else command stat "$@"; fi; }
    validate_profile_path "$LOCATIONS_DIR/se-1.ovpn"')
check "profile not yours: may not be yours to trust" "$out" has "$out" "may not be yours to trust"
check "profile not yours: returns 1" "$out" has "$out" "rc=1"

#############################################
echo -e "\n${T_BLUE}Credentials and profiles: the connector (D9, items 5, 6)${T_NC}"
#############################################

for mode in NO_COLOR VPN_ACCESSIBLE_MODE; do
    fresh
    CRED="$T/home/.config/vpn/vpn-credentials.txt"
    printf 'client\n' > "$T/home/.config/vpn/locations/se-1.ovpn"
    out=$(connector 'validate_connection_prerequisites "$LOCATIONS_DIR/se-1.ovpn"' "$mode=1")
    check "no credentials file ($mode): the create step" "$out" has "$out" "umask 077; install -D -m 600 /dev/null \"$CRED\""
    check "no credentials file ($mode): no echo -e into the file" "$out" lacks "$out" "echo -e"
    check "no credentials file ($mode): returns 1" "$out" has "$out" "rc=1"
    check "no credentials file ($mode): plain text" "$out" plain "$out"

    printf 'u\np\n' > "$CRED"
    chmod 000 "$CRED"
    out=$(connector 'validate_profile_content() { return 0; }; start_openvpn_daemon "$LOCATIONS_DIR/se-1.ovpn"' "$mode=1")
    check "credentials unreadable ($mode): ls -l" "$out" has "$out" "ls -l \"$CRED\""
    check "credentials unreadable ($mode): chmod 600" "$out" has "$out" "chmod 600 \"$CRED\""
    check "credentials unreadable ($mode): returns 1" "$out" has "$out" "rc=1"
    chmod 600 "$CRED"
    chmod 000 "$T/home/.config/vpn/locations/se-1.ovpn"
    out=$(connector 'start_openvpn_daemon "$LOCATIONS_DIR/se-1.ovpn"' "$mode=1")
    check "profile unreadable ($mode): ls -l" "$out" has "$out" "ls -l \"$T/home/.config/vpn/locations/se-1.ovpn\""
    check "profile unreadable ($mode): returns 1" "$out" has "$out" "rc=1"
    chmod 600 "$T/home/.config/vpn/locations/se-1.ovpn"
    out=$(connector 'connect_to_profile "$LOCATIONS_DIR/xx-9.ovpn"' "$mode=1")
    check "profile not found ($mode): vpn list" "$out" has "$out" "vpn list"
    check "profile not found ($mode): returns 1" "$out" has "$out" "rc=1"
    check "profile not found ($mode): plain text" "$out" plain "$out"
done

#############################################
echo -e "\n${T_BLUE}Countries and missing profiles (D9, item 7)${T_NC}"
#############################################

# profiles_dir: se-1, nl-2 (quarantined), wg-DE-3 (WireGuard), ch-se-1
# (Secure Core)
profiles_dir() {
    fresh
    local l="$T/home/.config/vpn/locations"
    for p in se-1.ovpn nl-2.ovpn ch-se-1.ovpn; do printf 'client\nremote 192.0.2.1 1194\n' > "$l/$p"; done
    printf '[Interface]\n' > "$l/wg-DE-3.conf"
    chmod 600 "$l"/*
    mkdir -p "$T/home/.local/state/vpn"
    echo nl-2 > "$T/home/.local/state/vpn/quarantine"
}

profiles_dir
out=$(connector 'for n in se-1.ovpn nl-2.ovpn wg-DE-3.conf ch-se-1.ovpn us-ca-11.protonvpn.udp.ovpn test-se-2.ovpn SE-66.ovpn /a/b/ca/se-3.ovpn; do
        REPLY=x; profile_country "/x/$n"; printf "%s=[%s]\n" "$n" "$REPLY"
    done')
for row in "se-1.ovpn=[se]" "nl-2.ovpn=[nl]" "wg-DE-3.conf=[de]" "ch-se-1.ovpn=[]" "us-ca-11.protonvpn.udp.ovpn=[us]" \
    "test-se-2.ovpn=[se]" "SE-66.ovpn=[se]" "se-3.ovpn=[se]"; do
    check "profile_country ${row%%=*} → ${row#*=}" "$out" has "$out" "$row"
done
out=$(connector 'get_available_countries')
check "get_available_countries: se only (not the quarantined nl, WireGuard's de, Secure Core's ch)" "$out" \
    test "$out" = "se"$'\n'"rc=0"

for mode in NO_COLOR VPN_ACCESSIBLE_MODE; do
    profiles_dir
    out=$(connector 'connect_by_country de' "$mode=1")
    check "no profiles for de, only WireGuard's ($mode): the countries you can connect to" "$out" has "$out" "Countries you can connect to: se."
    check "no profiles for de, only WireGuard's ($mode): returns 1" "$out" has "$out" "rc=1"
    check "no profiles for de, only WireGuard's ($mode): plain text" "$out" plain "$out"
    out=$(connector 'connect_random de' "$mode=1")
    check "connect_random de ($mode): the countries" "$out" has "$out" "Countries you can connect to: se."
    out=$(connector 'list_profiles de' "$mode=1")
    check "list de ($mode): the countries" "$out" has "$out" "Countries you can connect to: se."
    out=$(connector 'find_profiles_by_country "x;"' "$mode=1")
    check "invalid code ($mode): the countries" "$out" has "$out" "Countries you can connect to: se."
    check "invalid code ($mode): keeps the alphanumeric note" "$out" has "$out" "Only alphanumeric 2-character codes are allowed"
    check "invalid code ($mode): no fixed list" "$out" lacks "$out" "Supported country codes"
    check "invalid code ($mode): returns 1" "$out" has "$out" "rc=1"
    check "invalid code ($mode): plain text" "$out" plain "$out"
done
# Only Secure Core profiles left (#476): said, nothing connects. nl-2 is
# quarantined, se-1 moved away
for mode in NO_COLOR VPN_ACCESSIBLE_MODE; do
    profiles_dir
    mv "$T/home/.config/vpn/locations/se-1.ovpn" "$T/se-1.aside"
    for call in "connect_by_country ''" "best_server_connect full" "best_server_connect fast" "connect_random ''"; do
        out=$(connector 'connect_to_profile() { echo CONNECTED; }; '"$call" "$mode=1")
        check "only Secure Core left ($mode), $call: says so" "$out" has "$out" "Only Secure Core profiles are available"
        check "only Secure Core left ($mode), $call: names vpn secure" "$out" has "$out" "vpn secure"
        check "only Secure Core left ($mode), $call: connects nothing, returns 1" "$out" \
            bash -c '[[ $0 != *CONNECTED* && $0 == *rc=1* ]]' "$out"
        check "only Secure Core left ($mode), $call: plain text" "$out" plain "$out"
    done
    out=$(connector "best_server_connect full de" "$mode=1")
    check "a country without profiles ($mode) is not answered with Secure Core" "$out" lacks "$out" "Secure Core"
    check "a country without profiles ($mode): it says so" "$out" has "$out" "No profiles found for country: de"
    state="$T/home/.local/state/vpn"
    for last in "/gone/is-br-02.ovpn staying on Secure Core" "/gone/x.ovpn can't be checked"; do
        echo "${last%% *}" > "$state/last_profile"
        out=$(connector 'secure_core_connect() { :; }; connect_by_country() { :; }; reconnect_connect' "$mode=1")
        check "reconnect ($mode): ${last#* }" "$out" has "$out" "${last#* }"
        check "reconnect ($mode): ${last#* }, plain text" "$out" plain "$out"
    done
    rm -f "$state/last_profile"
    echo ch-se-1 >> "$T/home/.local/state/vpn/quarantine"
    out=$(connector "best_server_connect full" "$mode=1")
    check "every profile quarantined ($mode): vpn best says so too" "$out" has "$out" "profiles are quarantined"
    out=$(connector "secure_core_connect" "$mode=1")
    check "vpn secure, all quarantined ($mode): says so" "$out" has "$out" "All Secure Core profiles are quarantined"
    check "vpn secure, all quarantined ($mode): doesn't say to download any" "$out" lacks "$out" "Download"
done

# After a failed Secure Core connection the step stays on Secure Core
out=$(connector 'for k in timeout other; do for p in se-au-01 se-1; do echo "$k $p: $(openvpn_kind_step $k "/x/$p.ovpn")"; done; done')
for k in timeout other; do
    line=$(grep "^$k se-au-01" <<< "$out")
    check "failed Secure Core, $k: vpn secure, not vpn best" "$out" bash -c '[[ $0 == *"vpn secure"* && $0 != *"vpn best"* && $0 != *"vpn connect"* ]]' "$line"
    check "failed regular server, $k: still vpn best" "$out" has "$(grep "^$k se-1" <<< "$out")" "vpn best"
done

# One profile is not "1 profiles"
profiles_dir
out=$(connector 'connect_to_profile() { :; }; secure_core_connect')
check "vpn secure counts one profile as one" "$out" has "$out" "Found 1 secure core profile"
check "vpn secure counts one profile as one, no plural" "$out" lacks "$out" "1 secure core profiles"

# WireGuard is up: a record that can't be saved must not stop the rest (#476)
printf '[Interface]\n' > "$T/home/.config/vpn/locations/wg-SE-1.conf"
out=$(connector 'set -e; unset VPN_KILL_SWITCH; validate_profile_path() { return 0; }
    wg_profile_parse() { printf "endpoint=192.0.2.1\nport=51820\naddress=10.2.0.2/32\nmtu=1420\ndns=10.2.0.1\n" >&3; printf "[Interface]\n" >&3; }
    check_vpn_processes() { return 0; }; prepare_session_dir() { return 0; }
    write_session_file() { cat > /dev/null; }; drop_session_record() { :; }; notify_event() { :; }; pkill() { :; }
    wg_setup() { return 0; }; save_reconnect_state() { return 1; }
    apply_leak_protection() { echo PROTECTED; }; start_tunnel_watch() { echo WATCHED; }
    connect_wireguard_profile "$LOCATIONS_DIR/wg-SE-1.conf"')
check "WireGuard, a failed save: leak protection and the watcher still start" "$out" \
    bash -c '[[ $0 == *PROTECTED*WATCHED*rc=0* ]]' "$out"
# Any two-letter code is valid (a fixed list of 12 refused be, so the
# countries listed above could name one vpn connect refused); the format
# check stays
fresh
out=$(connector 'for c in be BE it se "b;" bel "" "../"; do validate_country_code "$c"; printf "[%s]=%s\n" "$c" "$?"; done')
for row in "[be]=0" "[BE]=0" "[it]=0" "[se]=0" "[b;]=1" "[bel]=1" "[]=1" "[../]=1"; do
    check "validate_country_code ${row}" "$out" has "$out" "$row"
done
fresh
printf 'client\n' > "$T/home/.config/vpn/locations/be-1.ovpn"
printf 'client\n' > "$T/home/.config/vpn/locations/se-1.ovpn"
out=$(in_env "$COPY" 'bash "$D/vpn-connector" countries; echo "rc=$?"' NO_COLOR=1)
check "vpn-connector countries: a be profile is listed" "$out" has "$out" "BE  (1 profiles)"
check "vpn-connector countries: and the next country too" "$out" has "$out" "SE  (1 profiles)"
check "vpn-connector countries: no error" "$out" lacks "$out" "Invalid country code"

profiles_dir
out=$(in_env "$COPY" 'bash "$D/vpn" connect xx; echo "rc=$?"' NO_COLOR=1)
check "vpn connect xx: lists se only" "$out" has "$out" "Countries you can connect to: se."

DOWNLOAD="account.protonvpn.com/downloads"
for mode in NO_COLOR VPN_ACCESSIBLE_MODE; do
    fresh
    LOC="$T/home/.config/vpn/locations"
    for call in "connect_by_country de" "connect_by_country" "connect_random de" "best_server_connect fast" \
        "list_profiles" "list_profiles de"; do
        out=$(connector "$call < /dev/null" "$mode=1")
        check "no profiles, $call ($mode): where to download them" "$out" has "$out" "$DOWNLOAD"
        check "no profiles, $call ($mode): into the profiles directory" "$out" has "$out" "$LOC"
        check "no profiles, $call ($mode): returns 1" "$out" has "$out" "rc=1"
    done
    # The profile picker only starts on a terminal (#403)
    if command -v script > /dev/null; then
        # shellcheck disable=SC2016  # expanded by the inner bash
        out=$(in_env "$COPY" 'script -qec "\"$BASH\" -c \"\$PICK\"" /dev/null < /dev/null | tr -d "\r"' "$mode=1" \
            PICK='source "$D/vpn-connector" > /dev/null 2>&1; set +e; interactive_profile_selection ""; echo "rc=$?"')
        check "no profiles, the picker ($mode): where to download them" "$out" has "$out" "$DOWNLOAD"
        check "no profiles, the picker ($mode): into the profiles directory" "$out" has "$out" "$LOC"
        check "no profiles, the picker ($mode): returns 1" "$out" has "$out" "rc=1"
    fi
    rmdir "$LOC"
    out=$(connector 'list_profiles' "$mode=1")
    check "no profiles directory, connector ($mode): The profiles directory not found" "$out" has "$out" "The profiles directory not found"
    check "no profiles directory, connector ($mode): where to download them" "$out" has "$out" "$DOWNLOAD"
    check "no profiles directory, connector ($mode): plain text" "$out" plain "$out"
    out=$(in_env "$COPY" 'bash "$D/vpn" list; echo "rc=$?"' "$mode=1")
    check "no profiles directory, vpn list ($mode): where to download them" "$out" has "$out" "$DOWNLOAD"
    check "no profiles directory, vpn list ($mode): returns 1" "$out" has "$out" "rc=1"
    check "no profiles directory, vpn list ($mode): plain text" "$out" plain "$out"
done
fresh
out=$(in_env "$COPY" 'bash "$D/best-vpn-profile" test xyz; echo "rc=$?"' NO_COLOR=1)
check "best-vpn-profile: keeps Invalid country code" "$out" has "$out" "Invalid country code: xyz"
check "best-vpn-profile: Fix: a two-letter code; vpn list" "$out" has "$out" "  Fix: a two-letter code, such as se; vpn list shows yours"
check "best-vpn-profile: returns 1" "$out" has "$out" "rc=1"

#############################################
echo -e "\n${T_BLUE}Process cleanup fails (D10, item 9)${T_NC}"
#############################################

# cleanup_case <shell code>: vpn-manager with OpenVPN 4242 that never goes
cleanup_case() {
    in_env "$COPY" 'source "$D/vpn-manager" > /dev/null 2>&1; set +e
        pgrep() { if [[ $1 == -g ]]; then return 1; fi; echo 4242; }
        discover_and_validate_vpn_processes() { echo 4242; }
        attempt_escalated_cleanup_with_timeout() { return 1; }
        verify_cleanup_success() { return 1; }; wait_for_pids_exit() { return 1; }
        validate_openvpn_process() { return 1; }; log_message() { :; }; notify_event() { :; }
        kill() { return 1; }
        '"$1"'
        echo "rc=$?"' NO_COLOR=1 "${@:2}"
}
for spec in "hierarchical_process_cleanup false" "hierarchical_process_cleanup true" "kill_all_vpn" "full_cleanup"; do
    for mode in NO_COLOR VPN_ACCESSIBLE_MODE; do
        fresh
        out=$(cleanup_case "$spec" "$mode=1")
        check "$spec ($mode): the PIDs" "$out" has "$out" "4242"
        check "$spec ($mode): NEXT STEPS:" "$out" has "$out" "NEXT STEPS: vpn kill"
        check "$spec ($mode): then vpn emergency-reset" "$out" has "$out" "vpn emergency-reset"
        check "$spec ($mode): which restarts NetworkManager" "$out" has "$out" "restarts NetworkManager"
        check "$spec ($mode): a reboot last" "$out" has "$out" "reboot"
        check "$spec ($mode): no Recommendation:" "$out" lacks "$out" "Recommendation:"
        check "$spec ($mode): no force mode" "$out" lacks "$out" "force mode"
        check "$spec ($mode): returns 1" "$out" has "$out" "rc=1"
        if [[ $mode == NO_COLOR ]]; then
            check "$spec ($mode): no escape codes" "$out" noesc "$out"
        else
            check "$spec ($mode): plain text" "$out" plain "$out"
        fi
    done
done

fresh
out=$(handler 'critical_process_error TEST 3 "System stability at risk"')
check "critical_process_error with a count: (3 active)" "$out" has "$out" "Multiple VPN processes detected (3 active)"
check "critical_process_error: vpn cleanup" "$out" has "$out" "vpn cleanup"
check "critical_process_error: then vpn kill" "$out" has "$out" "vpn kill"
out=$(handler 'critical_process_error TEST "" "System stability at risk"')
check "critical_process_error without a count: no parenthesis" "$out" lacks "$out" "active)"
check "critical_process_error without a count: no 'unknown'" "$out" lacks "$out" "unknown"
HEALTH="$WORK/health"
mkdir -p "$HEALTH"
command cp -a "$COPY/." "$HEALTH/"
cat > "$HEALTH/vpn-manager" << 'EOF'
#!/bin/bash
case "$1" in
    health) echo "CRITICAL WARNING: 3 OpenVPN processes detected!" >&2; exit 1 ;;
    *) exit 1 ;;
esac
EOF
fresh
out=$(in_env "$HEALTH" 'bash "$D/vpn" connect se; echo "rc=$?"' NO_COLOR=1)
check "vpn connect, cleanup failed: the count from vpn-manager health" "$out" has "$out" "(3 active)"
check "vpn connect, cleanup failed: then vpn kill" "$out" has "$out" "vpn kill"
check "vpn connect, cleanup failed: exit status 1" "$out" has "$out" "rc=1"

#############################################
echo -e "\n${T_BLUE}OpenVPN could not be started (D10, item 13)${T_NC}"
#############################################

# start_fails <log line> [VAR=value...]: start_openvpn_daemon with sudo
# failing (the fake) and openvpn.log holding the line
start_fails() {
    printf 'client\nremote 192.0.2.1 1194\n' > "$T/home/.config/vpn/locations/se-1.ovpn"
    printf 'u\np\n' > "$T/home/.config/vpn/vpn-credentials.txt"
    chmod 600 "$T/home/.config/vpn/vpn-credentials.txt"
    [[ -n $1 ]] && printf '2026-12-24 10:00:00 %s\n' "$1" > "$T/session/openvpn.log"
    connector 'validate_profile_content() { return 0; }; prepare_session_dir() { return 0; }
        write_session_file() { cat > /dev/null; }; keep_previous_openvpn_log() { :; }
        session_record_text() { :; }; drop_session_record() { :; }; dns_helper_usable() { return 1; }
        warn_dns_not_managed() { :; }
        start_openvpn_daemon "$LOCATIONS_DIR/se-1.ovpn"' "${@:2}"
}
for mode in NO_COLOR VPN_ACCESSIBLE_MODE; do
    fresh
    out=$(start_fails "Options error: Unrecognized option or missing or extra parameter(s) in profile.ovpn:3: frobnicate (2.6.12)" "$mode=1")
    check "start failed ($mode): the message stays" "$out" has "$out" "OpenVPN could not be started"
    check "start failed ($mode): DETAILS: OpenVPN's line" "$out" has "$out" "DETAILS: Options error: Unrecognized option"
    check "start failed ($mode): an option refused → download the profile again" "$out" has "$out" "account.protonvpn.com/downloads"
    check "start failed ($mode): returns 1" "$out" has "$out" "rc=1"
    check "start failed ($mode): plain text" "$out" plain "$out"
    fresh
    out=$(start_fails "" "$mode=1")
    check "start failed, sudo denied ($mode): vpn doctor" "$out" has "$out" "vpn doctor"
    check "start failed, sudo denied ($mode): no download step" "$out" lacks "$out" "downloads"
    check "start failed, sudo denied ($mode): returns 1" "$out" has "$out" "rc=1"
done
fresh
out=$(start_fails "Error reading auth-user-pass file FAKESECRET4 failed" NO_COLOR=1)
log=$(cat "$T/home/.local/state/vpn/"*.log 2> /dev/null)
check "start failed: nothing raw on screen" "$out" lacks "$out" "FAKESECRET"
check "start failed: nothing raw in the logs" "$log" lacks "$log" "FAKESECRET"

#############################################
echo -e "\n${T_BLUE}Printed steps are safe to paste and print (security review)${T_NC}"
#############################################

# A control byte inside a denied word must not let the line through once
# the byte is stripped
fresh
printf '2026-12-24 10:00:00 Options error: pass\001word=FAKESECRET5\n2026-12-24 10:00:00 Options error: auth-to\033ken FAKESECRET6\n' > "$T/session/openvpn.log"
out=$(connector 'openvpn_failure_reason')
check "a control byte inside a denied word doesn't pass the denylist" "$out" lacks "$out" "FAKESECRET"

# A path that holds shell syntax is printed shell-quoted, never inside
# double quotes where $( ) would run when pasted
fresh
odd="$T/home/odd\$(touch pwned)/vpn-credentials.txt"
out=$(validators 'validate_credentials_file "$F"' F="$odd")
check "an odd credentials path is not printed in double quotes" "$out" lacks "$out" "\"$odd\""
check "... it is printed shell-quoted" "$out" has "$out" "$(printf '%q' "$odd")"
out=$(validators 'quote_path "/home/m/.config/vpn/vpn-credentials.txt"')
check "a plain path stays in double quotes" "$out" has "$out" '"/home/m/.config/vpn/vpn-credentials.txt"'
fresh
out=$(connector 'openvpn_kind_step profile "$F"' F="$T/x\$(id).ovpn")
check "the profile step quotes the profile path" "$out" has "$out" "$(printf '%q' "$T/x\$(id).ovpn")"

# The invalid country code is printed without its control characters
fresh
out=$(connector 'find_profiles_by_country "$(printf "\033[")"' NO_COLOR=1)
check "an invalid code with ESC prints no ESC" "$(cat -A <<< "$out" | head -3)" noesc "$out"

#############################################
echo -e "\n${T_BLUE}Every vpn_error call above had a next step (D11 item 1)${T_NC}"
#############################################

calls=$(wc -l < "$CALLS")
bad=$(awk -F'\t' '$1 < 6 || $2 == ""' "$CALLS")
check "vpn_error was called (the wrapper records)" "$calls calls" test "$calls" -gt 0
check "every recorded call had 6 arguments and a step" "$bad" test -z "$bad"

#############################################
echo -e "\n${T_BLUE}Static checks of src/ (D11 items 2-8)${T_NC}"
#############################################

# calls_of <name> <file...>: each call of the function at a command
# position, continued lines joined, as <file>:<line> TAB <words> TAB
# <word1>\x1f<word2>... An awk that honours quotes counts the words
# ("" is one word). Comment lines are skipped; a call whose line above
# is "# no next step: <why>" is marked with words = "ok".
calls_of() {
    local name=$1
    shift
    awk -v name="$name" '
    function tokenize(s, words,   i, c, n, w, inw, sq, dq, dep, stop) {
        n = 0; w = ""; inw = 0; sq = 0; dq = 0; dep = 0; stop = ""
        for (i = 1; i <= length(s); i++) {
            c = substr(s, i, 1)
            if (sq) { if (c == "\047") sq = 0; else w = w c; continue }
            if (dq) {
                if (c == "\\") { w = w substr(s, i + 1, 1); i++; continue }
                if (c == "$" && substr(s, i + 1, 1) == "(") { dep++; w = w "$("; i++; continue }
                if (c == ")" && dep > 0) dep--
                if (c == "\"" && dep == 0) { dq = 0; continue }
                w = w c; continue
            }
            if (dep > 0) { if (c == "(") dep++; if (c == ")") dep--; w = w c; continue }
            if (c == "\\") { w = w substr(s, i + 1, 1); i++; inw = 1; continue }
            if (c == "\047") { sq = 1; inw = 1; continue }
            if (c == "\"") { dq = 1; inw = 1; continue }
            if (c == "$" && substr(s, i + 1, 1) == "(") { dep = 1; w = w "$("; i++; inw = 1; continue }
            if (c == " " || c == "\t") { if (inw) { words[++n] = w; w = ""; inw = 0 }; continue }
            if (c ~ /[;|&<>)}]/) { stop = c; break }
            if (c == "#" && !inw) break
            w = w c; inw = 1
        }
        if (inw) {
            # "2>" ends the call: the 2 is a file descriptor, not a word
            if (!(stop == ">" && w ~ /^[0-9]$/)) words[++n] = w
        }
        return n
    }
    FNR == 1 { prev = ""; joined = ""; start = 0 }
    {
        line = $0
        if (joined == "") start = FNR
        if (line ~ /\\$/) { joined = joined substr(line, 1, length(line) - 1) " "; next }
        line = joined line; joined = ""
        if (line ~ /^[[:space:]]*#/) { prev = line; next }
        re = "(^[[:space:]]*|[;&|{!()][[:space:]]*|(then|do|else|elif|if)[[:space:]]+)" name "([[:space:]]|$)"
        if (match(line, re) && line !~ (name "[[:space:]]*\\(\\)")) {
            rest = substr(line, RSTART + RLENGTH)
            delete words
            n = tokenize(rest, words)
            out = ""
            for (k = 1; k <= n; k++) out = out (k > 1 ? "\037" : "") words[k]
            marked = (prev ~ /#[[:space:]]*no next step:/) ? "ok" : n
            printf "%s:%d\t%s\t%s\n", FILENAME, start, marked, out
        }
        prev = line
    }' "$@"
}

# The files that call the handler (helper bodies, in the handler itself,
# are skipped: their arguments are variables)
mapfile -t CALLERS < <(grep -lE '\b(vpn_error|file_not_found_error|process_error|dependency_error|network_error)\b' "$SRC"/* |
    grep -v '/vpn-error-handler$')

# lint_vpn_error <file...>: prints each call without a step (fewer than 6
# arguments, or an empty 6th), unless marked
lint_vpn_error() {
    local where n words
    while IFS=$'\t' read -r where n words; do
        [[ $n == ok ]] && continue
        local -a w=()
        IFS=$'\037' read -ra w <<< "$words"
        if ((n < 6)) || [[ -z ${w[5]:-} ]]; then echo "$where ($n arguments)"; fi
    done < <(calls_of vpn_error "$@")
}

bad=$(lint_vpn_error "${CALLERS[@]}")
check "every vpn_error call in src/ has a next step (lint)" "$bad" test -z "$bad"
n=$(calls_of vpn_error "${CALLERS[@]}" | wc -l)
# Every line that names a function at all (comments and definitions left
# out) is a call the parser finds: none slips past the lint
for name in vpn_error file_not_found_error process_error dependency_error network_error; do
    found=$(calls_of "$name" "${CALLERS[@]}" | wc -l)
    named=$(cat "${CALLERS[@]}" | grep -vE '^[[:space:]]*#' | grep -E "(^|[^a-z_])$name([[:space:]]|\$)" |
        grep -cvE "${name}[[:space:]]*\(\)" || true)
    check "the parser finds every $name call ($named named)" "found $found" test "$found" -eq "$named"
done
check "the lint finds the vpn_error calls (≥ 10)" "found $n" test "$n" -ge 10
planted="$WORK/planted"
printf '#!/bin/bash\nf() {\n    vpn_error "$ERROR_HIGH" "$C" "$ERR_X" "msg" ""\n    echo vpn_errors.log\n    vpn_error "$ERROR_HIGH" "$C" \\\n        "$ERR_X" "msg" "" "a step"\n}\n' > "$planted"
bad=$(lint_vpn_error "$planted")
check "positive control: the lint catches a planted call without a step" "$bad" has "$bad" "planted:3 (5 arguments)"
check "positive control: a continued call with a step passes" "$bad" lacks "$bad" "planted:5"
check "positive control: vpn_errors.log isn't a call" "$bad" test "$(wc -l <<< "$bad")" -eq 1

# arity <name> <min> <max> <file...>: prints each call whose argument count
# is outside the range
arity() {
    local name=$1 min=$2 max=$3 where n words
    shift 3
    while IFS=$'\t' read -r where n words; do
        [[ $n == ok ]] && continue
        if ((n < min || n > max)); then echo "$where: $name with $n arguments"; fi
    done < <(calls_of "$name" "$@")
}
bad=$(
    arity file_not_found_error 4 4 "${CALLERS[@]}"
    arity process_error 4 4 "${CALLERS[@]}"
    arity dependency_error 2 99 "${CALLERS[@]}"
    arity network_error 2 3 "${CALLERS[@]}"
)
check "every helper call has the arguments of D1" "$bad" test -z "$bad"
# A helper's step is never given as an empty literal
bad=$(for spec in file_not_found_error:4 process_error:4 network_error:3; do
    calls_of "${spec%%:*}" "${CALLERS[@]}" | while IFS=$'\t' read -r where n words; do
        IFS=$'\037' read -ra w <<< "$words"
        idx=${spec##*:}
        if ((n >= idx)) && [[ -z ${w[idx - 1]} ]]; then echo "$where: ${spec%%:*} with an empty step"; fi
    done
done)
check "no helper call passes an empty step" "$bad" test -z "$bad"
# dependency_error takes program names, never a command or a sentence
bad=$(calls_of dependency_error "${CALLERS[@]}" | while IFS=$'\t' read -r where n words; do
    IFS=$'\037' read -ra w <<< "$words"
    for arg in "${w[@]:1}"; do
        [[ $arg =~ ^[a-z0-9._-]+$ || $arg == \$* ]] || echo "$where: '$arg'"
    done
done)
check "dependency_error is given program names only" "$bad" test -z "$bad"
printf '#!/bin/bash\nfile_not_found_error "$C" "$f" "Check it"\n' > "$planted"
bad=$(arity file_not_found_error 4 4 "$planted")
check "positive control: an old-form file_not_found_error call is caught" "$bad" test -n "$bad"

# The commands vpn help lists: the first word of each line indented by
# exactly two spaces, in the sections before "Global options"
fresh
help_commands=$(in_env "$SRC" 'bash "$D/vpn" help' NO_COLOR=1 | sed '/^Global options/,$d' |
    grep -E '^  [a-z]' | awk '{print $1}' | sort -u)
check "vpn help lists commands (connect, kill, doctor)" "$help_commands" \
    eval 'grep -qx connect <<< "$help_commands" && grep -qx kill <<< "$help_commands" && grep -qx doctor <<< "$help_commands"'

# Prose that matches "vpn <word>" without naming a command. Kept short.
IGNORED_WORDS=" " # none needed today

# step_texts <file...>: the text of every next step: NEXT STEPS and Fix:
# lines, and the step arguments of vpn_error and the helpers
step_texts() {
    local where n words
    grep -hoE '(NEXT STEPS|Fix:).*' "$@" 2> /dev/null
    # Steps built by a function (session_files_step): its body
    awk '/^[a-z_]+_step\(\) \{/,/^}/' "$@" 2> /dev/null
    local spec name idx
    for spec in vpn_error:6 file_not_found_error:4 process_error:4 network_error:3; do
        name=${spec%%:*} idx=${spec##*:}
        while IFS=$'\t' read -r where n words; do
            local -a w=()
            IFS=$'\037' read -ra w <<< "$words"
            echo "${w[idx - 1]:-}"
        done < <(calls_of "$name" "$@")
    done
}

# unknown_commands <file...>: the vpn <word> in steps that vpn help
# doesn't list
unknown_commands() {
    step_texts "$@" | grep -oE '\bvpn [a-z][a-z-]*' | awk '{print $2}' | sort -u |
        while IFS= read -r word; do
            grep -qx -- "$word" <<< "$help_commands" && continue
            [[ $IGNORED_WORDS == *" $word "* ]] && continue
            echo "vpn $word"
        done
}
mapfile -t ALL_SRC < <(find "$SRC" -maxdepth 1 -type f)
bad=$(unknown_commands "${ALL_SRC[@]}")
check "every vpn command in a next step is one vpn help lists" "$bad" test -z "$bad"
printf '#!/bin/bash\nprocess_error "$C" "msg" "details" "Try vpn kill-all"\necho "  Fix: vpn frobnicate"\n' > "$planted"
bad=$(unknown_commands "$planted")
check "positive control: a planted vpn kill-all is caught" "$bad" has "$bad" "vpn kill-all"
check "positive control: a planted Fix: vpn frobnicate is caught" "$bad" has "$bad" "vpn frobnicate"

bad=$(grep -nE 'COMPONENT:|vpn help error' "${ALL_SRC[@]}")
check "nothing on screen says COMPONENT: or vpn help error" "$bad" test -z "$bad"

# Root code stays off the user's log (#179)
ROOT_CODE=("$SRC/vpn-validators" "$SRC/vpn-kill-switch" "$SRC/vpn-utils" "$PROJECT_ROOT"/etc/NetworkManager/dispatcher.d/* "$PROJECT_ROOT"/etc/elogind/system-sleep/*)
bad=$(for name in vpn_error file_not_found_error process_error dependency_error network_error critical_process_error; do
    calls_of "$name" "${ROOT_CODE[@]}"
done)
check "root code calls no vpn_error or helper (#179)" "$bad" test -z "$bad"

bad=$(grep -n 'Check installation and file permissions' "$SRC/vpn")
check "src/vpn has no 'Check installation and file permissions'" "$bad" test -z "$bad"
n=$(grep -cE '^component_missing\(\) \{' "$SRC/vpn")
check "component_missing is defined once" "defined $n times" test "$n" -eq 1
n=$(calls_of component_missing "$SRC/vpn" | wc -l)
check "the 21 component checks use component_missing" "$n calls" test "$n" -eq 21
n=$(calls_of file_not_found_error "$SRC/vpn" | wc -l)
check "src/vpn calls file_not_found_error only in component_missing and for the profiles directory" "$n calls" test "$n" -eq 2

# Every key of ERROR_TEMPLATES and ERROR_ACTIONS is read somewhere
keys=$(sed -n '/^declare -A ERROR_\(TEMPLATES\|ACTIONS\)=(/,/^)/p' "$SRC/vpn-error-handler" |
    grep -oE '^\s*\["[A-Z_]+"\]' | tr -d ' []"' | sort -u)
bad=""
for array in ERROR_TEMPLATES ERROR_ACTIONS; do
    for key in $(sed -n "/^declare -A $array=(/,/^)/p" "$SRC/vpn-error-handler" | grep -oE '^\s*\["[A-Z_]+"\]' | tr -d ' []"'); do
        grep -qF -- "${array}[$key]" "${ALL_SRC[@]}" || bad+=" ${array}[$key]"
    done
done
check "the templates have keys" "$keys" test -n "$keys"
check "every ERROR_TEMPLATES and ERROR_ACTIONS key is read in src/" "unread:$bad" test -z "$bad"

# vpn-doctor: the package names (D3) and the reinstall step (D2)
bad=$(grep -n 'pacman -S \${missing\[\*\]}' "$SRC/vpn-doctor")
check "vpn-doctor's Install with: maps programs to packages" "$bad" test -z "$bad"
check "vpn-doctor's component lines say how to reinstall" "" \
    test "$(grep -cF 'Fix: $(reinstall_advice)' "$SRC/vpn-doctor")" -eq 2
check "the connector's OpenVPN-path step uses package_for_program" "" \
    grep -qF 'package_for_program openvpn' "$SRC/vpn-connector"

echo ""
echo -e "${T_BLUE}Results: $TESTS_PASSED/$TESTS_RUN passed${T_NC}"
if [[ $TESTS_FAILED -gt 0 ]]; then
    for t in "${FAILED_TESTS[@]}"; do echo -e "  ${T_RED}✗${T_NC} $t"; done
    exit 1
fi
exit 0
