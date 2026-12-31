#!/bin/bash
# ABOUTME: Tests that every colour goes through vpn-colors (#174 stage 1): NO_COLOR removes all of it, normal output is unchanged
# ABOUTME: Fixtures of real outputs (UPDATE_FIXTURES=1 rewrites them), the bold variables, and a grep for hard-coded escape codes

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
SRC_DIR="$PROJECT_ROOT/src"
FIXTURES="$PROJECT_ROOT/tests/fixtures/color"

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

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/home/.config/vpn/locations"
for p in se-1 se-2 ch-3; do
    printf 'client\nremote 192.0.2.1 1194\n' > "$WORK/home/.config/vpn/locations/$p.ovpn"
done

# The pinned environment every capture runs in; $2.. = extra variables
pinned() {
    env -i PATH=/usr/bin:/bin HOME="$WORK/home" XDG_STATE_HOME="$WORK/home/.local/state" \
        XDG_CACHE_HOME="$WORK/home/.cache" XDG_RUNTIME_DIR="$WORK/run" VPN_CONFIG_DIR="$WORK/home/.config/vpn" \
        TERM=dumb COLUMNS=80 LC_ALL=C.UTF-8 TZ=UTC SRC_DIR="$SRC_DIR" WORK="$WORK" "$@"
}

# A snippet with vpn-colors sourced (and NO_COLOR as the caller set it),
# then the named functions of a script; errexit off for the snippet
# Args: $1 = script in src/, $2 = function names (regex alternation), $3 = snippet, $4.. = env
run_fns() {
    local script=$1 fns=$2 code=$3
    shift 3
    pinned "$@" FILE="$SRC_DIR/$script" FNS="$fns" "$BASH" -c '
        source "$SRC_DIR/vpn-colors"
        set +e +u
        # shellcheck disable=SC1090
        source <(sed -n -E "/^($FNS)\(\) \{\$/,/^\}\$/p" "$FILE")
        '"$code" 2>&1
}

