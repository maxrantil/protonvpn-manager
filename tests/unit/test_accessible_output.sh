#!/bin/bash
# ABOUTME: Tests for accessible output (#403): today's normal output byte for byte (fixtures), --no-accessible and the prompts
# ABOUTME: A copy of src/ with stubs first on PATH, under env -i and timeout; tests/fixtures/accessible (UPDATE_FIXTURES=1 rewrites them)
# shellcheck disable=SC2016  # snippets are expanded by the inner bash

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
SRC_DIR="$PROJECT_ROOT/src"
FIXTURES="$PROJECT_ROOT/tests/fixtures/accessible"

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
        [[ -n $detail ]] && echo -e "    $(cat -v <<< "$detail" | head -12)"
    fi
    return 0
}

skip() {
    TESTS_RUN=$((TESTS_RUN + 1))
    TESTS_PASSED=$((TESTS_PASSED + 1))
    echo -e "  ${T_GREEN}✓${T_NC} $1 (skipped: $2)"
}

if [[ ${UPDATE_FIXTURES:-} == 1 && -n ${CI:-} ]]; then
    echo "UPDATE_FIXTURES=1 is refused under CI: fixtures are written on a developer machine and reviewed" >&2
    exit 1
fi

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
BIN="$WORK/bin"     # a copy of src/
STUBS="$WORK/stubs" # first on PATH: pgrep, gsettings, ping, stat, curl, sudo
CALLS="$WORK/calls" # every stub call, one line each
mkdir -p "$BIN" "$STUBS"
command cp -f "$SRC_DIR"/* "$BIN/"
# pgrep says orca runs when $WORK/orca exists, and nothing else runs
cat > "$STUBS/pgrep" << EOF
#!/bin/sh
echo "pgrep \$*" >> "$CALLS"
[ -f "$WORK/orca" ] && case "\$*" in *orca*) exit 0 ;; esac
exit 1
EOF
cat > "$STUBS/gsettings" << EOF
#!/bin/sh
echo "gsettings \$*" >> "$CALLS"
echo false
EOF
# ping: fixed round trips per host (best-vpn-profile)
cat > "$STUBS/ping" << EOF
#!/bin/sh
echo "ping \$*" >> "$CALLS"
for host; do :; done
case \$host in
    192.0.2.10) avg=23.4 ;;
    192.0.2.11) avg=41 ;;
    192.0.2.12) avg=118.25 ;;
    *) exit 1 ;;
esac
echo "rtt min/avg/max/mdev = 1.0/\$avg/2.0/0.1 ms"
EOF
# stat: the real one, with three sizes pinned in vpn-state's listing: a
# directory's own size depends on the filesystem, and last_profile and
# vpn_profiles.cache hold a path under the temp directory
cat > "$STUBS/stat" << 'EOF'
#!/bin/bash
if [[ ${2:-} != '%n\0%s\0%Y\0%a\0%u\0%d\0%i\0%F\0' ]]; then
    exec /usr/bin/stat "$@"
fi
while IFS= read -r -d '' name && mapfile -t -d '' -n 7 f && ((${#f[@]} == 7)); do
    case ${f[6]}:$name in
        directory:*) f[0]=196 ;;
        *:*/last_profile) f[0]=75 ;;
        *:*/vpn_profiles.cache) f[0]=98 ;;
    esac
    printf '%s\0' "$name" "${f[@]}"
done < <(/usr/bin/stat "$@")
EOF
for s in curl sudo; do
    printf '#!/bin/sh\necho "%s $*" >> "%s"\nexit 1\n' "$s" "$CALLS" > "$STUBS/$s"
