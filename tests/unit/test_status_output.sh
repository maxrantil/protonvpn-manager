#!/bin/bash
# ABOUTME: Tests for vpn status output order (#197): the external IP, which may wait on the network, comes last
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

echo
echo "Results: $TESTS_PASSED/$TESTS_RUN passed"
if [[ $TESTS_FAILED -gt 0 ]]; then
    printf '  failed: %s\n' "${FAILED_TESTS[@]}"
    exit 1
fi
exit 0