# Every output this test compares, into directory $1 (NO_COLOR as $2)
capture_all() {
    local dir=$1 nc=${2:-}
    local -a env=()
    [[ -n $nc ]] && env=(NO_COLOR=1)
    mkdir -p "$dir"
    pinned "${env[@]}" "$BASH" "$SRC_DIR/vpn" help > "$dir/help.out" 2>&1
    run_fns vpn-manager 'show_status' '
        VPN_PID_FILE=$WORK/none.pid VPN_LOG_FILE=$WORK/none.log
        check_process_health() { return 2; }
        is_vpn_running() { return 0; }
        get_vpn_pid() { echo 4242; }
        get_vpn_interface() { echo tun0; }
        get_interface_ip() { echo 10.96.0.26; }
        get_vpn_gateway() { echo 10.96.0.1; }
        get_cached_external_ip() { echo 203.0.113.7; }
        show_dns_state() { echo "  DNS guard: on"; }
        show_watch_state() { :; }
        wireguard_session_up() { return 1; }
        count_tunnels() { echo 1; }
        log_message() { :; }
        notify_event() { :; }
        ps() { echo " 01:02"; }
        show_status' "${env[@]}" > "$dir/status.out"
    run_fns vpn-connector 'announce_connection_status' '
        detect_accessibility_mode() { return 1; }
        for st in initializing establishing configuring verifying connected failed; do
            announce_connection_status "$st" "stage $st"
        done' "${env[@]}" > "$dir/progress.out"
    run_fns vpn-connector 'list_profiles|is_secure_core|secure_core_name|shown_name' '
        LOCATIONS_DIR=$WORK/home/.config/vpn/locations
        get_cached_profiles() { printf "%s\n" "$LOCATIONS_DIR"/*.ovpn; }
        find_profiles_by_country() { printf "%s\n" "$LOCATIONS_DIR"/se-*.ovpn; }
        quarantine_mark() { :; }
        list_profiles; list_profiles se detailed; list_profiles zz' "${env[@]}" > "$dir/list.out"
    run_fns vpn-manager 'reconnect_number|show_reconnect_number|handle_config_auto_reconnect|handle_config_dead_peer_recovery' '
        VPN_DIR=$WORK/none
        declare -A CFG=()
        set_config_value() { CFG[$1]=$2; }
        get_config_value() { echo "${CFG[$1]:-$2}"; }
        handle_config_auto_reconnect status
        handle_config_auto_reconnect on
        handle_config_auto_reconnect status
        handle_config_auto_reconnect off
        handle_config_dead_peer_recovery status
        handle_config_dead_peer_recovery off
        handle_config_dead_peer_recovery status' "${env[@]}" > "$dir/config.out"
    # Paths inside the work directory are the same in every run
    sed -i "s|$WORK|<WORK>|g" "$dir"/*.out
}

echo -e "${T_BLUE}========================================${T_NC}"
echo -e "${T_BLUE}Colour through vpn-colors (#174 stage 1)${T_NC}"
echo -e "${T_BLUE}========================================${T_NC}"

if [[ ${UPDATE_FIXTURES:-} == 1 ]]; then
    rm -rf "$FIXTURES"
    capture_all "$FIXTURES"
    echo "Fixtures written to $FIXTURES"
fi

# 1. Normal output is byte for byte the fixtures, each non-empty and coloured
capture_all "$WORK/now"
for f in "$FIXTURES"/*.out; do
    name=${f##*/}
    check "$name: non-empty and coloured (a broken stub can't pass)" "" \
        bash -c '[[ -s $0 ]] && LC_ALL=C grep -q $'"'"'\x1b'"'"' "$0"' "$f"
    check "$name: the same bytes as the fixture" "$(diff "$f" "$WORK/now/$name" | head -5)" cmp -s "$f" "$WORK/now/$name"
done
check "every fixture is still produced (and nothing new is missing one)" "" \
    bash -c '[[ $(ls "$0") == "$(ls "$1")" ]]' "$FIXTURES" "$WORK/now"

# 2. With NO_COLOR, no ESC byte in any output (and the check catches one)
capture_all "$WORK/nc" 1
bad=$(LC_ALL=C grep -l $'\x1b' "$WORK/nc"/*.out 2> /dev/null | sed 's|.*/||' | tr '\n' ' ')
check "with NO_COLOR, no output has an escape code" "$bad" test -z "$bad"
printf 'x\033[1;31my\n' > "$WORK/control"
check "the ESC check finds a known escape code (positive control)" "" bash -c 'LC_ALL=C grep -q $'"'"'\x1b'"'"' "$0"' "$WORK/control"

# 3. The bold variables are the codes the scripts used, and empty with NO_COLOR
out=$(pinned "$BASH" -c 'source "$SRC_DIR/vpn-colors"; printf "%s|" "$BOLD_RED" "$BOLD_GREEN" "$BOLD_YELLOW" "$BOLD_CYAN" "$BOLD_GRAY" "$NC"')
check "BOLD_RED, BOLD_GREEN, BOLD_YELLOW, BOLD_CYAN, BOLD_GRAY and NC are the codes in use" "$out" \
    test "$out" == '\033[1;31m|\033[1;32m|\033[1;33m|\033[1;36m|\033[1;90m|\033[0m|'
out=$(pinned NO_COLOR=1 "$BASH" -c 'source "$SRC_DIR/vpn-colors"; printf "%s|" "$BOLD_RED" "$BOLD_GREEN" "$BOLD_YELLOW" "$BOLD_CYAN" "$BOLD_GRAY" "$NC"')
check "with NO_COLOR they are all empty" "$out" test "$out" == '||||||'

# 4. No hard-coded escape code in src/ outside vpn-colors (comments aside)
hits=$(grep -nE '\\033\[|\\e\[|\\x1[bB]|\\u001[bB]' "$SRC_DIR"/* | grep -v "^$SRC_DIR/vpn-colors:" |
    grep -vE '^[^:]+:[0-9]+:[[:space:]]*#')
check "no hard-coded escape code in src/ outside vpn-colors" "$(head -5 <<< "$hits") ($(grep -c . <<< "$hits") lines)" test -z "$hits"

# 5. Every use of the variables is inside a double-quoted echo -e or -ne
#    (where they expand to the same bytes the literal codes gave)
odd=$(grep -nE '\$\{(BOLD_(RED|GREEN|YELLOW|CYAN|GRAY)|NC)(:-)?\}' "$SRC_DIR"/vpn-connector "$SRC_DIR"/vpn-manager \
    "$SRC_DIR"/vpn "$SRC_DIR"/vpn-utils | grep -vE 'echo -n?e "|printf .%b' | grep -vE '^[^:]+:[0-9]+:[[:space:]]*#')
check "every BOLD_* and NC use is in a double-quoted echo -e" "$(head -5 <<< "$odd")" test -z "$odd"

echo ""
echo -e "${T_BLUE}Results: $TESTS_PASSED/$TESTS_RUN passed${T_NC}"
if [[ $TESTS_FAILED -gt 0 ]]; then
    for t in "${FAILED_TESTS[@]}"; do echo -e "  ${T_RED}✗${T_NC} $t"; done
    exit 1
fi
exit 0
