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
STUBS="$WORK/stubs" # first on PATH: pgrep, gsettings, ping, stat, ip, curl, sudo
CALLS="$WORK/calls" # every stub call, one line each
mkdir -p "$BIN" "$STUBS"
command cp -f "$SRC_DIR"/* "$BIN/"
# pgrep says orca runs when $WORK/orca exists, openvpn with STUB_VPN_UP until
# vpn-manager stops it ($T/stopped), and nothing else
cat > "$STUBS/pgrep" << EOF
#!/bin/sh
echo "pgrep \$*" >> "$CALLS"
[ -f "$WORK/orca" ] && case "\$*" in *orca*) exit 0 ;; esac
[ -n "\$STUB_VPN_UP" ] && [ ! -e "\$T/stopped" ] && case "\$*" in *openvpn*) exit 0 ;; esac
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
# ip: the real one, but never this machine's own WireGuard or OpenVPN tunnel
cat > "$STUBS/ip" << 'EOF'
#!/bin/bash
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
[[ " $* " =~ \ (wgproton0|tun[0-9]+)\  ]] && exit 1
ip "$@" | grep -vE ' (wgproton0|tun[0-9]+)([:@ ]|$)'
exit "${PIPESTATUS[0]}"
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
    rm -f "$WORK/orca" "$WORK/connect-ok"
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

# pty <input> <command>: runs the command on a terminal (script(1)) and types
# the input once a question is on the screen (its last line ends in ": " or
# "] "), however long that takes; CRs removed
pty() {
    local input=$1 cmd=$2 screen
    screen=$(mktemp "$T/screen.XXXXXX")
    # shellcheck disable=SC2094  # reading the screen while it is written is the point
    {
        for ((n = 0; n < 200; n++)); do
            [[ $(tail -c 2 "$screen") == [:\]]" " ]] && break
            sleep 0.05
        done
        printf '%s\n' "$input"
        sleep 0.3
    } | timeout 20 "${ENVV[@]}" script -qefc "$cmd" /dev/null > "$screen" 2>&1
    tr -d '\r' < "$screen" | sed "s|$T|@T@|g; s|$WORK|@W@|g"
}
# The connector's profile picker, sourced (nothing connects: connect_to_profile
# says what it would connect to)
PICK='source "$BIN/vpn-connector"; connect_to_profile() { echo "CONNECT $1"; }; set +e; interactive_profile_selection ""; echo "rc=$?"'
HAVE_SCRIPT=0
command -v script > /dev/null && HAVE_SCRIPT=1

# fresh_in <mode>: a fresh case, in accessible mode if asked
fresh_in() {
    fresh
    [[ $1 == accessible ]] && ENVV+=(VPN_ACCESSIBLE_MODE=1)
    return 0
}

# captures <normal | accessible>: every table's output against its fixture
captures() {
    local mode=$1 p
    fresh_in "$mode"
    state_tree
    run "$BASH" "$BIN/vpn" state > "$O/$mode-state.out"
    fixture "$mode" state "$O/$mode-state.out"
    run "$BASH" "$BIN/vpn" state clean --dry-run > "$O/$mode-state-clean.out"
    fixture "$mode" state-clean "$O/$mode-state-clean.out"
    run "$BASH" "$BIN/vpn" state clean --all --dry-run > "$O/$mode-state-clean-all.out"
    fixture "$mode" state-clean-all "$O/$mode-state-clean-all.out"

    fresh_in "$mode"
    # Every profile with an upload (no note), on 1 and 2 days
    {
        printf '%s\tse-45.protonvpn.udp\t29.6\t9.1\t41\n' "$((NOW - 3600))"
        printf '%s\tse-46.protonvpn.udp\t31.0\t8.0\t40\n%s\tse-46.protonvpn.udp\t33.0\t10.0\t40\n' "$((NOW - 90000))" "$((NOW - 3600))"
    } > "$S/throughput.tsv"
    chmod 600 "$S/throughput.tsv"
    run "$BASH" "$BIN/vpn-speedtest" --report > "$O/$mode-speedtest-report-upload.out"
    fixture "$mode" speedtest-report-upload "$O/$mode-speedtest-report-upload.out"

    fresh_in "$mode"
    # Without upload for some, and one profile slow enough to be proposed
    {
        for p in se-45 se-46 dk-7; do
            printf '%s\t%s.protonvpn.udp\t100.0\t\t\n%s\t%s.protonvpn.udp\t100.0\t20.0\t\n' "$((NOW - 90000))" "$p" "$NOW" "$p"
        done
        printf '%s\tch-se-01.protonvpn.udp\t5.0\t\t\n%s\tch-se-01.protonvpn.udp\t5.0\t\t\n' "$((NOW - 90000))" "$NOW"
    } > "$S/throughput.tsv"
    chmod 600 "$S/throughput.tsv"
    run "$BASH" "$BIN/vpn-speedtest" --report > "$O/$mode-speedtest-report.out"
    fixture "$mode" speedtest-report "$O/$mode-speedtest-report.out"

    fresh_in "$mode"
    profiles
    run "$BASH" "$BIN/best-vpn-profile" test > "$O/$mode-best-vpn-profile-test.out"
    fixture "$mode" best-vpn-profile-test "$O/$mode-best-vpn-profile-test.out"

    fresh_in "$mode"
    profiles
    run "$BASH" "$BIN/vpn-connector" list detailed > "$O/$mode-connector-list-detailed.out"
    fixture "$mode" connector-list-detailed "$O/$mode-connector-list-detailed.out"
    run "$BASH" "$BIN/vpn-connector" countries > "$O/$mode-connector-countries.out"
    fixture "$mode" connector-countries "$O/$mode-connector-countries.out"
    run "$BASH" "$BIN/vpn" list > "$O/$mode-vpn-list.out"
    fixture "$mode" vpn-list "$O/$mode-vpn-list.out"

    if ((HAVE_SCRIPT)); then
        fresh_in "$mode"
        profiles
        pty q "$BASH -c '$PICK'" > "$O/$mode-connector-interactive.out"
        fixture "$mode" connector-interactive "$O/$mode-connector-interactive.out"
    else
        skip "$mode/connector-interactive" "no script(1)"
    fi
}
captures normal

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

# --- 2. --no-accessible (D1, criterion 1) --------------------------------------
# A second copy of src/ whose connector and manager only say what they were
# given; the connector fails (unless $WORK/connect-ok exists), so a speedtest
# that starts goes nowhere
BIN2="$WORK/bin2"
mkdir -p "$BIN2"
command cp -f "$SRC_DIR"/* "$BIN2/"
for s in vpn-connector vpn-manager; do
    cat > "$BIN2/$s" << EOF
#!/bin/bash
echo "$s \$* RESOLVED=\${VPN_ACCESSIBLE_RESOLVED:-}" >> "$CALLS"
echo "$s ARGS:\$* RESOLVED=\${VPN_ACCESSIBLE_RESOLVED:-} MODE=\${VPN_ACCESSIBLE_MODE:-} SR=\${SCREEN_READER:-} SRM=\${SCREEN_READER_MODE:-} NO_COLOR=\${NO_COLOR:-}."
# STUB_SLOW: seconds the connector takes; STUB_OK: it succeeds;
# STUB_STOP_SLOW: seconds a disconnect takes
[[ $s == vpn-manager && \$1 == stop && -n \${STUB_STOP_SLOW:-} ]] && sleep "\$STUB_STOP_SLOW"
[[ $s == vpn-manager && \$1 == stop && -n \${STUB_VPN_UP:-} ]] && : > "\$T/stopped"
[[ $s == vpn-connector && -n \${STUB_SLOW:-} ]] && sleep "\$STUB_SLOW"
[[ $s == vpn-manager || -n \${STUB_OK:-} || -e "$WORK/connect-ok" ]]
EOF
    chmod +x "$BIN2/$s"
done
OFF="vpn-manager ARGS:status RESOLVED=0 MODE= SR= SRM= NO_COLOR=."

# has <text> <fixed string>, lacks <text> <fixed string>
has() { [[ $1 == *"$2"* ]]; }
lacks() { [[ $1 != *"$2"* ]]; }
# detections: how often the screen reader detection ran pgrep
detections() { grep -c 'pgrep .*orca' "$CALLS"; }
# started: the speedtest called the (failing) connector; untouched: it
# called neither the connector nor the manager
started() { grep -q '^vpn-connector custom ' "$CALLS"; }
untouched() { ! grep -q '^vpn-' "$CALLS"; }

echo -e "${T_BLUE}--no-accessible${T_NC}"
fresh
strip() { # args... -> the kept arguments and FLAG=
    "${ENVV[@]}" "$BASH" -c 'eval "$(sed -n "/^vpn_strip_accessible_flag() {/,/^}/p" "$BIN/vpn")"
        _VPN_ACCESSIBLE_FLAG_HERE=""
        vpn_strip_accessible_flag "$@"
        printf "[%s]" "${VPN_ARGS[@]}"; echo " FLAG=$_VPN_ACCESSIBLE_FLAG_HERE"' _ "$@"
}
# strips <name> <wanted> <args...>
strips() {
    local name=$1 want=$2 got
    shift 2
    got=$(strip "$@")
    check "$name" "$got" test "$got" == "$want"
}
strips "--no-accessible is removed first, middle and last; the flag is 0" "[connect][se] FLAG=0" \
    --no-accessible connect --no-accessible se --no-accessible
strips "both flags: the last one wins (off)" "[status] FLAG=0" --accessible status --no-accessible
strips "both flags: the last one wins (on)" "[status] FLAG=1" --no-accessible status --accessible
strips "after --, --no-accessible is an argument" "[connect][--][--no-accessible] FLAG=" connect -- --no-accessible
strips "--no-accessible=1 is an argument" "[connect][--no-accessible=1] FLAG=" connect --no-accessible=1

fresh
touch "$WORK/orca"
out=$(run "$BASH" "$BIN2/vpn" --no-accessible status)
check "a running screen reader: --no-accessible turns it off, with no notice" "$out" test "$out" == "$OFF"
check "--no-accessible runs no detection" "$(cat "$CALLS")" test "$(detections)" -eq 0
fresh
touch "$WORK/orca"
out=$(run "$BASH" "$BIN2/vpn" status)
check "without the flag, detection runs once and turns it on" "$out" \
    bash -c '[[ $0 == *"RESOLVED=1"* && $1 -eq 1 ]]' "$out" "$(detections)"
check "the notice names --no-accessible" "$out" has "$out" \
    "[INFO] Accessible output is on (screen reader detected); --no-accessible or VPN_ACCESSIBLE_MODE=0 turns it off"

fresh
out=$(run env VPN_ACCESSIBLE_MODE=1 SCREEN_READER=1 SCREEN_READER_MODE=1 "$BASH" "$BIN2/vpn" status --no-accessible)
check "--no-accessible wins over the three variables, and its children don't get them" "$out" test "$out" == "$OFF"
out=$(run env VPN_ACCESSIBLE_MODE=1 "$BASH" "$BIN2/vpn" --accessible status --no-accessible)
check "vpn --accessible status --no-accessible: off" "$out" test "$out" == "$OFF"
out=$(run env VPN_ACCESSIBLE_MODE=0 "$BASH" "$BIN2/vpn" --no-accessible status --accessible)
check "vpn --no-accessible status --accessible: on" "$out" has "$out" "ARGS:status RESOLVED=1 MODE=1"
out=$(run env NO_COLOR=1 "$BASH" "$BIN2/vpn" --no-accessible status)
check "the user's NO_COLOR stays with --no-accessible" "$out" has "$out" "ARGS:status RESOLVED=0 MODE= SR= SRM= NO_COLOR=1."

fresh
state_tree
touch "$WORK/orca"
run "$BASH" "$BIN/vpn" state --no-accessible > "$O/state-flag.out"
check "with a screen reader, vpn state --no-accessible is the normal output" \
    "$(diff "$FIXTURES/normal/state.out" "$O/state-flag.out" 2>&1)" cmp -s "$FIXTURES/normal/state.out" "$O/state-flag.out"

if unshare -r true 2> /dev/null; then
    fresh
    out=$(run env VPN_ACCESSIBLE_MODE=1 unshare -r "$BASH" "$BIN2/vpn" --no-accessible status)
    check "as root with VPN_ACCESSIBLE_MODE=1 inherited, --no-accessible: off" "$out" has "$out" "$OFF"
    # Three levels: the 0 reaches a grandchild that decides again
    printf 'source "$BIN/vpn-colors"; echo "R=$VPN_ACCESSIBLE_RESOLVED MODE=${VPN_ACCESSIBLE_MODE:-} M=$MARK_OK"\n' > "$T/child.sh"
    printf 'source "$BIN/vpn-colors"; "$BASH" "$T/child.sh"\n' > "$T/mid.sh"
    printf '_VPN_ACCESSIBLE_FLAG_HERE=0; source "$BIN/vpn-colors"; "$BASH" "$T/mid.sh"\n' > "$T/top.sh"
    out=$(run env VPN_ACCESSIBLE_MODE=1 unshare -r "$BASH" "$T/top.sh")
    check "as root, a grandchild of --no-accessible stays off" "$out" test "$out" == "R=0 MODE= M=✓"
    # vpn execs the speedtest, which keeps vpn's PID: the decision must still
    # reach it and its children
    for case in "--accessible:1" "--no-accessible:0"; do
        fresh
        printf 'client\nremote 192.0.2.10 1194\n' > "$L/se-45.protonvpn.udp.ovpn"
        out=$(run env VPN_ACCESSIBLE_MODE=1 unshare -r "$BASH" "$BIN2/vpn" "${case%:*}" speedtest --yes se-45.protonvpn.udp)
        check "as root, vpn ${case%:*} speedtest hands its connector ${case#*:}" "$out $(cat "$CALLS")" \
            grep -q "^vpn-connector custom .* RESOLVED=${case#*:}\$" "$CALLS"
    done
else
    skip "--no-accessible as root" "no user namespace"
fi

fresh
out=$(run "$BASH" "$BIN/vpn" help)
check "vpn help has the --no-accessible line" "$(grep -A4 'Global options' <<< "$out")" \
    grep -qxF -- "  --no-accessible     - Normal output for this run, even with a screen reader" <<< "$out"

# --- 3. Prompts without a terminal (D2, criterion 5) ---------------------------
echo -e "${T_BLUE}Prompts without a terminal${T_NC}"
# noterm <command...>: stdin /dev/null, 5 seconds at most; sets RC, OUT, ERR
noterm() {
    RC=0
    timeout 5 "${ENVV[@]}" "$@" < /dev/null > "$T/stdout" 2> "$T/stderr" || RC=$?
    OUT=$(cat "$T/stdout") ERR=$(cat "$T/stderr")
}
# One profile is enough for the speedtest
one_profile() { printf 'client\nremote 192.0.2.10 1194\n' > "$L/se-45.protonvpn.udp.ovpn"; }

fresh
state_tree
noterm "$BASH" "$BIN/vpn" state clean --all
check "vpn state clean --all: status 1, says why on stderr, removes nothing" "rc=$RC err=$ERR" \
    bash -c '[[ $0 == 1 && $1 == "Nothing removed: no terminal to ask on (use --yes)" && -f $2 ]]' "$RC" "$ERR" "$S/vpn_manager.log"
fresh
one_profile
noterm "$BASH" "$BIN2/vpn-speedtest" --all
check "vpn speedtest --all: status 1, says why on stderr" "rc=$RC err=$ERR" \
    bash -c '[[ $0 == 1 && $1 == "Not started: no terminal to ask on (use --yes)" ]]' "$RC" "$ERR"
check "vpn speedtest --all: nothing about it on stdout" "$OUT" lacks "$OUT" "Not started"
check "vpn speedtest --all: nothing connects" "$(cat "$CALLS")" untouched
fresh
profiles
noterm "$BASH" -c "$PICK"
check "the profile picker: status 1, says how to connect instead on stderr" "$OUT / $ERR" \
    bash -c '[[ $0 == "rc=1" && $1 == "No terminal to ask on: connect with vpn connect <country> or vpn custom <profile>" ]]' "$OUT" "$ERR"

# vpn_ask_yes_no itself
ASK='source "$BIN/vpn-colors"; set +e; vpn_ask_yes_no "Remove 100%s of it"; echo "rc=$?"'
noterm "$BASH" -c "$ASK"
check "vpn_ask_yes_no returns 2 and prints nothing" "$OUT / $ERR" test "$OUT/$ERR" == "rc=2/"

# --- 4. Prompts on a terminal (D2, criterion 5) --------------------------------
echo -e "${T_BLUE}Prompts on a terminal${T_NC}"
EOT=$'\x04' # Ctrl-D
SPEED="$BASH $BIN2/vpn-speedtest --all"
ACC=(VPN_ACCESSIBLE_MODE=1)
SAY="Type yes or no, then Enter. Default is no: "

if ((HAVE_SCRIPT)); then
    printf '%s\n' "$ASK" > "$WORK/ask.sh"
    fresh
    bad=""
    cases=("y:0" "yes:0" "YES:0" " y :0" "n:1" ":1" "yess:1" "$EOT:1")
    # At the same time: each waits on its own terminal and shares nothing
    for i in "${!cases[@]}"; do
        pty "${cases[i]%:*}" "$BASH $WORK/ask.sh" > "$T/ask.$i" &
    done
    wait
    for i in "${!cases[@]}"; do
        [[ $(tail -n 1 "$T/ask.$i") == "rc=${cases[i]##*:}" ]] ||
            bad+=" [$(cat -v <<< "${cases[i]}"): $(cat "$T/ask.$i")]"
    done
    check "vpn_ask_yes_no: y, yes, YES and ' y ' are yes; n, Enter, yess and Ctrl-D are no" "$bad" test -z "$bad"
    # The terminal passes the CR on instead of making it a newline
    out=$(pty $'yes\r' "stty -icrnl; $BASH $WORK/ask.sh")
    check "vpn_ask_yes_no: a CR after yes is trimmed" "$out" test "$(tail -n 1 <<< "$out")" == "rc=0"
    out=$(pty n "$BASH $WORK/ask.sh")
    check "the normal question keeps [y/N], and % is plain text" "$out" has "$out" "Remove 100%s of it? [y/N] "
    ENVV+=("${ACC[@]}")
    out=$(pty yes "$BASH $WORK/ask.sh")
    check "accessible: the question is in words, yes is yes" "$out" \
        bash -c '[[ $0 == *"Remove 100%s of it? $1"* && $0 == *"rc=0"* ]]' "$out" "$SAY"
    check "accessible: the question has no [, ] or /" "$out" \
        bash -c 'l=$(grep "of it?" <<< "$0") && [[ $l != *[][/]* ]]' "$out"

    # The speedtest
    for answer in yes YES " y "; do
        fresh
        one_profile
        out=$(pty "$answer" "$SPEED")
        check "vpn speedtest --all, '$answer': starts" "$out" started
    done
    for answer in n ""; do
        fresh
        one_profile
        out=$(pty "$answer" "$SPEED; echo rc=\$?")
        check "vpn speedtest --all, '$answer': Not started, status 1" "$out" \
            bash -c '[[ $0 == *"Continue? [y/N] "*"Not started."*"rc=1" ]]' "$out"
        check "vpn speedtest --all, '$answer': nothing connects" "$(cat "$CALLS")" untouched
    done
    fresh
    one_profile
    out=$(pty y "$SPEED | cat")
    check "vpn speedtest --all with stdout piped still asks" "$out" started
    fresh
    one_profile
    ENVV+=("${ACC[@]}")
    out=$(pty n "$SPEED")
    check "accessible: vpn speedtest --all asks in words" "$out" has "$out" "Continue? $SAY"

    # vpn state clean --all
    fresh
    state_tree
    out=$(pty n "$BASH $BIN/vpn state clean --all; echo rc=\$?")
    check "vpn state clean --all, n: the normal question, nothing removed, status 0" "$out" \
        bash -c '[[ $0 == *"Remove these 5 items? [y/N] "*"Nothing removed"*"rc=0"* && -f $1 ]]' "$out" "$S/openvpn.log"
    ENVV+=("${ACC[@]}")
    out=$(pty yes "$BASH $BIN/vpn state clean --all")
    check "accessible: vpn state clean --all asks in words" "$out" has "$out" "Remove these 5 items? $SAY"
    check "accessible: vpn state clean --all, yes: removes them" "$out" test ! -e "$S/openvpn.log"

    # The profile picker
    fresh
    profiles
    out=$(pty "$EOT" "$BASH -c '$PICK'")
    check "the picker, Ctrl-D: Selection cancelled" "$out" bash -c '[[ $0 == *"Selection cancelled"*"rc=1"* ]]' "$out"
    ENVV+=("${ACC[@]}")
    out=$(pty 3 "$BASH -c '$PICK'")
    check "accessible: the picker asks in words" "$out" has "$out" "Type a profile number from 1 to 4, or q to quit, then Enter: "
    check "accessible: the picker, 3: connects to the third profile" "$out" has "$out" "CONNECT @T@/home/.config/vpn/locations/se-45.protonvpn.udp.ovpn"

    # The number is decimal, without leading zeros, and short enough to
    # compare (#412): bash reads 010 as 8 and wraps 2^64 + 1 to 1
    fresh
    for i in 01 02 03 04 05 06 07 08 09 10 11 12; do
        printf 'client\nremote 192.0.2.10 1194\n' > "$L/se-$i.ovpn"
    done
    out=$(pty 10 "$BASH -c '$PICK'")
    check "the picker, 10 of 12: connects to the tenth profile" "$out" has "$out" "CONNECT @T@/home/.config/vpn/locations/se-10.ovpn"
    # Where en_US.UTF-8 is installed, [0-9] would also match a digit like ²
    locale -a 2> /dev/null | grep -qix 'en_US\.utf-\?8' && ENVV+=(LC_ALL=en_US.UTF-8)
    answers=(010 01 08 09 0 13 100000 18446744073709551617 ² 1²)
    for i in "${!answers[@]}"; do
        pty "${answers[i]}" "$BASH -c '$PICK'" > "$T/pick.$i" &
    done
    wait
    for i in "${!answers[@]}"; do
        out=$(cat "$T/pick.$i")
        check "the picker, ${answers[i]} of 12: invalid, connects to nothing, no bash error" "$(tail -n 4 <<< "$out")" \
            bash -c '[[ $0 == *"Invalid selection: $1"*"rc=1" && $0 != *CONNECT* && $0 != *": line "* ]]' "$out" "${answers[i]}"
    done
    out=$(pty Q "$BASH -c '$PICK'")
    check "the picker, Q: cancelled, as q" "$out" bash -c '[[ $0 == *"Selection cancelled"*"rc=1"* && $0 != *Invalid* ]]' "$out"
else
    skip "prompts on a terminal" "no script(1)"
fi

# --- 5. Labelled lines and units (D3, D4, criteria 2 and 3) -------------------
echo -e "${T_BLUE}Labelled lines and units${T_NC}"
captures accessible

# gaps <file>: lines with two spaces after the first non-space character
gaps() { grep -nE '[^ ].*  ' "$1"; }
# short_units <file>: short units, a symbol for a missing value, brackets;
# words with a slash are paths, and left out (N/A and Mbit/s are looked for first)
short_units() {
    grep -nE 'N/A|Mbit/s' "$1"
    sed -E 's#[^ ]*/[^ ]*##g' "$1" |
        grep -nE '[0-9] ?(B|K|M|G|s|m|h|d|ms|MB)\b|Mbit|\[|\]|(^|[ ,:])-([ ,]|$)'
}
has_esc() { LC_ALL=C grep -q $'\x1b' "$1"; }
bad=""
for line in "state/x: 2.2K" "changed 6d ago" "round trip 23 ms" "10 MB per profile" "upload -" \
    "server N/A" "x [quarantined]" "down 5.0 Mbit/s" "Down Mbit"; do
    printf '%s\n' "$line" > "$O/known-bad"
    [[ -n $(short_units "$O/known-bad") ]] || bad+=" [$line]"