done
chmod +x "$STUBS"/*

NOW=1800000000 # the clock vpn-state and the speedtest see
LOCALE=C
locale -a 2> /dev/null | grep -qix 'c\.utf-\?8' && LOCALE=C.UTF-8

# fresh: a new, empty home in its own folder under WORK, and the
# environment every run uses (ENVV); nothing of the real user's
CASE_N=0
fresh() {
    CASE_N=$((CASE_N + 1))
    T="$WORK/c$CASE_N"
    H="$T/home"
    K="$H/.config/vpn"
    L="$K/locations"
    S="$H/.local/state/vpn"
    RT="$T/run"
    SYS="$T/sysrun"
    mkdir -p "$L" "$S" "$RT" "$SYS"
    chmod 700 "$K" "$L" "$S" "$RT"
    : > "$CALLS"
    rm -f "$WORK/orca"
    ENVV=(env -i PATH="$STUBS:/usr/bin:/bin" HOME="$H" XDG_CONFIG_HOME="$H/.config"
        XDG_STATE_HOME="$H/.local/state" XDG_CACHE_HOME="$H/.cache" XDG_RUNTIME_DIR="$RT"
        VPN_CONFIG_DIR="$K" LOCATIONS_DIR="$L" VPN_TUNNEL_WATCH="$T/none" VPN_TUNNEL_WATCH_PID="$T/none.pid"
        VPN_STATE_TEST=1 VPN_STATE_SYSTEM_ROOT="$SYS" STATE_NOW="$NOW" SPEEDTEST_NOW="$NOW"
        TERM=dumb COLUMNS=80 LINES=24 LC_ALL="$LOCALE" LC_NUMERIC=C TZ=UTC
        BIN="$BIN" WORK="$WORK" T="$T")
}

# run <command...>: under the pinned environment and a timeout; stdout and
# stderr together, temp paths replaced with @T@ (the case) and @W@ (the rest)
run() {
    timeout 20 "${ENVV[@]}" "$@" 2>&1 | sed "s|$T|@T@|g; s|$WORK|@W@|g"
}

# The profiles: one plain, one quarantined, a Secure Core one, and one
# without a remote line
profiles() {
    printf 'client\nproto udp\nremote 192.0.2.10 1194\n' > "$L/se-45.protonvpn.udp.ovpn"
    printf 'client\nproto udp\nremote 192.0.2.11 1194\n' > "$L/se-46.protonvpn.udp.ovpn"
    printf 'client\nproto udp\nremote 192.0.2.12 1194\n# Secure Core\n' > "$L/ch-se-01.protonvpn.udp.ovpn"
    printf 'client\nproto udp\n' > "$L/dk-7.protonvpn.udp.ovpn"
    printf 'se-46.protonvpn.udp\n' > "$S/quarantine"
    chmod 600 "$L"/*.ovpn "$S/quarantine"
}

# age <seconds> <path>...: sets the mtime to NOW - seconds
age() {
    local secs=$1
    shift
    touch -h -d "@$((NOW - secs))" -- "$@"
}

# A state tree for vpn state: every group, an older version's file, a
# problem (a world-readable credentials file) and a missing place (no
# cache directory)
state_tree() {
    profiles
    printf 'KEY=1\n' > "$K/config"
    printf 'u\np\n' > "$K/vpn-credentials.txt"
    printf '%s\n' "$L/se-45.protonvpn.udp.ovpn" > "$S/last_profile"
    sha256sum "$L/se-45.protonvpn.udp.ovpn" | cut -d' ' -f1 > "$S/last_profile.sha256"
    printf 'status=enabled\n' > "$S/kill_switch.state"
    printf '%s\tse-45.protonvpn.udp\t87.5\t12.3\t41\n' "$((NOW - 86400))" > "$S/throughput.tsv"
    local f
    for f in vpn_connect.log vpn_manager.log vpn_errors.log; do
        echo "[log] line" > "$S/$f"
    done
    printf '# VPN Profile Cache\n# CACHE_MTIME=1\n# CACHE_DIR=%s\n' "$L" > "$S/vpn_profiles.cache"
    echo old > "$S/openvpn.log"
    mkdir -p "$RT/vpn"
    chmod 700 "$RT/vpn"
    : > "$RT/vpn/vpn_connect.lock"
    mkdir -p "$SYS/protonvpn-manager-watch"
    echo "connected" > "$SYS/protonvpn-manager-watch/state"
    find "$K" "$S" "$RT/vpn" -type f -exec chmod 600 {} +
    chmod 644 "$K/vpn-credentials.txt"
    age 7200 "$K"/* "$L"/*.ovpn "$S"/* "$RT/vpn"/*
    age 600000 "$S/openvpn.log"
}

# fixture <mode> <name> <file>: compares the file with
# tests/fixtures/accessible/<mode>/<name>.out (diff); UPDATE_FIXTURES=1
# writes it instead. Either way the output must be non-empty and hold no
# sign of a broken stub.
fixture() {
    local mode=$1 name=$2 file=$3 want="$FIXTURES/$1/$2.out" bad=""
    [[ -s $file ]] || bad+=" empty"
    grep -q 'command not found' "$file" && bad+=" command-not-found"
    grep -q 'No such file' "$file" && bad+=" no-such-file"
    check "$mode/$name: a real output (not empty, no broken stub)" "$bad" test -z "$bad"
    if [[ ${UPDATE_FIXTURES:-} == 1 ]]; then
        mkdir -p "${want%/*}"
        command cp -f "$file" "$want"
    fi
    check "$mode/$name: matches the fixture byte for byte" "$(diff "$want" "$file" 2>&1)" cmp -s "$want" "$file"
}

echo -e "${T_BLUE}========================================${T_NC}"
echo -e "${T_BLUE}Accessible output (#403)${T_NC}"
echo -e "${T_BLUE}========================================${T_NC}"

# --- 1. Today's normal output (characterisation, D6) ---------------------------
# Captured before any #403 change; they guard the normal output for all
# three PRs
O="$WORK/out"
mkdir -p "$O"

fresh
state_tree
run "$BASH" "$BIN/vpn" state > "$O/state.out"
fixture normal state "$O/state.out"
run "$BASH" "$BIN/vpn" state clean --dry-run > "$O/state-clean.out"
fixture normal state-clean "$O/state-clean.out"
run "$BASH" "$BIN/vpn" state clean --all --dry-run > "$O/state-clean-all.out"
fixture normal state-clean-all "$O/state-clean-all.out"

fresh
# Every profile with an upload (no note), on 1 and 2 days
{
    printf '%s\tse-45.protonvpn.udp\t29.6\t9.1\t41\n' "$((NOW - 3600))"
    printf '%s\tse-46.protonvpn.udp\t31.0\t8.0\t40\n%s\tse-46.protonvpn.udp\t33.0\t10.0\t40\n' "$((NOW - 90000))" "$((NOW - 3600))"
} > "$S/throughput.tsv"
chmod 600 "$S/throughput.tsv"
run "$BASH" "$BIN/vpn-speedtest" --report > "$O/speedtest-report-upload.out"
fixture normal speedtest-report-upload "$O/speedtest-report-upload.out"

fresh
# Without upload for some, and one profile slow enough to be proposed
{
    for p in se-45 se-46 dk-7; do
        printf '%s\t%s.protonvpn.udp\t100.0\t\t\n%s\t%s.protonvpn.udp\t100.0\t20.0\t\n' "$((NOW - 90000))" "$p" "$NOW" "$p"
    done
    printf '%s\tch-se-01.protonvpn.udp\t5.0\t\t\n%s\tch-se-01.protonvpn.udp\t5.0\t\t\n' "$((NOW - 90000))" "$NOW"
} > "$S/throughput.tsv"
chmod 600 "$S/throughput.tsv"
run "$BASH" "$BIN/vpn-speedtest" --report > "$O/speedtest-report.out"
fixture normal speedtest-report "$O/speedtest-report.out"

fresh
profiles
run "$BASH" "$BIN/best-vpn-profile" test > "$O/best-vpn-profile-test.out"
fixture normal best-vpn-profile-test "$O/best-vpn-profile-test.out"

fresh
profiles
run "$BASH" "$BIN/vpn-connector" list detailed > "$O/connector-list-detailed.out"
fixture normal connector-list-detailed "$O/connector-list-detailed.out"
run "$BASH" "$BIN/vpn-connector" countries > "$O/connector-countries.out"
fixture normal connector-countries "$O/connector-countries.out"
run "$BASH" "$BIN/vpn" list > "$O/vpn-list.out"
fixture normal vpn-list "$O/vpn-list.out"

# pty <input> <command>: runs the command on a terminal (script(1)), typing
# the input (one line each, a pause before each); CRs removed
pty() {
    local input=$1 cmd=$2
    {
        while IFS= read -r line; do
            sleep 0.5
            printf '%s\n' "$line"
        done <<< "$input"
        sleep 0.5
    } | timeout 20 "${ENVV[@]}" script -qec "$cmd" /dev/null 2>&1 | tr -d '\r' | sed "s|$T|@T@|g; s|$WORK|@W@|g"
}
# The connector's profile picker, sourced (nothing connects: connect_to_profile
# says what it would connect to)
PICK='source "$BIN/vpn-connector"; connect_to_profile() { echo "CONNECT $1"; }; set +e; interactive_profile_selection ""; echo "rc=$?"'
HAVE_SCRIPT=0
command -v script > /dev/null && HAVE_SCRIPT=1

if ((HAVE_SCRIPT)); then
    fresh
    profiles
    pty q "$BASH -c '$PICK'" > "$O/connector-interactive.out"
    fixture normal connector-interactive "$O/connector-interactive.out"
else
    skip "normal/connector-interactive" "no script(1)"
fi

# vpn status: vpn-manager's show_status with its probes stubbed (connected),
# as test_status_output.sh does; nothing real is queried
fresh
run "$BASH" -c 'source <(sed -n "/^show_status() {\$/,/^}\$/p; /^show_watch_state() {\$/,/^}\$/p" "$BIN/vpn-manager")
    source "$BIN/vpn-colors"; set +e
    VPN_PID_FILE=$T/none.pid VPN_LOG_FILE=$T/none.log
    check_process_health() { return 2; }; is_vpn_running() { true; }
    get_vpn_pid() { echo 4242; }; get_vpn_interface() { echo tun0; }
    get_interface_ip() { echo 10.96.0.26; }; get_vpn_gateway() { echo 10.96.0.1; }
    get_cached_external_ip() { echo 203.0.113.7; }; show_dns_state() { echo "  DNS guard: on"; }
    count_tunnels() { echo 1; }; wireguard_session_up() { return 1; }
    get_config_value() { echo false; }; log_message() { :; }; notify_event() { :; }; ps() { echo " 01:02"; }
    show_status' > "$O/vpn-status.out"
fixture normal vpn-status "$O/vpn-status.out"

fresh
printf '[2026-12-25 10:00:00] [INFO] Connected\n[2026-12-25 10:00:01] [WARN] Slow\n[2026-12-25 10:00:02] [ERROR] Dropped\nplain line\n' > "$S/vpn_manager.log"
chmod 600 "$S/vpn_manager.log"
run "$BASH" "$BIN/vpn" logs > "$O/vpn-logs.out"
fixture normal vpn-logs "$O/vpn-logs.out"

echo ""
echo -e "${T_BLUE}Results: $TESTS_PASSED/$TESTS_RUN passed${T_NC}"
if [[ $TESTS_FAILED -gt 0 ]]; then
    for t in "${FAILED_TESTS[@]}"; do echo -e "  ${T_RED}✗${T_NC} $t"; done
    exit 1
fi
exit 0
