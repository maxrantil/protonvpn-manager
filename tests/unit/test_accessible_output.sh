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
[[ $s == vpn-manager || -e "$WORK/connect-ok" ]]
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
else
    skip "prompts on a terminal" "no script(1)"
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

echo ""
echo -e "${T_BLUE}Results: $TESTS_PASSED/$TESTS_RUN passed${T_NC}"
if [[ $TESTS_FAILED -gt 0 ]]; then
    for t in "${FAILED_TESTS[@]}"; do echo -e "  ${T_RED}✗${T_NC} $t"; done
    exit 1
fi
exit 0