done
check "the unit check finds every known-bad line" "$bad" test -z "$bad"
printf 'name   value\n' > "$O/known-bad"
check "the gap check finds a padded column" "" test -n "$(gaps "$O/known-bad")"
for f in "$O"/accessible-*.out; do
    check "${f##*/}: no colour" "$(cat "$f")" test "$(has_esc "$f" && echo esc)" == ""
    check "${f##*/}: no padded columns" "$(gaps "$f")" test -z "$(gaps "$f")"
    check "${f##*/}: every unit and missing value in words" "$(short_units "$f")" test -z "$(short_units "$f")"
done

fresh
out=$(run "$BASH" -c 'source "$BIN/vpn-colors"
    for n in 0 1 2; do vpn_plural "$n" day; echo "$REPLY"; vpn_plural "$n" entry entries; echo "$REPLY"; done')
check "vpn_plural at 0, 1 and 2, with and without its own plural" "$out" \
    test "$out" == $'0 days\n0 entries\n1 day\n1 entry\n2 days\n2 entries'
out=$(run "$BASH" -c 'source "$BIN/vpn-colors"; source "$BIN/vpn-state"; set +e
    for b in 0 1 20 1023 1024 2300 1048576 1073741824; do _state_size_words "$b"; echo "$REPLY"; done
    _STATE_NOW=1000000000
    for a in -5 1 30 119 120 7199 7200 172799 172800 38534400; do
        _state_age_words "$((_STATE_NOW - a))"
        echo "$REPLY"
    done')
check "sizes and ages in words change unit where the short ones do" "$out" test "$out" == "0 bytes
1 byte
20 bytes
1023 bytes
1.0 kilobytes
2.2 kilobytes
1.0 megabytes
1.0 gigabytes
0 seconds
1 second
30 seconds
119 seconds
2 minutes
119 minutes
2 hours
47 hours
2 days
446 days"

# vpn_accessible_mode is exported to child shells, vpn_plural isn't: a child
# that sources vpn-state alone prints the normal output, never half of each
fresh_in accessible
out=$(run "$BASH" -c 'source "$BIN/vpn-colors"; "$BASH" -c "source \"\$BIN/vpn-state\"; _state_size 1; echo \"\$REPLY\""')
check "vpn-state without vpn-colors in a child of accessible mode: normal output" "$out" test "$out" == "1B"

# vpn state: the cases the fixture has no room for
fresh_in accessible
mv "$K" "$T/aside"
out=$(run "$BASH" "$BIN/vpn" state)
check "accessible: no settings" "$out" has "$out" "  None yet: run vpn setup"
fresh_in accessible
printf 'client\n' > "$L/se-1.ovpn"
chmod 755 "$S"
mkdir -p "$H/.cache/vpn/migration-backup"
chmod 700 "$H/.cache/vpn"
echo x > "$H/.cache/vpn/migration-backup/a"
out=$(run "$BASH" "$BIN/vpn" state)
check "accessible: a directory with one profile has 1 entry" "$out" grep -q 'config/locations: .*, 1 entry$' <<< "$out"
check "accessible: a problem with a directory names it and the fix" "$out" \
    grep -qE '^    Problem with the state directory: .+\. Fix: .+' <<< "$out"
check "accessible: the files in an old directory, without brackets" "$out" \
    grep -qE '^  cache/migration-backup: .*, 1 file$' <<< "$out"
fresh_in accessible
state_tree
out=$(run "$BASH" "$BIN/vpn" state clean)
check "accessible: what was removed" "$out" has "$out" "Removed 1 item, 98 bytes"

fresh_in accessible
one_profile
out=$(run "$BASH" "$BIN/vpn-connector" list detailed)
check "accessible: a list of one profile has a total of 1 profile" "$out" test "$(tail -n 1 <<< "$out")" == "Total: 1 profile"

# best-vpn-profile: its probe workers never run the detection
fresh
profiles
touch "$WORK/orca"
run "$BASH" "$BIN/best-vpn-profile" test > /dev/null
check "best-vpn-profile test: one detection, none from the probe workers" "$(cat "$CALLS")" test "$(detections)" -eq 1
: > "$CALLS"
printf '%s\n' "$L"/se-4*.ovpn | run "$BASH" "$BIN/best-vpn-profile" rank > "$O/rank"
check "best-vpn-profile rank: no detection, and still tab separated" "$(cat "$O/rank" "$CALLS")" \
    test "$(detections) $(cut -f2 "$O/rank" | grep -c '\.ovpn$')" == "0 2"

# vpn speedtest's live lines, through a pretended tunnel
fresh_in accessible
one_profile
touch "$WORK/connect-ok"
mkdir "$T/fakes"
cat > "$T/fakes/getent" << 'EOF'
#!/bin/sh
echo "192.0.2.50 STREAM x"
EOF
cat > "$T/fakes/ip" << 'EOF'
#!/bin/sh
case "$*" in
    *route*) echo "192.0.2.50 dev tun0 src 10.0.0.2" ;;
    *wgproton0*) exit 1 ;;
    *) echo "9: tun0: <UP> mtu 1500" ;;
esac
EOF
cat > "$T/fakes/curl" << 'EOF'
#!/bin/sh
case "$*" in
    *data-binary*) cat > /dev/null; echo "10000000 1137500 200 0.042" ;;
    *) echo "25000000 3700000 200 0.042" ;;
esac
EOF
chmod +x "$T/fakes"/*
out=$(run env PATH="$T/fakes:$STUBS:/usr/bin:/bin" "$BASH" "$BIN2/vpn-speedtest" --yes --upload se-45.protonvpn.udp)
check "accessible: the speedtest's heading and result in words" "$out" has "$out" "Testing se-45.protonvpn.udp
   download 29.6 megabits per second, upload 9.1 megabits per second"

if ((HAVE_SCRIPT)); then
    fresh_in accessible
    printf 'client\nremote 192.0.2.10 1194\n' > "$L/se-core-1.ovpn"
    printf 'se-core-1\n' > "$S/quarantine"
    chmod 600 "$S/quarantine"
    out=$(pty q "$BASH -c '$PICK'")
    check "accessible: the picker's tags after commas" "$out" has "$out" "  1. se-core-1, Secure Core, quarantined"
    fresh_in accessible
    one_profile
    out=$(pty n "$BASH $BIN2/vpn-speedtest --all")
    check "accessible: 1 profile and 1 minute, not 1 profiles" "$out" has "$out" "This tests 1 profile: about 1 minute, and the network"
    fresh_in accessible
    printf '# VPN Profile Cache\n' > "$S/vpn_profiles.cache"
    chmod 600 "$S/vpn_profiles.cache"
    out=$(pty n "$BASH $BIN/vpn state clean --all")
    check "accessible: a single item is asked about as one" "$out" has "$out" "Remove this item? Type yes or no"
fi

# The speedtest runs without -e; sourcing vpn-colors must not turn it on. It
# connects, then the address lookup fails in a bare assignment: -e would end
# the run there
fresh
profiles
touch "$WORK/connect-ok"
mkdir "$T/fakes"
printf '#!/bin/sh\nexit 1\n' > "$T/fakes/getent"
printf '#!/bin/sh\nexit 0\n' > "$T/fakes/ip"
chmod +x "$T/fakes"/*
noterm env PATH="$T/fakes:$STUBS:/usr/bin:/bin" "$BASH" "$BIN2/vpn-speedtest" --yes se-45.protonvpn.udp dk-7.protonvpn.udp
check "the speedtest skips a profile whose lookup fails and goes on to the next" "rc=$RC $OUT $ERR" \
    bash -c '[[ $(grep -c "no tunnel or no address" <<< "$0") -eq 2 && $1 -eq 2 ]]' "$OUT" "$(grep -c '^vpn-connector custom ' "$CALLS")"

# --- 6. Progress during long waits (D5, criterion 6) ----------------------------
echo -e "${T_BLUE}Progress during long waits${T_NC}"
P="$WORK/progress"
mkdir -p "$P"
# job <name> <mode> <script> [NAME=value...]: runs the snippet beside the other
# jobs, in its own case; stdout in $P/<name>, stderr in $P/<name>.err
job() {
    local name=$1 mode=$2 script=$3
    shift 3
    fresh_in "$mode"
    ENVV+=("$@")
    timeout 20 "${ENVV[@]}" "$BASH" -c "$script" > "$P/$name" 2> "$P/$name.err" &
}
# said <job>: its output
said() { cat "$P/$1"; }
# is <job> <wanted output>
is() { [[ $(said "$1") == "$2" ]]; }

job interval normal 'source "$BIN/vpn-colors"
    for v in "" 2 60 61 08 0 -1 abc 100; do _VPN_PROGRESS_INTERVAL=$v; vpn_progress_interval; printf "%s " "$REPLY"; done'
job line normal 'source "$BIN/vpn-colors"; vpn_progress_line "Still a" 12; vpn_progress_line "Still b" 12 60
    vpn_progress_line "Still c" 12 35 "attempt 1 of 3"; vpn_progress_line "Still d" 36 35'

# The connect loop. SECONDS is made an ordinary variable that each sleep
# moves on by 1, so the lines are exact. STAGES: "<poll>:<status> ..."
LOOP='source "$BIN/vpn-connector" > /dev/null 2>&1; set +e
    unset SECONDS; SECONDS=0
    sleep() { SECONDS=$((SECONDS + 1)); }
    connector_config_value() { echo "${LIMIT:-30}"; }
    check_authentication_failure() { :; }
    check_connection_progress() {
        local s
        for s in $STAGES; do [[ $poll == "${s%:*}" ]] && { echo "${s#*:}"; return; }; done
        echo in_progress
    }
    monitor_connection_establishment_with_backoff se-45 $ATTEMPTS; echo "rc=$?"'
job loop accessible "$LOOP" _VPN_PROGRESS_INTERVAL=2 STAGES="7:connected" ATTEMPTS="1 3"
job loop-stage accessible "$LOOP" _VPN_PROGRESS_INTERVAL=2 STAGES="3:configuring 9:connected" ATTEMPTS="2 3"
job loop-short accessible "$LOOP" _VPN_PROGRESS_INTERVAL=60 LIMIT=5 STAGES="" ATTEMPTS="1 1"
job loop-plain accessible "$LOOP" _VPN_PROGRESS_INTERVAL=2 STAGES="3:connected" ATTEMPTS=""
job loop-normal normal "$LOOP" _VPN_PROGRESS_INTERVAL=2 STAGES="7:connected" ATTEMPTS="1 3"

# The ticker, each wait released by a line written to a FIFO
TICK='source "$BIN/vpn-colors"; set +e
    mkfifo "$T/ticks"; exec 9<> "$T/ticks"
    _vpn_progress_wait() { read -r <&9; }
    alive() { kill -0 "$1" 2> /dev/null; }
    lines() { grep -c PROGRESS "$T/out"; }
    # until <count>: at most 5 seconds for the ticker to print that many
    until_lines() { local i; for ((i = 0; i < 100; i++)); do (($(lines) >= $1)) && return; sleep 0.05; done; }
    : > "$T/out"
'
job ticks accessible "$TICK"'
    vpn_progress_start "Still a" 60 > "$T/out"
    sleep 0.2; echo "before a tick: $(lines)"
    printf "\n\n\n" >&9; until_lines 3
    vpn_progress_stop; echo "stop: $? pid: [$_VPN_PROGRESS_PID]"
    printf "\n" >&9; sleep 0.2; echo "after stop: $(lines)"
    sed "s/: [0-9]* of/: N of/" "$T/out" | sort -u
    vpn_progress_stop; echo "stop again: $?"'
job function accessible "$TICK"'
    f() { vpn_progress_start "Still a" > "$T/out"; }
    f; pid=$_VPN_PROGRESS_PID; alive "$pid" && echo started
    source "$BIN/vpn-colors"; set +e
    vpn_progress_stop; alive "$pid" || echo stopped
    read -r c < /proc/$$/task/$$/children; echo "children: [$c]"'
job second accessible "$TICK"'
    vpn_progress_start "Still a" > "$T/out"; one=$_VPN_PROGRESS_PID; alive "$one" && echo one
    vpn_progress_start "Still b" > "$T/out"; alive "$one" || echo "one at a time"
    vpn_progress_stop'
job normal-mode normal 'source "$BIN/vpn-colors"; set +e
    vpn_progress_start "Still a"; echo "rc=$? pid=[$_VPN_PROGRESS_PID]"
    read -r c < /proc/$$/task/$$/children; echo "children=[$c]"; vpn_progress_stop; echo "stop=$?"'
job ignored-term accessible 'source "$BIN/vpn-colors"; set +e
    trap "" INT TERM HUP
    vpn_progress_start "Still a"; pid=$_VPN_PROGRESS_PID; sleep 0.2
    kill -TERM "$pid"; kill -0 "$pid" && echo "TERM is ignored"
    t0=${EPOCHREALTIME/./}; vpn_progress_stop; t1=${EPOCHREALTIME/./}
    ((t1 - t0 < 500000)) && echo fast
    kill -0 "$pid" 2> /dev/null || echo stopped'
job locks accessible 'source "$BIN/vpn-colors"; set +e
    exec 7> "$T/l7" 200> "$T/l200" 201> "$T/l201"; flock -n 7; flock -n 200; flock -n 201
    vpn_progress_start "Still a"; sleep 0.2
    exec 7>&- 200>&- 201>&-
    kill -0 "$_VPN_PROGRESS_PID" && for l in l7 l200 l201; do flock -n "$T/$l" true && echo "$l free"; done
    vpn_progress_stop'
job owner accessible '{ "$BASH" -c "source \"\$BIN/vpn-colors\"; vpn_progress_start \"Still a\" > /dev/null; echo \$_VPN_PROGRESS_PID > \"\$T/pid\"; kill -KILL \$\$"; } 2> /dev/null
    pid=$(cat "$T/pid"); kill -0 "$pid" 2> /dev/null && echo "outlived its owner"
    for ((i = 0; i < 60; i++)); do kill -0 "$pid" 2> /dev/null || { echo "then ended"; break; }; sleep 0.05; done' _VPN_PROGRESS_INTERVAL=1
job inherited accessible 'sleep 15 & victim=$!
    _VPN_PROGRESS_PID=$victim "$BASH" -c "source \"\$BIN/vpn-colors\"; vpn_progress_stop; echo \"[\$_VPN_PROGRESS_PID]\""
    # 143: ended by the TERM here, not by a KILL before it
    { kill "$victim"; wait "$victim"; } 2> /dev/null; echo "ended by $?"'
job exported accessible 'export _VPN_PROGRESS_PID=""
    "$BASH" -c "source \"\$BIN/vpn-colors\"; declare -p _VPN_PROGRESS_PID"'
# The real wait: it survives the timeouts, and the pipe outlives its writer
job real accessible 'source "$BIN/vpn-colors"; set -e
    vpn_progress_start "Still a"; sleep 2.5; vpn_progress_stop; echo done; sleep 1' _VPN_PROGRESS_INTERVAL=1
job budget accessible 'source "$BIN/vpn-colors"; set +e
    vpn_progress_start "Still a"; sleep 1
    t0=${EPOCHREALTIME/./}; vpn_progress_stop; t1=${EPOCHREALTIME/./}; ((t1 - t0 < 500000)) && echo fast' _VPN_PROGRESS_INTERVAL=5

# The three latency checks: a line while the check runs, none once it is done
LATENCY='source "$BIN/vpn-connector" > /dev/null 2>&1; set +e
    find_profiles_by_country() { printf "/x/ch-se-1.ovpn\n/x/ch-se-2.ovpn\n"; }
    detect_secure_core_profiles() { find_profiles_by_country; }
    connector_config_value() { echo "$2"; }
    select_fastest_profile() { cat > /dev/null; sleep 1.5; [[ -z ${NONE:-} ]] && echo /x/ch-se-1.ovpn; }
    after() { echo "ticker: [$_VPN_PROGRESS_PID]"; }
    connect_with_failover() { cat > /dev/null; after; }; connect_random() { after; }; connect_to_profile() { after; }
    $CALL; after'
for call in "connect_by_country" "best_server_connect full" "secure_core_connect"; do
    job "latency-${call%% *}" accessible "$LATENCY" _VPN_PROGRESS_INTERVAL=1 CALL="$call"
    job "latency-none-${call%% *}" accessible "$LATENCY" _VPN_PROGRESS_INTERVAL=1 CALL="$call" NONE=1
done
job connector-exit accessible 'source "$BIN/vpn-connector" > /dev/null 2>&1
    vpn_progress_start "Still a"; echo "$_VPN_PROGRESS_PID" > "$T/pid"; exit 3' _VPN_PROGRESS_INTERVAL=5
EXIT_PID="$T/pid"

# Counts and hints without brackets (#420), the same in both modes: how many
# openvpn processes, wgproton0 links and profiles there are is given as N
COUNTS='source "$BIN/vpn-connector" > /dev/null 2>&1; set +e
    pids() { seq 100 "$((99 + $1))" | head -n "$1"; }
    pgrep() { pids "$N"; }; ip() { return 1; }
    check_vpn_processes; echo "rc=$?"
    pgrep() { :; }; ip() { return 0; }
    check_vpn_processes; echo "rc=$?"
    find_openvpn_pids() { pids "$N"; }; drop_session_record() { :; }
    signal_openvpn_process() { :; }; wait_for_pids_exit() { return 0; }
    cleanup_failed_connection_processes
    find_profiles_by_country() { pids "$N"; }; get_available_profiles() { pids "$N"; }
    connector_config_value() { echo "$2"; }; vpn_progress_start() { :; }
    select_fastest_profile() { cat > /dev/null; return 1; }
    best_server_connect full'
SKIPPED='source "$BIN/vpn-colors"; source "$BIN/vpn-state"; set +e
    declare -A STATE_PLACE_STATE; state_scan() { STATE_PLACE_STATE=([S]=changing [C]=ok [R]=ok); }
    state_clean'
for mode in normal accessible; do
    job "counts-1-$mode" "$mode" "$COUNTS" N=1
    job "counts-3-$mode" "$mode" "$COUNTS" N=3
    job "skipped-$mode" "$mode" "$SKIPPED"
done

# The speedtest, its connector slow; for the restore, connected before
job speedtest accessible 'one() { printf "client\nremote 192.0.2.10 1194\n" > "$LOCATIONS_DIR/$1.ovpn"; }; one se-45
    "$BASH" "$BIN2/vpn-speedtest" --yes se-45' _VPN_PROGRESS_INTERVAL=1 STUB_SLOW=1.5 BIN2="$BIN2"
job after-result accessible 'printf "client\nremote 192.0.2.10 1194\n" > "$LOCATIONS_DIR/se-45.ovpn"
    "$BASH" "$BIN2/vpn-speedtest" --yes se-45' _VPN_PROGRESS_INTERVAL=1 STUB_OK=1 STUB_STOP_SLOW=2.5 BIN2="$BIN2"
job restore accessible 'one() { printf "client\nremote 192.0.2.10 1194\n" > "$LOCATIONS_DIR/$1.ovpn"; }; one se-45; one dk-7
    echo "$LOCATIONS_DIR/dk-7.ovpn" > "$XDG_STATE_HOME/vpn/last_profile"
    "$BASH" "$BIN2/vpn-speedtest" --yes se-45' _VPN_PROGRESS_INTERVAL=1 STUB_SLOW=1.5 STUB_OK=1 STUB_VPN_UP=1 BIN2="$BIN2"
# TERM, not INT: a suite started in the background ignores INT, and both run
# on_exit. --foreground: only the speedtest gets it, not its ticker. Its own
# profile name: the other jobs run a speedtest too
job interrupted accessible 'printf "client\nremote 192.0.2.10 1194\n" > "$LOCATIONS_DIR/se-99.ovpn"
    timeout --foreground -s TERM 1.5 "$BASH" "$BIN2/vpn-speedtest" --yes se-99; echo "rc=$?"
    echo "left: [$(/usr/bin/pgrep -f "$BIN2/vpn-speedtest --yes se-99" | grep -vx $$)]"' _VPN_PROGRESS_INTERVAL=10 STUB_SLOW=8 BIN2="$BIN2"
wait

check "the interval: 1 to 60 without a leading zero, otherwise 10" "$(said interval)" is interval "10 2 60 10 10 10 10 10 10 "
check "a progress line: with and without a limit, extra words, never past the limit" "$(said line)" is line \
    "[PROGRESS] Still a: 12 seconds so far
[PROGRESS] Still b: 12 of 60 seconds
[PROGRESS] Still c: 12 of 35 seconds, attempt 1 of 3
[PROGRESS] Still d: 35 of 35 seconds"
START="[INFO] VPN connection starting: Initializing connection...
[PROGRESS] VPN connection in progress: Establishing connection"
UP="[SUCCESS] VPN connection established: Connected
rc=0"
check "connecting: one line per interval, with the attempt" "$(said loop)" is loop "$START
[PROGRESS] Still connecting to se-45: 2 of 30 seconds, attempt 1 of 3
[PROGRESS] Still connecting to se-45: 4 of 30 seconds, attempt 1 of 3
[PROGRESS] Still connecting to se-45: 6 of 30 seconds, attempt 1 of 3
$UP"
check "connecting: a stage line moves the next progress line on" "$(said loop-stage)" is loop-stage "$START
[PROGRESS] Still connecting to se-45: 2 of 30 seconds, attempt 2 of 3
[PROGRESS] VPN connection in progress: Configuring tunnel
[PROGRESS] Still connecting to se-45: 5 of 30 seconds, attempt 2 of 3
[PROGRESS] Still connecting to se-45: 7 of 30 seconds, attempt 2 of 3
$UP"
check "connecting: a wait shorter than the interval prints none" "$(said loop-short)" is loop-short "$START
rc=2"
check "connecting: without attempt numbers, the line leaves them out" "$(said loop-plain)" is loop-plain "$START
[PROGRESS] Still connecting to se-45: 2 of 30 seconds
$UP"
check "connecting: normal mode prints none" "$(said loop-normal)" bash -c '[[ $0 == *"rc=0" && $0 != *Still* ]]' "$(said loop-normal)"
check "the ticker: one line per tick, none before a tick or after stop" "$(said ticks)" is ticks "before a tick: 0
stop: 0 pid: []
after stop: 3
[PROGRESS] Still a: N of 60 seconds
stop again: 0"
check "the ticker: started in a function, vpn-colors sourced again: stopped, no child left" "$(said function)" is function "started
stopped
children: []"
check "the ticker: a second start stops the first" "$(said second)" is second "one
one at a time"
check "the ticker: normal mode starts nothing" "$(said normal-mode)" is normal-mode "rc=0 pid=[]
children=[]
stop=0"
check "the ticker: with TERM ignored, stop still works at once" "$(said ignored-term)" is ignored-term "TERM is ignored
fast
stopped"
check "the ticker: holds none of the locks" "$(said locks)" is locks "l7 free
l200 free
l201 free"
check "the ticker: ends by itself when its owner is killed" "$(said owner)" is owner "outlived its owner
then ended"
check "an inherited _VPN_PROGRESS_PID is never killed" "$(said inherited)" is inherited "[]
ended by 143"
check "an exported empty _VPN_PROGRESS_PID is not passed on" "$(said exported)" is exported 'declare -- _VPN_PROGRESS_PID=""'
# Whole seconds: a wait of 1 that starts just before a second ends reads as 2
check "the real wait at 1 second: 2 lines in 2.5 seconds, none after stop" "$(said real)" \
    bash -c '[[ $(sed "s/: [123] seconds so far$/: N/" <<< "$0") == "$1" ]]' "$(said real)" "[PROGRESS] Still a: N
[PROGRESS] Still a: N
done"
# said, with a first tick that reads as 2 seconds written as 1
first_tick() { said "$1" | sed -E 's/^(\[PROGRESS\] .*: )2( seconds so far| of 60 seconds)$/\11\2/'; }
check "a wait shorter than the interval: no line, and stop is fast" "$(said budget)" is budget "fast"
for call in connect_by_country best_server_connect secure_core_connect; do
    for j in "latency-$call" "latency-none-$call"; do
        check "$j: one line during the check, no ticker afterwards" "$(said "$j")" \
            bash -c '[[ $(grep -c "^\[PROGRESS\] Still checking latency: [12] seconds so far$" <<< "$0") -eq 1 && $0 == *"ticker: []"* && $0 != *"ticker: ["[0-9]* ]]' "$(said "$j")"
    done
done
for mode in normal accessible; do
    for n in 1 3; do
        j="counts-$n-$mode"
        if [[ $n == 1 ]]; then es="" s="" was=1; else es="es" s="s" was=3; fi
        check "$j: a running OpenVPN" "$(said "$j")" has "$(said "$j")" "BLOCKED: $was OpenVPN process$es already running!"
        check "$j: an active WireGuard" "$(said "$j")" has "$(said "$j")" "BLOCKED: 1 WireGuard interface already active!"
        check "$j: unfinished processes" "$(said "$j")" has "$(said "$j")" "Stopping $was unfinished OpenVPN process$es"
        check "$j: the latency check" "$(said "$j")" has "$(said "$j")" "Checking latency to $was server$s..."
        check "$j: no plural in brackets" "$(said "$j")" bash -c '[[ $0 != *"s)"* ]]' "$(said "$j")"
    done
    check "skipped-$mode: vpn state clean, a directory that changed: the hint is a sentence" "$(said "skipped-$mode")" \
        bash -c '[[ $0 == *"directory: it changed while being read. Run the command again."* && $0 != *"(run again)"* ]]' "$(said "skipped-$mode")"
done
check "the connector's exit stops the ticker" "" bash -c '[[ -s $0 ]] && ! kill -0 "$(cat "$0")" 2> /dev/null' "$EXIT_PID"
check "the speedtest: a line while a profile is tested" "$(said speedtest)" has "$(first_tick speedtest)" "Testing se-45
[PROGRESS] Still testing se-45: 1 seconds so far
   could not connect; skipped"
check "the speedtest: a line while it reconnects" "$(said restore)" has "$(first_tick restore)" "Reconnecting to dk-7...
[PROGRESS] Still reconnecting to dk-7: 1 of 60 seconds
Back on dk-7."
check "the speedtest: no line after a profile's result, while it disconnects" "$(said after-result)" \
    bash -c '[[ $0 == *"Testing se-45"*skipped* && ${0#*skipped} != *Still* ]]' "$(said after-result)"
check "the speedtest: interrupted, it leaves no ticker" "$(said interrupted)" bash -c '[[ $0 == *"Testing se-99"*"rc=124"*"left: []" ]]' "$(said interrupted)"
errs=$(cat "$P"/*.err)
check "no job wrote to stderr (such as a Killed notice)" "$errs" test -z "$errs"

# Three lines without brackets (approved 2026-12-26)
SKIP="Skipping the state directory @T@/home/.local/state/vpn: mode 755, should be 700"
for mode in normal accessible; do
    fresh_in "$mode"
    chmod 755 "$S"
    out=$(run "$BASH" "$BIN/vpn" state clean --dry-run)
    want="$SKIP (chmod 700 @T@/home/.local/state/vpn)"
    [[ $mode == accessible ]] && want="$SKIP. Fix: chmod 700 @T@/home/.local/state/vpn"
    check "$mode: vpn state clean says which directory it skips" "$out" grep -qxF "$want" <<< "$out"
    fresh_in "$mode"
    one_profile
    out=$(run "$BASH" "$BIN2/vpn-speedtest" --yes se-45.protonvpn.udp)
    want="Measuring through the tunnel (the network drops between profiles)..."
    [[ $mode == accessible ]] && want="Measuring through the tunnel; the network drops between profiles..."
    check "$mode: the speedtest says the network drops" "$out" grep -qxF "$want" <<< "$out"
done

echo ""
echo -e "${T_BLUE}Results: $TESTS_PASSED/$TESTS_RUN passed${T_NC}"
if [[ $TESTS_FAILED -gt 0 ]]; then
    for t in "${FAILED_TESTS[@]}"; do echo -e "  ${T_RED}✗${T_NC} $t"; done
    exit 1
fi
exit 0
